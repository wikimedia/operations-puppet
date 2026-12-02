# SPDX-License-Identifier: Apache-2.0
class profile::wikidough (
    Stdlib::Fqdn              $service_domain   = lookup('profile::wikidough::service_domain'),
    Dnsdist::Resolver         $resolver         = lookup('profile::wikidough::dnsdist::resolver'),
    Dnsdist::TLS_common       $tls_common       = lookup('profile::wikidough::dnsdist::tls_common'),
    Dnsdist::TLS_config       $tls_doh          = lookup('profile::wikidough::dnsdist::tls_doh'),
    Dnsdist::TLS_config       $tls_dot          = lookup('profile::wikidough::dnsdist::tls_dot'),
    Dnsdist::Webserver_config $webserver_config = lookup('profile::wikidough::dnsdist::webserver_config', {'merge' => hash}),
    Dnsdist::Http_headers     $custom_headers   = lookup('profile::wikidough::dnsdist::custom_headers'),
    Boolean                   $use_new_pdns_cfg = lookup('profile::dns::recursor::use_new_pdns_cfg', {'default_value' => false}),
) {

    stdlib::ensure_packages(['python3-pystemd'])

    include network::constants
    include passwords::wikidough::dnsdist

    motd::script { 'root-commands-warning':
        ensure   => 'present',
        priority => 1,
        source   => 'puppet:///modules/profile/wikidough/motd.sh',
    }

    firewall::service { 'wikidough-doh':
        proto               => 'tcp',
        notrack             => true,
        port                => 443,
        unrestricted_access => true,
    }

    firewall::service { 'wikidough-dot':
        proto               => 'tcp',
        notrack             => true,
        port                => 853,
        unrestricted_access => true,
    }

    firewall::service { 'wikidough-dnsdist-webserver':
        proto    => 'tcp',
        port     => $webserver_config['port'],
        src_sets => ['PRODUCTION_NETWORKS'],
    }

    class { 'dnsrecursor':
        listen_addresses         => [$resolver['ip']],
        allow_from               => ['127.0.0.0/8'],
        max_tcp_per_client       => 0,
        client_tcp_timeout       => 5,
        dnssec                   => 'validate',
        dnssec_log_bogus         => 'yes',
        log_common_errors        => 'no',
        allow_forward_zones      => false,
        allow_incoming_ecs       => true,
        allow_qname_minimisation => true,
        allow_dot_to_auth        => true,
        do_ipv6                  => true,
        allow_edns_padding       => true,
        edns_padding_from        => '127.0.0.0/8',
        edns_padding_mode        => 'padded-queries-only',
        restart_service          => false,
        allow_extended_errors    => true,
        use_new_pdns_cfg         => $use_new_pdns_cfg,
    }

    acme_chief::cert { 'wikidough':
        puppet_svc => 'dnsdist',
        key_group  => '_dnsdist',
        require    => Package['dnsdist'],
    }

    class { 'dnsdist':
        resolver         => $resolver,
        tls_common       => $tls_common,
        tls_config_doh   => $tls_doh,
        tls_config_dot   => $tls_dot,
        enable_console   => true,
        console_key      => $passwords::wikidough::dnsdist::console_key,
        enable_webserver => true,
        webserver        => $webserver_config,
        enable_landing   => true,
        landing_text     => file('profile/wikidough/index.html'),
        custom_headers   => $custom_headers,
        require          => Class['dnsrecursor'],
    }

    monitoring::service { 'check_wikidough_doh_ipv4':
        description    => 'Wikidough DoH Check (IPv4)',
        check_command  => "check_https_url_custom_ip!${service_domain}!${facts['networking']['ip']}!/",
        notes_url      => 'https://wikitech.wikimedia.org/wiki/Wikidough/Monitoring#Wikidough_Basic_Check',
        migration_task => 'T384438',
    }

    monitoring::service { 'check_wikidough_dot_ipv4':
        description    => 'Wikidough DoT Check (IPv4)',
        check_command  => "check_tcp_ssl!${facts['networking']['ip']}!853",
        notes_url      => 'https://wikitech.wikimedia.org/wiki/Wikidough/Monitoring#Wikidough_Basic_Check',
        migration_task => 'T384438',
    }

    monitoring::service { 'check_wikidough_doh_ipv6':
        description    => 'Wikidough DoH Check (IPv6)',
        check_command  => "check_https_url_custom_ip!${service_domain}!${facts['networking']['ip6']}!/",
        notes_url      => 'https://wikitech.wikimedia.org/wiki/Wikidough/Monitoring#Wikidough_Basic_Check',
        migration_task => 'T384438',
    }

    monitoring::service { 'check_wikidough_dot_ipv6':
        description    => 'Wikidough DoT Check (IPv6)',
        check_command  => "check_tcp_ssl!${facts['networking']['ip6']}!853",
        notes_url      => 'https://wikitech.wikimedia.org/wiki/Wikidough/Monitoring#Wikidough_Basic_Check',
        migration_task => 'T384438',
    }

    nrpe::plugin { 'check_wikidough_restart':
        source => 'puppet:///modules/profile/monitoring/check_service_restart.py',
    }

    $service_to_check = {
        'dnsdist.service'       => '/etc/dnsdist/dnsdist.conf',
        'pdns-recursor.service' => '/etc/powerdns/recursor.conf',
    }
    $service_to_check.each |$service, $conf_file| {
        nrpe::monitor_service { "check_service_restart_${service}":
            description    => "Check if ${service} has been restarted after ${conf_file} was changed",
            nrpe_command   => "/usr/local/lib/nagios/plugins/check_wikidough_restart --service ${service} --file ${conf_file}",
            sudo_user      => 'root',
            check_interval => 360,  # 6h
            retry_interval => 60,   # 1h
            notes_url      => 'https://wikitech.wikimedia.org/wiki/Wikidough/Monitoring#Service_Restart_Check',
            migration_task => 'T384425',
        }
    }

    class { 'auditd':
        log_to_disk    => false,
        rule_root_cmds => true,
        send_to_syslog => true,
    }

    sysctl::parameters { 'wikidough_performance':
        values => {
            # Allow more orphaned TCP sockets before "too many orphaned sockets" resets
            'net.ipv4.tcp_max_orphans'    => 262144,
            # Reap unresponsive orphans faster (default behaves as 8 retries)
            'net.ipv4.tcp_orphan_retries' => 2,
        },
    }
}
