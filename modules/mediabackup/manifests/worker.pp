# SPDX-License-Identifier: Apache-2.0
# Media backups worker: Install required packages and configures
# them.
# * sections: hash containing as keys the MediaWiki sections (as they appear on
#             dblists to backup) and as value, another hash with the host, the port,
#             and optionally, a dblist file name containing the list of wikis
# * mw_db_user: user used to authenticate to the mediawiki database (neads only
#               SELECT grants on the image, oldimage and filearchive tables)
# * mw_db_password: password used to authenticate to the mediawiki database
# * dblists_path: Absolute path of where the dblists can be found.
# * mw_db_config_file: Absolute path of where the config file for database
#                      connection to MediaWiki production dbs will be stored
# * batchsize: maximum number of rows (files) of metadata to be read into memory and
#              processed for both mw metadata and backups metadata
# * db_config_file: Absolute path of where the config file for database
#                   connection to the mediabackup metadata db will be stored
# * db_host: fqdn of the database used to write the media backups metadata backend
# * db_port: port of such database
# * db_user: user used to authenticate to the database (needs read/write grants)
# * db_password: password used to authenticate to the database
# * db_schema: name of the database inside the server where the data is read
#              from and written to
# * storage_hosts: list of host:port where the file backend runs, where the files
#                  will be finally stored.
# * encryption_key: String used for encryption and decryption of private files
#                   Can be an age secret key or an ssh file
# * storage_root_user: identifier to authenticate on the s3-compatible api for
#                      the admin account (all privileges)
# * storage_root_password: password to authenticate on the s3-compatible api for
#                          the admin user
# * access_key: identifier to authenticate on the s3-compatible api to store
#               the backup files (it has both read and write permissions)
# * secret_key: password to authenticate on the s3-compatible api for backing
#               up files
# * recovery_access_key: identifier to authenticate on the s3-compatible api to
#                        restore  the backup files (only has read and list
#                        permissions)
# * recovery_secret_key: password to authenticate on the s3-compatible api
#                        for recovering files
# * systemd: hash containing services for mediabackups
class mediabackup::worker (
    Hash[String, Hash[String, Any]]     $sections,
    String                              $mw_db_user,
    String                              $mw_db_password,
    Stdlib::Unixpath                    $dblists_path,
    Stdlib::Unixpath                    $mw_db_config_file,
    Integer[1]                          $batchsize,
    Stdlib::Unixpath                    $db_config_file,
    Stdlib::Fqdn                        $db_host,
    Stdlib::Port                        $db_port,
    String                              $db_user,
    String                              $db_password,
    Array[String]                       $storage_hosts,
    String                              $encryption_key,
    String                              $storage_root_user,
    String                              $storage_root_password,
    String                              $access_key,
    String                              $secret_key,
    String                              $recovery_access_key,
    String                              $recovery_secret_key,
    Hash[String, Hash[String, Any]]     $systemd,
    Hash[String, String]                $swift_account,
    String                              $db_schema = 'mediabackups',
) {
    # main software
    stdlib::ensure_packages([ 'mediabackups', ])

    $config_dir   = '/etc/mediabackup'
    $defaults_dir = '/etc/default'

    $sys_user_name = 'mediabackup'
    $sys_user_home = '/srv/mediabackup'

    # user and group so we don't run anything as a privileged user
    systemd::sysuser { $sys_user_name:
        home_dir          => $sys_user_home,
        additional_groups => [ 'prometheus-node-exporter' ],
    }

    # location of temporary storage to download and hash files before
    # sending it to its final location
    file { $sys_user_home:
        ensure => directory,
        mode   => '0750',
        owner  => $sys_user_name,
        group  => $sys_user_name,
    }

    # backup execution configuration dir (including secrets)
    file { $config_dir:
        ensure => directory,
        mode   => '0400',
        owner  => $sys_user_name,
        group  => $sys_user_name,
    }

    $mw_db_ssl_ca = '/etc/ssl/certs/wmf-ca-certificates.crt'
    # list of backup source dbs to read mediawiki image metadata
    file { "${config_dir}/mw_db.conf":
        ensure  => present,
        mode    => '0400',
        owner   => $sys_user_name,
        group   => $sys_user_name,
        content => template('mediabackup/mw_db.conf.erb'),
        require => File[$config_dir],
    }
    # private data (password) and mysql connection settings
    # (minus host and port)
    file { $mw_db_config_file:
        ensure    => present,
        mode      => '0400',
        owner     => $sys_user_name,
        group     => $sys_user_name,
        content   => template('mediabackup/mw_db.ini.erb'),
        show_diff => false,
        require   => File[$config_dir],
    }

    $db_ssl_ca = '/etc/ssl/certs/wmf-ca-certificates.crt'
    # general config for the access to a rw db to write and coordinate
    # backup metadata
    file { "${config_dir}/mediabackups_db.conf":
        ensure  => present,
        mode    => '0400',
        owner   => $sys_user_name,
        group   => $sys_user_name,
        content => template('mediabackup/mediabackups_db.conf.erb'),
        require => File[$config_dir],
    }
    # private data (password) and mysql connection settings
    file { "${config_dir}/mediabackups_db.ini":
        ensure    => present,
        mode      => '0400',
        owner     => $sys_user_name,
        group     => $sys_user_name,
        content   => template('mediabackup/mediabackups_db.ini.erb'),
        show_diff => false,
        require   => File[$config_dir],
    }

    $tmpdir = $sys_user_home
    # configuration and credentials to access final storage (S3-compatible
    # cluster on the same dc) for writing (backup generation)
    file { "${config_dir}/mediabackups_storage.conf":
        ensure    => present,
        mode      => '0400',
        owner     => $sys_user_name,
        group     => $sys_user_name,
        content   => template('mediabackup/mediabackups_storage.conf.erb'),
        show_diff => false,
        require   => [ File[$config_dir], File[$sys_user_home], ],
    }

    # identity file used for encryption with age
    file { "${config_dir}/encryption.key":
        ensure    => present,
        mode      => '0400',
        owner     => $sys_user_name,
        group     => $sys_user_name,
        content   => $encryption_key,
        show_diff => false,
        require   => File[$config_dir],
    }

    # extra read-only policy for the recovery account
    file { "${config_dir}/readandlist.json":
        ensure  => present,
        owner   => $sys_user_name,
        group   => $sys_user_name,
        mode    => '0444',
        source  => 'puppet:///modules/mediabackup/readandlist.json',
        require => File[$config_dir],
    }

    # extra read and deletion policy for the deletion account
    # Temporarily applied to the read only account until a separate
    # account is created for it.
    file { "${config_dir}/readlistanddelete.json":
        ensure  => present,
        owner   => $sys_user_name,
        group   => $sys_user_name,
        mode    => '0444',
        source  => 'puppet:///modules/mediabackup/readlistanddelete.json',
        require => File[$config_dir],
    }
    # configuration and credentials to access final storage (S3-compatible
    # cluster on the same dc) for reading and listing (backup recovery)
    file { "${config_dir}/mediabackups_recovery.conf":
        ensure    => present,
        mode      => '0400',
        owner     => $sys_user_name,
        group     => $sys_user_name,
        content   => template('mediabackup/mediabackups_recovery.conf.erb'),
        show_diff => false,
        require   => [
            File[$config_dir],
            File[$sys_user_home],
            File["${config_dir}/readandlist.json"],
        ],
    }

    file { "${defaults_dir}/mediabackups-sync":
        ensure    => present,
        mode      => '0400',
        owner     => $sys_user_name,
        group     => $sys_user_name,
        content   => template('mediabackup/default_mediabackup_sync.erb'),
        show_diff => false,
    }

    git::clone { 'operations/mediawiki-config':
        ensure        => latest,
        update_method => 'checkout',
        directory     => '/srv/mediawiki-config',
        owner         => $sys_user_name,
        group         => $sys_user_name,
    }

    # Services for mediabackups
    $common_subscribe = [
        File["${config_dir}/mediabackups_db.ini"],
        File["${config_dir}/mediabackups_storage.conf"],
    ]

    $systemd.each |String $backup_service, Hash[String, Any] $backup_service_config| {
        $unit_state = $backup_service_config['enabled'] ? {
            undef   => 'absent',
            default => 'present',
        }

        $service_params = $backup_service_config['enabled'] ? {
            true    => { 'ensure' => 'running' },
            default => { 'ensure' => 'stopped', 'enable' => false },
        }

        $subscribe = $backup_service ? {
            'sync'  => $common_subscribe + File["${defaults_dir}/mediabackups-sync"],
            default => $common_subscribe,
        }

        systemd::service { $backup_service_config['name'] :
            ensure         => $unit_state,
            content        => systemd_template($backup_service),
            restart        => true,
            team           => 'Data Persistence',
            require        => [
                Package['mediabackups'],
                User[$sys_user_name],
            ],
            service_params => $service_params,
            subscribe      => $subscribe,
        }

    }
}
