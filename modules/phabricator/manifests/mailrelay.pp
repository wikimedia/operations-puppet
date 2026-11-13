# == Class: phabricator::mailrelay
#
# Sets up special routing for exim handler
#
# === Parameters
#
# [*default*]
#   Key/Value defaults for the email bot to function
#
# [*phab_bot*]
#   Key/Value parameters for the email bot to function
#
# === Examples
#
#    class { '::phabricator::mailrelay':
#        phab_bot => { root_dir   => '/srv/phab/phabricator/',
#                      username    => 'phabot',
#                      host        => 'http://myhost/api/',
#                      certificate => $certificate,
#        },
#    }
#
# See modules/phabricator/files/phab_epipe.py for more usage info
#
class phabricator::mailrelay(
    Hash $default  = {},
    Hash $phab_bot = {},
) {

    file { '/usr/local/bin/phab_epipe.py':
        ensure => file,
        source => 'puppet:///modules/phabricator/phab_epipe.py',
        mode   => '0555',
        owner  => 'mail',
        group  => 'mail',
    }

    file { '/etc/phab_epipe.conf':
        ensure  => file,
        content => template('phabricator/phab_epipe.conf.erb'),
        owner   => 'mail',
    }
}
