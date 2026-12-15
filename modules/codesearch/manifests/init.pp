# SPDX-License-Identifier: Apache-2.0
# = Class: codesearch
#
# This class sets up MediaWiki code search, codesearch.wmcloud.org on
# Cloud VPS and codesearch.wikimedia.org in production.
#
class codesearch(
    Hash[String, Integer] $ports,
    Integer $lock_file_min_age,
    String[1] $frontend_image = 'codesearch-frontend',
    String[1] $hound_image = 'docker-registry.wikimedia.org/wikimedia/labs-codesearch:hound',
    Enum['latest', 'present'] $clone_ensure = 'latest',
    # run the scripts from this module instead of a labs/codesearch checkout
    Boolean $scripts_from_puppet = false,
    Stdlib::Port $frontend_port = 80,
    Optional[Stdlib::HTTPSUrl] $hound_base_public = undef,
    Boolean $wmf_only = false,
    # external code hosts that are only reachable via $http_proxy
    Array[Stdlib::Fqdn] $external_git_hosts = [],
    Optional[Stdlib::HTTPUrl] $http_proxy = undef,
    # no ", $, % or \ as it ends up quoted in the systemd unit
    Optional[Pattern[/\A[^"$%\\]+\z/]] $banner = undef,
    # where the hound gitconfig is mounted in the containers
    Stdlib::Unixpath $hound_gitconfig_path = '/root/.gitconfig',
    # read the repos to index from the codesearch-config repo instead of
    # the lists in write_config.py
    Boolean $repos_from_config = false,
){
    # labs/codesearch hardcodes both (write_config.py, app.py)
    $hound_dir  = '/srv/hound'
    $clone_dir  = '/srv/codesearch'
    $config_dir = '/srv/codesearch-config'
    $scripts_dir = $scripts_from_puppet ? {
        true    => '/usr/local/lib/codesearch',
        default => $clone_dir,
    }
    # only index repos hosted by Wikimedia, no external code hosts
    $write_config_args = $wmf_only ? {
        true    => '--restart --wmf-only',
        default => '--restart',
    }
    $write_config_repos = $repos_from_config ? {
        true    => " --repos ${config_dir}/repos.json",
        default => '',
    }
    # write_config.py fetches the nonwmf-extensions/nonwmf-skins lists from
    # GitHub, everything else it talks to is direct
    if $http_proxy and !$external_git_hosts.empty {
        $write_config_env = {
            'HTTPS_PROXY' => $http_proxy,
            'NO_PROXY'    => 'wikimedia.org,mediawiki.org,wmnet',
        }
    } else {
        $write_config_env = {}
    }

    stdlib::ensure_packages([
        'gunicorn',
        'python3-flask',
        'python3-requests',
        'python3-yaml',
        'docker.io',
    ])

    if debian::codename::ge('trixie') {
        stdlib::ensure_packages(['docker-cli'])
    }

    # the docker group is created by the docker.io package
    systemd::sysuser { 'codesearch':
        additional_groups => ['docker'],
        require           => Package['docker.io'],
    }

    file { $hound_dir:
        ensure => directory,
        owner  => 'codesearch',
        group  => 'codesearch',
        mode   => '0755',
    }

    if $scripts_from_puppet {
        file { $scripts_dir:
            ensure => directory,
            owner  => 'root',
            group  => 'root',
            mode   => '0755',
        }

        $scripts = ['app.py', 'wait.py', 'write_config.py']
        $scripts.each |String $script| {
            file { "${scripts_dir}/${script}":
                ensure => file,
                owner  => 'root',
                group  => 'root',
                mode   => '0555',
                source => "puppet:///modules/codesearch/scripts/${script}",
            }
        }
        $scripts_require = $scripts.map |String $script| { File["${scripts_dir}/${script}"] }

        File["${scripts_dir}/app.py"] ~> Systemd::Service['hound_proxy']
    } else {
        git::clone {'labs/codesearch':
            ensure    => $clone_ensure,
            directory => $clone_dir,
            branch    => 'master',
            owner     => 'codesearch',
            group     => 'codesearch',
        }
        $scripts_require = [Git::Clone['labs/codesearch']]
    }

    if $repos_from_config {
        git::clone { 'codesearch-config':
            ensure    => present,
            directory => $config_dir,
            branch    => 'master',
            owner     => 'codesearch',
            group     => 'codesearch',
            before    => Systemd::Timer::Job['codesearch-write-config'],
        }
    }

    # only the clones from the external hosts go through the proxy
    file { '/etc/hound-gitconfig':
        ensure  => present,
        owner   => 'root',
        group   => 'root',
        content => template('codesearch/hound-gitconfig.erb'),
    }

    systemd::timer::job { 'codesearch-write-config':
        description => 'Generate hound configuration files',
        command     => "${scripts_dir}/write_config.py ${write_config_args}${write_config_repos}",
        user        => 'root',
        environment => $write_config_env,
        interval    => {
            'start'    => 'OnCalendar',
            'interval' => '*-*-* 06:00:00',  # Every day before Europe wakes up
        },
        require     => $scripts_require,
    }

    # On a new host, generate the hound configs once right away instead of
    # waiting for the daily timer, otherwise the hound units crash-loop on
    # the missing config.json until then.
    exec { 'codesearch-write-config-initial':
        command => '/usr/bin/systemctl start codesearch-write-config.service',
        creates => "${hound_dir}/hound-search/config.json",
        timeout => 3600,
        require => Systemd::Timer::Job['codesearch-write-config'],
    }

    # To prevent incidents like T421147 we are attempting to
    # find zombie lock files that don't have a corresponding process
    # anymore but have not been cleaned up.

    file { '/usr/local/bin/delete-hound-zombie-locks.sh':
        ensure => file,
        owner  => 'root',
        mode   => '0755',
        source => 'puppet:///modules/codesearch/delete-zombie-locks.sh',
    }

    file { '/etc/hound-delete-zombie-locks.conf':
        ensure  => file,
        owner   => 'root',
        mode    => '0644',
        content => template('codesearch/delete-zombie-locks.conf.erb'),
    }

    systemd::timer::job { 'codesearch-delete-zombie-locks':
        description => 'Delete lock files older than X.',
        command     => '/usr/local/bin/delete-hound-zombie-locks.sh',
        user        => 'root',
        interval    => {
            'start'    => 'OnCalendar',
            'interval' => 'hourly',
        },
        require     => [
            File['/usr/local/bin/delete-hound-zombie-locks.sh'],
            File['/etc/hound-delete-zombie-locks.conf'],
        ],
    }

    systemd::service { 'hound_proxy':
        ensure    => present,
        content   => template('codesearch/initscripts/hound_proxy.service.erb'),
        restart   => true,
        subscribe => File['/etc/codesearch_ports.json'],
        require   => $scripts_require + [
            Package['gunicorn'],
            File['/etc/codesearch_ports.json'],
        ]
    }

    systemd::service { 'codesearch-frontend':
        ensure  => present,
        content => template('codesearch/initscripts/codesearch-frontend.service.erb'),
        require => $scripts_require + [
            Package['docker.io'],
        ]
    }

    file { '/etc/codesearch_ports.json':
        ensure  => present,
        content => stdlib::to_json_pretty($ports),
        owner   => 'codesearch',
    }

    $ports.each |String $name, Integer $port| {
        systemd::service { "hound-${name}":
            ensure  => present,
            content => template('codesearch/initscripts/hound.service.erb'),
            restart => true,
            require => [
                Package['docker.io'],
                Systemd::Service['hound_proxy'],
                Systemd::Timer::Job['codesearch-write-config'],
                Exec['codesearch-write-config-initial'],
                File['/etc/hound-gitconfig'],
            ]
        }
    }
}
