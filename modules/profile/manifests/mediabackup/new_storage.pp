# SPDX-License-Identifier: Apache-2.0

# mediabackup storage functionality exposes the api and store
# the files generated from and recovered to the media backup workers.

class profile::mediabackup::new_storage (
    Hash $mediabackup_config              = lookup('mediabackup'),
){
    $unix_user = 'objectstorage'
    $unix_group = 'objectstorage'
    $instances = ['00', '01', '02', '03']

    class { 'versitygw::storage_common':
        unix_user  => $unix_user,
        unix_group => $unix_group,
        config_dir => '/etc/versitygw',
        home_dir   => '/srv',
    }

    $tls_paths = profile::pki::get_cert('discovery2026', $facts['networking']['fqdn'], {
        'ensure'  => 'present',
        'owner'   => 'objectstorage',
        'outdir'  => '/etc/versitygw/ssl',
        'hosts'   => [$facts['networking']['hostname'], $facts['networking']['fqdn'], '127.0.0.1', '::1', 'localhost'],
        'require' => [ User[$unix_user], File['/etc/versitygw/ssl']],
    })

    $instances.each |Integer $index, String $instance| {
        $port = $mediabackup_config['storage_port'] + $index
        versitygw::storage { "${unix_user}${instance}":
            unix_user     => $unix_user,
            unix_group    => $unix_group,
            storage_path  => "/srv/${unix_user}${instance}",
            port          => $port,
            # console_port  => $mediabackup_config['console_port'],
            root_user     => $mediabackup_config['storage_root_user'],
            root_password => $mediabackup_config['storage_root_password'],
            cert_path     => $tls_paths['chained'],
            key_path      => $tls_paths['key'],
            ca_path       => $tls_paths['ca'],
        }

        # Put the dependency in here so we don't change the cfgssl classes.
        # cfgssl::cert does have a `notify_services` parameter but that would restart
        # the service instead of reloading.
        Exec["create chained cert ${tls_paths['chain']}"]
            ~> Exec["versitygw-${unix_user}${instance}-reload-on-cert-renewal"]

        # Do not open the firewall to everyone if there are no available worker hosts
        if length($mediabackup_config['worker_hosts']) > 0 {
            firewall::service { "versitygw-${unix_user}${instance}-mediabackup-workers":
                proto   => 'tcp',
                port    => $port,
                notrack => true,
                srange  => $mediabackup_config['worker_hosts'],
            }
        }

        # Monitor TLS cert expiration and port reachability
        # Expect only 403: if we get e.g. 200 we should rather alarm
        prometheus::blackbox::check::http { "versitygw-${facts['networking']['hostname']}-${port}":
            server_name    => $facts['networking']['fqdn'],
            team           => 'data-persistence',
            severity       => 'task',
            path           => '/',
            port           => $port,
            probe_runbook  => 'https://wikitech.wikimedia.org/wiki/Media_storage/Backups#VersityGW_TLS_certiticates',
            force_tls      => true,
            status_matches => [403],
        }
    }
}
