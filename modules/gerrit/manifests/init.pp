# Manifest to setup a Gerrit instance
#
# @param daemon_user Unix user running the Gerrit daemon
# @param scap_user Unix user for deployment
class gerrit(
    Stdlib::Fqdn                      $host,
    Stdlib::Unixpath                  $java_home,
    Hash                              $ldap_config,
    String                            $daemon_user,
    Stdlib::Unixpath                  $daemon_user_dir,
    String                            $scap_user,
    Stdlib::Unixpath                  $gerrit_site,
    Stdlib::Fqdn                      $active_host,
    Array[String]                     $rename_project_urls,
    Stdlib::Unixpath                  $git_dir           = '/srv/gerrit/git',
    Integer                           $git_open_files    = 20000,
    Stdlib::HTTPSUrl                  $gitiles_url       = "https://${::gerrit::host}/g",
    Stdlib::Datasize                  $heap_limit        = '64g',
    Boolean                           $manage_scap_user  = false,
    Boolean                           $replica           = false,
    Hash[String, Hash]                $replication       = {},
    Array[String]                     $ssh_host_keys     = ['ssh_host_key'],
    Stdlib::HTTPSUrl                  $url               = "https://${::gerrit::host}/r/",

    Optional[String]                  $scap_key_name     = undef,
    Boolean                           $mask_service      = false,
    Boolean                           $lfs_replica_sync  = true,
    Array[Stdlib::Fqdn]               $lfs_sync_dest     = [],
) {
    # converting system user to systemd::sysuser (T338470)
    systemd::sysuser { $daemon_user:
        id          => '925:925',
        shell       => '/bin/bash',
        description => 'Gerrit daemon user',
        home_dir    => $daemon_user_dir,
    }

    file { $daemon_user_dir:
        ensure  => directory,
        recurse => 'remote',
        mode    => '0755',
        owner   => $daemon_user,
        group   => $daemon_user,
        source  => 'puppet:///modules/gerrit/homedir',
    }

    file { "${daemon_user_dir}/.ssh/id_rsa":
        owner     => $daemon_user,
        group     => $daemon_user,
        mode      => '0400',
        content   => secret('gerrit/id_rsa'),
        show_diff => false,
    }

    file { $gerrit_site:
        ensure  => directory,
        recurse => 'remote',
        mode    => '0755',
        owner   => $daemon_user,
        group   => $daemon_user,
        source  => 'puppet:///modules/gerrit/site',
    }

    # Private config
    $email_key = $passwords::gerrit::gerrit_email_key
    $phab_token = $passwords::gerrit::gerrit_phab_token
    $prometheus_bearer_token = $passwords::gerrit::prometheus_bearer_token

    $ldap_host = $ldap_config['ro-server']
    $ldap_base_dn = $ldap_config['base-dn']

    $java_options = [
        "-Xmx${heap_limit} -Xms${heap_limit}",
        '-Dflogger.backend_factory=com.google.common.flogger.backend.log4j.Log4jBackendFactory#getInstance',
        '-Dflogger.logging_context=com.google.gerrit.server.logging.LoggingContext#getInstance',
        # Disk based caches and account_patch_reviews are held in H2 DBs.
        # When disconnecting it vacuum/defrag/compact, the default window is
        # 200 ms which is not enough.
        '-Dh2.maxCompactTime=15000', # milliseconds
        # These settings apart from the bottom control logging for gc
        '-XX:+UnlockExperimentalVMOptions',
        '-XX:G1NewSizePercent=15',
        '-XX:+UseStringDeduplication',
        # Whenever we run out of heap space, we want a full snapshot in order
        # to investigate.
        #
        # Since the resulting dump has the more or less the size of the heap,
        # collecting several of them tend to fill the partition.  Enable this
        # only temporarily.
        #'-XX:+HeapDumpOnOutOfMemoryError',
        # The JVM most probably can't recover, hence exit.
        '-XX:+ExitOnOutOfMemoryError',
        '-XX:HeapDumpPath=/srv/gerrit',
        '-XX:UseAVX=2',
    ]

    stdlib::ensure_packages([
        'python3',
        'python3-virtualenv',
        'virtualenv',
        'python3-pip',
        'python3-requests',
    ])

    ssh::userkey { "${daemon_user}-scap":
        ensure  => present,
        user    => $scap_user,
        skey    => 'gerrit-scap',
        content => secret('keyholder/gerrit.pub'),
    }

    scap::target { 'gerrit/gerrit':
        deploy_user => $scap_user,
        manage_user => $manage_scap_user,
        key_name    => $scap_key_name,
    }

    scap::target { 'gervert/deploy':
        deploy_user => $scap_user,
        manage_user => $manage_scap_user,
        key_name    => $scap_key_name,
    }

    file { '/usr/local/bin/gerrit-git-gc-timing':
        owner  => 'root',
        group  => 'root',
        mode   => '0555',
        source => 'puppet:///modules/gerrit/gerrit-git-gc-timing.py',
    }

    file { [
        '/srv/gerrit/data',
        '/srv/gerrit/data/lfs',
        '/srv/gerrit/git',
    ]:
        ensure => directory,
        owner  => $daemon_user,
        group  => $daemon_user,
        mode   => '0775',
    }

    # We no more use custom log4j config
    file { "${gerrit_site}/etc/log4j.xml":
        ensure => absent,
    }

    # Gerrit init installs a few bin helper
    file { "${gerrit_site}/bin":
        ensure => directory,
        owner  => $daemon_user,
        group  => $daemon_user,
        mode   => '0775',
    }
    # Make sure we use our targeted version rather than the one copied on init
    file { "${gerrit_site}/bin/gerrit.war":
      ensure  => link,
      target  => '/srv/deployment/gerrit/gerrit/gerrit.war',
      require => Scap::Target['gerrit/gerrit'],
    }

    file { "${gerrit_site}/tmp":
        ensure => directory,
        owner  => $daemon_user,
        group  => $daemon_user,
        mode   => '0700',
    }

    # Created by gerrit init. If we ever use it, it should be a symlink to
    # /srv/deployment/gerrit/gerrit/lib and be owned by root.
    file { "${gerrit_site}/lib":
        ensure => directory,
        owner  => $daemon_user,
        group  => $daemon_user,
        mode   => '0555',
    }

    file { "${gerrit_site}/hooks":
        ensure => directory,
        owner  => $daemon_user,
        group  => $daemon_user,
        mode   => '0755',
    }

    file { "${gerrit_site}/hooks/commit-received":
        ensure => file,
        owner  => $daemon_user,
        group  => $daemon_user,
        mode   => '0555',
        source => 'puppet:///modules/gerrit/hooks/commit-received.py',
    }

    # The various configuration files
    #
    # Those are fully managed by Puppet but the Gerrit daemon might try to
    # amend them on boot (notably gerrit.config). Any change happening this
    # way should be reflected back to Puppet.
    #
    # TODO maybe mark them root owned to prevent Gerrit to write to them, but
    # it might then refuse to start.
    file {
        default:
            owner => $daemon_user,
            group => $daemon_user,
            mode  => '0444';
        "${gerrit_site}/etc/gerrit.config":
            content => template('gerrit/gerrit.config.erb');
        "${gerrit_site}/etc/gitiles.config":
            content => template('gerrit/gitiles.config.erb');
        "${gerrit_site}/etc/lfs.config":
            content => template('gerrit/lfs.config.erb');
    }

    # For the replication plugin.
    #
    # TODO maybe mark it root owned to prevent Gerrit to write to it, but
    # it might then refuse to start.
    if ( $replica ) {
        file { "${gerrit_site}/etc/replication.config":
            ensure => absent,
        }
    } else {
        file { "${gerrit_site}/etc/replication.config":
            ensure  => present,
            content => template('gerrit/replication.config.erb'),
            owner   => $daemon_user,
            group   => $daemon_user,
            mode    => '0444',
        }
    }

    # Templates used for Phabricator notifications
    #
    # Those are static files and should ultimately be migrated to the Gerrit
    # deploy repository, the directory would then become a symlink to
    # /srv/deployment/gerrit/gerrit/etc/its/templates and owned by root.
    file { "${gerrit_site}/etc/its/templates":
        ensure  => directory,
        source  => 'puppet:///modules/gerrit/its/',
        recurse => true,
        purge   => true,
        owner   => root,
        group   => root,
        mode    => '0444',
    }

    # Fully managed by Puppet
    file { "${gerrit_site}/etc/secure.config":
        content   => template('gerrit/secure.config.erb'),
        owner     => $daemon_user,
        group     => $daemon_user,
        mode      => '0440',
        show_diff => false,
    }

    $ssh_host_keys.each |$ssh_host_key| {
        file { "${gerrit_site}/etc/${ssh_host_key}":
            ensure    => present,
            content   => wmflib::secret("gerrit/${ssh_host_key}", true),
            owner     => $daemon_user,
            group     => $daemon_user,
            mode      => '0440',
            show_diff => false,
        }
    }

    file { '/var/log/gerrit':
        ensure => link,
        target => "${gerrit_site}/logs",
        owner  => $daemon_user,
        group  => $daemon_user,
        mode   => '0755',
    }

    file { "${gerrit_site}/logs":
        ensure  => directory,
        owner   => $daemon_user,
        group   => $daemon_user,
        require => Scap::Target['gerrit/gerrit'],
    }

    file { "${gerrit_site}/plugins":
      ensure  => link,
      target  => '/srv/deployment/gerrit/gerrit/plugins',
      require => Scap::Target['gerrit/gerrit'],
    }

    if $mask_service {
        systemd::mask { 'gerrit.service': }
        $service_enable = false
        $service_ensure = stopped
    } else {
        systemd::unmask { 'gerrit.service': }
        $service_enable = true
        $service_ensure = running
    }

    systemd::service { 'gerrit':
        ensure         => present,
        content        => systemd_template('gerrit'),
        service_params => {
              enable => $service_enable,
              ensure => $service_ensure,
        },
    }

    # `systemctl edit --full gerrit`, used by the manual failover on wikitech, leaves a copy of the unit in
    # /etc/systemd/system. systemd prefers it to the unit above, so a later role change would be ignored, and
    # systemd::mask would believe the unit is already masked. `systemctl revert` undoes it (and reloads), but only
    # when the copy has the same content as the unit puppet manages, whitespace aside (systemd splits ExecStart
    # on it): reverting then changes nothing. A missing copy, the mask (a symlink to the empty /dev/null) or a
    # different copy (a manual promotion before the hiera swap) all fail the diff and are left alone; the
    # sre.gerrit cookbooks refuse to run until a different copy is sorted out.
    exec { 'systemctl revert gerrit.service':
        onlyif  => 'diff -q -b -B /etc/systemd/system/gerrit.service /lib/systemd/system/gerrit.service',
        path    => ['/usr/bin', '/bin'],
        require => Systemd::Service['gerrit'],
    }
    if $mask_service {
        Exec['systemctl revert gerrit.service'] -> Systemd::Mask['gerrit.service']
    }

    # EnvironmentFile sourced by the systemd service
    file { '/etc/default/gerrit':
        content => template('gerrit/gerrit.default.erb'),
        owner   => 'root',
        group   => 'root',
        mode    => '0444',
    }

    # Legacy default, probably no more used (2022-09-14)
    file { '/etc/default/gerritcodereview':
        ensure => link,
        target => '/etc/default/gerrit',
    }

    # Convenience link to $GERRIT_SITE/etc
    file { '/etc/gerrit':
        ensure => link,
        target => "${gerrit_site}/etc",
    }

    if $lfs_replica_sync and !empty($lfs_sync_dest) {
        rsync::quickdatacopy { 'lfs_replica_sync':
            ensure                     => present,
            source_host                => $active_host,
            dest_host                  => $lfs_sync_dest,
            module_path                => '/srv/gerrit/data/lfs',
            chown                      => "${daemon_user}:${daemon_user}",
            ignore_missing_file_errors => true,
            server_uses_stunnel        => true,
        }
    }

    logrotate::conf { 'gerrit-httpd-custom':
        ensure  => 'present',
        content => template('gerrit/logrotate.erb'),
    }

    logrotate::rule { 'gerrit-commit-received-security-hook':
        ensure       => 'present',
        file_glob    => "${gerrit_site}/logs/commit-received-hook.log",
        frequency    => 'daily',
        rotate       => 30,
        compress     => true,
        missing_ok   => true,
        not_if_empty => true,
        su           => "${daemon_user} ${daemon_user}",
        create       => "0640 ${daemon_user} ${daemon_user}",
    }
}
