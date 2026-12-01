# SPDX-License-Identifier: Apache-2.0
# Class: presto::server
#
# Sets up a Presto server, either worker or coordinator or both, depending on settings.
# The default is to set up worker only.
#
# NOTE: Do not include this class on a node that has presto::client.
#
# == Parameters
# [*enabled*]
#   If the Presto server should be running or not.
#
# [*config_properties*]
#   Properties to render into config.properties.
#
# [*node_properties*]
#   Properties to render into node.properties.
#
# [*log_properties*]
#   Properties to render into log.properties.
#
# [*catalogs*]
#   Hash of catalog names to properties.
#   Each entry in this hash will be rendered into a properties file in the
#   /etc/presto/catalogs directory.
#
# [*heap_max*]
#   Max JVM heapsize of Presto server; will be rendered into jvm.properties.
#
# [*java_version*]
#   The Java version that runs the Presto server. This selects the JVM options
#   in jvm.config, because Java 17 does not accept the Java 8 GC logging options.
#
# [*resource_groups_enabled*]
#   If true, enable the file-based resource groups manager: render
#   resource-groups.properties and the resource-groups.json it points at
#   (the JSON holds both the rootGroups and the selectors).
#   Defaults to false so that clusters are unaffected until they opt in.
#
# [*resource_config*]
#   Hash of values used to render resource-groups.json. Only used when
#   $resource_groups_enabled is true.
#
# [*spill_enabled*]
#   If true, create the on-disk spill directory under node.data-dir and adds
#   'spill-enabled: true' in the '/etc/presto/config.properties' file.
#
# [*join_spill_enabled*]
#   Fine-tune memory spills for JOIN statements
#
# [*system_access_control_rules*]
#   Rules for the file-based system access control (catalogs, principals,
#   schemas). If set, render access-control.properties and the rules into
#   /etc/presto/system-rules.json. Only the coordinator enforces system access
#   control, so set this on coordinators only. Default: undef (allow-all).
#
# [*access_control_rules*]
#   Hash of rule set names to connector access control rules. Each entry is
#   rendered into /etc/presto/<name>-rules.json. A catalog uses a rule set
#   with 'security.config-file' in its properties. The connector reads this
#   file when it starts on each node, so set this on coordinators and workers.
#   Default: {}
#
class presto::server (
    Boolean $enabled                    = true,
    Hash    $config_properties          = {},
    Hash    $node_properties            = {},
    Hash    $log_properties             = {},
    Hash    $catalogs                   = {},
    String  $heap_max                   = '2G',
    Enum['8', '17'] $java_version       = '8',
    Optional[String] $extra_jvm_configs = undef,
    Boolean $resource_groups_enabled    = false,
    Hash    $resource_config            = {},
    Boolean $spill_enabled              = false,
    Boolean $join_spill_enabled         = false,
    Optional[Hash] $system_access_control_rules = undef,
    Hash[String, Hash] $access_control_rules    = {},
) {
    if defined(Class['presto::client']) {
        fail('Class presto::client and presto::server should not be included on the same node; presto::server will include the presto-cli package itself.')
    }

    stdlib::ensure_packages('presto-cli')
    stdlib::ensure_packages('presto-server')

    # Explicitly adding the 'presto' user
    # to the catalog, even if created by the presto-server package,
    # to allow other resources to require it.
    user { 'presto':
        gid        => 'presto',
        comment    => 'Presto',
        home       => '/var/lib/presto',
        shell      => '/bin/bash',
        managehome => false,
        system     => true,
        require    => Package['presto-server'],
    }

    $default_config_properties = {
        'coordinator'                        => false,
        'node-scheduler.include-coordinator' => false,
        # Use non-default http port to avoid conflicts with commonly used 8080
        'http-server.http.port'              => 8280,
        'jmx.rmiregistry.port'               => 8279,
        'discovery.uri'                      => 'http://localhost:8280',
        'experimental.spill-enabled'         => $spill_enabled,
        'experimental.join-spill-enabled'    => $join_spill_enabled,
    }

    $default_node_properties = {
        'node.environment' => 'test',
        # If node.id is not provided, then we will default to using the node's
        # fqdn with . replaced by -.
        'node.id'          => inline_template('<%= @facts["networking"]["fqdn"].tr(\'.\', \'-\') %>'),
        'node.data-dir'    => '/var/lib/presto',
    }

    $default_log_properties = {
        'com.facebook.presto' => 'INFO',
    }

    presto::properties { 'config':
        properties            => $default_config_properties + $config_properties,
        may_contain_passwords => true,
    }

    $final_node_properties = $default_node_properties + $node_properties
    presto::properties { 'node':
        properties => $final_node_properties,
    }

    presto::properties { 'log':
        properties => $default_log_properties + $log_properties,
    }

    $data_dir = $final_node_properties['node.data-dir']
    file { '/etc/presto/jvm.config':
        content => template('presto/jvm.config.erb'),
    }

    # The file resource group manager is configured through its own
    # resource-groups.properties (NOT config.properties), which points at a
    # single JSON file holding both the rootGroups and the selectors.
    if $resource_groups_enabled {
        presto::properties { 'resource-groups':
            properties => {
                'resource-groups.configuration-manager' => 'file',
                'resource-groups.config-file'           => '/etc/presto/resource-groups.json',
            },
        }
        file { '/etc/presto/resource-groups.json':
            content => template('presto/resource-groups.json.erb'),
        }
    }

    # Without access-control.properties the system access control is
    # allow-all. Any authenticated client can then set any user name.
    if $system_access_control_rules {
        presto::properties { 'access-control':
            properties => {
                'access-control.name'  => 'file',
                'security.config-file' => '/etc/presto/system-rules.json',
            },
        }
        file { '/etc/presto/system-rules.json':
            content => $system_access_control_rules.stdlib::to_json_pretty,
            owner   => 'presto',
            group   => 'presto',
            mode    => '0444',
            require => Package['presto-server'],
        }
    }

    # Connector access control rules. Catalogs refer to these files with
    # 'security.config-file'. The service must not start before they exist.
    $access_control_rules.each |String $rules_name, Hash $rules| {
        file { "/etc/presto/${rules_name}-rules.json":
            content => $rules.stdlib::to_json_pretty,
            owner   => 'presto',
            group   => 'presto',
            mode    => '0444',
            require => Package['presto-server'],
            before  => Service['presto-server'],
        }
    }

    # Ensure presto catalog properties files are created for each
    # defined catalog. Using ensure_resources allows us to create
    # an entry for each defined catalog without having to
    # manually declare each one.
    ensure_resources('::presto::catalog', $catalogs)

    # Make sure the $data_dir exists
    if !defined(File[$data_dir]) {
        file { $data_dir:
            ensure  => 'directory',
            owner   => 'presto',
            group   => 'presto',
            mode    => '0755',
            require => Package['presto-server'],
            before  => Service['presto-server'],
        }
    }

    # Ensure log folder is owned by presto user
    if !defined(File["${data_dir}/var"]) {
        file { "${data_dir}/var":
            ensure  => 'directory',
            owner   => 'presto',
            group   => 'presto',
            mode    => '0755',
            require => Package['presto-server'],
            before  => Service['presto-server'],
        }
    }
    if !defined(File["${data_dir}/var/log"]) {
        file { "${data_dir}/var/log":
            ensure  => 'directory',
            owner   => 'presto',
            group   => 'presto',
            mode    => '0755',
            require => Package['presto-server'],
            before  => Service['presto-server'],
        }
    }

    # Spill-to-disk target directory. Only created where spilling is enabled.
    if $spill_enabled and !defined(File["${data_dir}/var/spill"]) {
        file { "${data_dir}/var/spill":
            ensure  => 'directory',
            owner   => 'presto',
            group   => 'presto',
            mode    => '0755',
            require => Package['presto-server'],
            before  => Service['presto-server'],
        }
    }

    # By default Presto writes its logs out to $data_dir/var/log.
    # Symlink /var/log/presto to this location.
    if !defined(File['/var/log/presto']) {
        file { '/var/log/presto':
            ensure  => "${data_dir}/var/log",
            require => File[$data_dir],
        }
    }

    # Output Presto server logs to $data_dir/var/log/server.log and
    # reotate the server.log file.  http-request.log is rotated and managed
    # by Presto itself.
    logrotate::conf { 'presto-server':
        content => template('presto/logrotate.conf.erb'),
        require => Package['presto-server'],
    }
    rsyslog::conf { 'presto-server':
        content => template('presto/rsyslog.conf.erb'),
        require => Logrotate::Conf['presto-server'],
    }

    # The umask is required when using the alluxio cache, so that cached HDFS
    # files are not world-readable. See #T266641 for more information.
    # The (Re)Start config was added to avoid an OOM condition taking out the
    # service without auto-restarting (the OOM condition needs to be addressed
    # as well, but this buys us time). See T446158.
    systemd::override { 'presto-umask':
        unit    => 'presto-server',
        content => @(EOT)
        [Unit]
        StartLimitIntervalSec=30min
        StartLimitBurst=5

        [Service]
        UMask=0027
        Restart=on-failure
        RestartSec=10s
        |EOT
    }

    $service_ensure = $enabled ? {
        false   => 'stopped',
        default => 'running',
    }

    $base_service_require = [
        Presto::Properties['config'],
        Presto::Properties['node'],
        Presto::Properties['log'],
        File['/etc/presto/jvm.config'],
        File['/var/log/presto'],
        Rsyslog::Conf['presto-server'],
        Systemd::Override['presto-umask'],
    ]
    $resource_groups_require = $resource_groups_enabled ? {
        true    => [
            Presto::Properties['resource-groups'],
            File['/etc/presto/resource-groups.json'],
        ],
        default => [],
    }
    $system_access_control_require = $system_access_control_rules ? {
        undef   => [],
        default => [
            Presto::Properties['access-control'],
            File['/etc/presto/system-rules.json'],
        ],
    }
    $service_require = $base_service_require + $resource_groups_require + $system_access_control_require

    # Start the Presto server.
    # Presto will not auto restart on config changes.
    service { 'presto-server':
        ensure  => $service_ensure,
        require => $service_require,
    }
}
