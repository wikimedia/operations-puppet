# SPDX-License-Identifier: Apache-2.0
# sets up a webserver configured for phabricator
#
class profile::phabricator::httpd (
    Boolean $enable_forensic_log = lookup('profile::phabricator::httpd::enable_forensic_log', {'default_value' => false}),
) {

    $php_version = wmflib::debian_php_version()
    $php_lib = "php${php_version}-fpm"

    class { 'httpd':
        modules => ['headers', 'rewrite', 'remoteip', 'proxy', 'proxy_fcgi'],
        require => Package[$php_lib],
    }

    # MPM tweaks for high load systems
    # More performance specific tweaks to follow here
    class { 'httpd::mpm':
        mpm    => 'worker',
        source => 'puppet:///modules/phabricator/apache/worker.conf',
    }

    # Forensic logging (logs requests at both beginning and end of request processing)
    if $enable_forensic_log {
        httpd::mod_conf { 'log_forensic':
            ensure  => present,
        }

        httpd::conf { 'log_forensic':
            ensure  => present,
            source  => 'puppet:///modules/phabricator/apache/log_forensic.conf',
            require => Httpd::Mod_conf['log_forensic'],
        }
    }
}
