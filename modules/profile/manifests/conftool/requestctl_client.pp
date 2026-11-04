# SPDX-License-Identifier: Apache-2.0
# @summary profile to install conftool requestctl plugin
# @param root_token the root token to use for requestctl
# @param admin_groups the groups whose members should have requestctl credentials installed in their home directories. Defaults to ['ops'].
# @param base_url System-wide default requestctl url
class profile::conftool::requestctl_client (
    String                     $root_token   = lookup('profile::conftool::hiddenparma::root_token'),
    Array[String[1]]           $admin_groups = lookup('profile::conftool::requestctl_client::admin_groups', { 'default_value' => ['ops'] }),
    Optional[Stdlib::HTTPSUrl] $base_url     = lookup('profile::conftool::requestctl_client::base_url', { 'default_value' => undef }),
) {
    require profile::conftool::client

    # This is a copy of the file contained in the scripts/ directory of the
    # HIDDENPARMA repository:
    # https://gitlab.wikimedia.org/repos/sre/hiddenparma/-/blob/main/scripts/requestctl_cli.py
    file { '/usr/bin/requestctl':
        ensure => file,
        mode   => '0755',
        source => 'puppet:///modules/profile/conftool/requestctl_cli.original.py',
    }
    file { '/usr/local/bin/requestctl-checkip':
        ensure => file,
        owner  => 'root',
        mode   => '0555',
        source => 'puppet:///modules/profile/conftool/requestctl_checkip.py',
    }

    if $base_url {
        $env = {'REQUESTCTL_BASE_URL' => $base_url}
    } else {
        $env = {}
    }

    if !$env.empty() {
        systemd::environment { 'requestctl':
            variables => $env,
        }
    }

    ## Credentials management

    # TODO: remove after a Puppet cycle
    file { '/etc/conftool/requestctl_credentials.json':
        ensure => absent,
    }

    # A lot of people probably still have the muscle memory of using "sudo" when running requestctl. We need that to keep
    # working. We might want a better solution later.
    file { '/root/.requestctl':
        ensure  => file,
        mode    => '0400',
        owner   => 'root',
        group   => 'root',
        content => "${root_token}\n",
    }

    file { '/usr/local/bin/generate-requestctl-credentials':
        ensure => file,
        owner  => 'root',
        group  => 'root',
        mode   => '0544',
        source => 'puppet:///modules/profile/conftool/generate_requestctl_credentials.py',
    }

    $ldap_base   = 'ou=people,dc=wikimedia,dc=org'
    $ldap_server = "ldap://ldap-ro.${::site}.wikimedia.org"
    $group_args  = $admin_groups.map |String[1] $group| { "--group ${group}" }.join(' ')
    stdlib::ensure_packages(['python3-ldap3'])

    systemd::timer::job { 'requestctl-credential-refresh':
        ensure      => stdlib::ensure(!$admin_groups.empty()),
        description => 'Refresh requestctl API credentials for all users',
        environment => $env,
        interval    => { 'start' => 'OnUnitInactiveSec', 'interval' => '1h' },
        command     => "/usr/local/bin/generate-requestctl-credentials --ldap-base ${ldap_base} --ldap-server ${ldap_server} ${group_args}",
        user        => 'root',
        group       => 'root',
        require     => File['/etc/conftool/requestctl_credentials.json', '/usr/local/bin/generate-requestctl-credentials'],
    }
}
