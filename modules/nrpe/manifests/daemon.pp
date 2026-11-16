# SPDX-License-Identifier: Apache-2.0
define nrpe::daemon (
    Wmflib::Ensure $ensure = present,
) {
    package { 'nagios-nrpe-server':
        ensure => stdlib::ensure($ensure, 'package'),
    }

    $nrpe_local_data = {
        server_address => $facts['wmflib']['is_container'] ? {
            true  => '0.0.0.0',
            false => $facts['networking']['ip'],
        },
        allowed_hosts  => $nrpe::allowed_hosts.lest || { ['127.0.0.1'] }.join(','),
    }
    file { '/etc/nagios/nrpe_local.cfg':
        ensure  => stdlib::ensure($ensure, 'file'),
        owner   => 'root',
        group   => 'root',
        mode    => '0444',
        content => epp('nrpe/nrpe_local.cfg.epp', $nrpe_local_data),
        require => Package['nagios-nrpe-server'],
        notify  => Service['nagios-nrpe-server'],
    }

    file { '/usr/local/lib/nagios/':
        ensure  => stdlib::ensure($ensure, 'directory'),
        owner   => 'root',
        group   => 'root',
        mode    => '0444',
        recurse => true,
        force   => true,
    }

    file { '/etc/nagios/nrpe.d/':
        ensure  => stdlib::ensure($ensure, 'directory'),
        owner   => 'root',
        group   => 'root',
        mode    => '0555',
        recurse => true,
        purge   => true,
        force   => true,
        require => Package['nagios-nrpe-server'],
        notify  => Service['nagios-nrpe-server'],
    }

    # Have a directory with all our plugins.
    file { '/usr/local/lib/nagios/plugins/':
        ensure  => stdlib::ensure($ensure, 'directory'),
        owner   => 'root',
        group   => 'root',
        mode    => '0555',
        recurse => true,
        purge   => true,
        force   => true,
        require => File['/usr/local/lib/nagios/'],
    }

    base::service_unit { 'nagios-nrpe-server':
        ensure  => $ensure,
        systemd => systemd_template('nagios-nrpe-server'),
        require => Package['nagios-nrpe-server'],
    }

    profile::auto_restarts::service { 'nagios-nrpe-server':
        ensure => $ensure,
    }

    if $ensure == 'present' {
        File <| tag == 'nrpe::check' |> {
            require => Package['nagios-nrpe-server'],
        }

        File <| tag == 'nrpe::plugin' |> {
            require => File['/usr/local/lib/nagios/plugins/'],
        }

        Sudo::User <| tag == 'nrpe::check' |>
    } else {
        # we do not purge sudo rules, thus make sure they are absented when needed
        # however, we do not want to force a ensure => present to absented resources,
        # thus only set ensure in this else block
        Sudo::User <| tag == 'nrpe::check' |> {
            ensure => $ensure,
        }
    }
}
