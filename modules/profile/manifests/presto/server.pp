# SPDX-License-Identifier: Apache-2.0
# == Class profile::presto::server
#
# Sets up a presto server in a presto cluster.
# By default this node will be set up as a worker node.  To enable the
# coordinator or discovery, provide appropriate settings in $config_properties.
#
# See also: https://prestodb.io/docs/current/installation/deployment.html
#
# == Parameters
#
# [*cluster_name*]
#   Name of the Presto cluster.  This will be used as the default node.environment.
#
# [*discovery_uri*]
#   URI to the Presto discovery server.
#
# [*enabled*]
#   Allows selectively disabling nodes within the cluster. Default: true
#
# [*node_properties*]
#   Specific node.properties settings. This profile attempts to use sane defaults.
#   Only set this if you need to override them.  Note that node.id will be
#   set automatically by the presto::server module class based on the current node's
#   $::fqdn.
#
# [*config_properties*]
#   Specific config.properties settings. This profile attempts to use sane defaults.
#   Only set this if you need to override them.
#
# [*resource_groups_enabled*]
#   Enable the file-based resource groups manager on this cluster. Default: false
#
# [*resource_config*]
#   Hash of overrides for the resource groups limits/weights rendered into
#   resource-groups.json. Merged over $default_resource_config. Only used when
#   $resource_groups_enabled is true.
#
# [*spill_enabled*]
#   Create the on-disk spill directory and add the configuration file property.
#
# [*join_spill_enabled*]
#   Fine-tune spills for JOIN statements
#
# [*system_access_control_rules*]
#   Rules for the file-based system access control, rendered into
#   /etc/presto/system-rules.json. Set this on coordinators only.
#   Default: undef (allow-all)
#
# [*access_control_rules*]
#   Hash of rule set names to connector access control rules, rendered into
#   /etc/presto/<name>-rules.json. Catalogs use them with 'security.config-file'.
#   Set this on coordinators and workers. Default: {}
#
# [*log_properties*]
#   Specific log.properties settings.
#
# [*heap_max*]
#   -Xmx argument. Default: 2G
#
# [*java_version*]
#   The Java version that runs the Presto server. Selects the JVM options in jvm.config.
#   Default: '8'
#
# [*generate_certificate*]
#   Use the pki::get_cert function to generate a certificate for TLS authentication,
#   using the discovery CA, as opposed to using the Puppet CA certificates. If this
#   option is enabled, a certificate will be generated using the host's $::fqdn.
#   Default: false
#
# [*ssl_certnames*]
#   Optional array of SubjectAltNames that should be added to a certificate generated
#   by the pki::get_cert function. This is only used if generate_certificates is true.
#   Default: []
#
#  [*presto_clusters_secrets*]
#    Hash of available/configured Presto clusters and their secret properties,
#    like passwords, etc..
#    The following values will be checked in the hash table only if TLS/Kerberos
#    configs are enabled (see in the code for the exact values).
#      - 'ssl_keystore_password'
#      - 'ssl_trustore_password'
#    Default: {}
#
class profile::presto::server (
    String        $cluster_name              = lookup('profile::presto::cluster_name'),
    String        $discovery_uri             = lookup('profile::presto::discovery_uri'),
    Boolean       $enabled                   = lookup('profile::presto::enabled', { 'default_value' => true }),
    Hash          $node_properties           = lookup('profile::presto::server::node_properties', { 'default_value' => {} }),
    Hash          $config_properties         = lookup('profile::presto::server::config_properties', { 'default_value' => {} }),
    Boolean       $resource_groups_enabled   = lookup('profile::presto::server::resource_groups_enabled', { 'default_value' => false }),
    Hash          $resource_config           = lookup('profile::presto::server::resource_config', { 'default_value' => {} }),
    Boolean       $spill_enabled             = lookup('profile::presto::server::spill_enabled', { 'default_value' => false }),
    Boolean       $join_spill_enabled        = lookup('profile::presto::server::join_spill_enabled', { 'default_value' => false }),
    Hash          $catalogs                  = lookup('profile::presto::server::catalogs', { 'default_value' => {} }),
    Optional[Hash] $system_access_control_rules = lookup('profile::presto::server::system_access_control_rules', { 'default_value' => undef }),
    Hash[String, Hash] $access_control_rules = lookup('profile::presto::server::access_control_rules', { 'default_value' => {} }),
    Hash          $log_properties            = lookup('profile::presto::server::log_properties', { 'default_value' => {} }),
    String        $heap_max                  = lookup('profile::presto::server::heap_max', { 'default_value' => '2G' }),
    Enum['8', '17'] $java_version            = lookup('profile::presto::server::java_version', { 'default_value' => '8' }),
    Array[String] $ssl_certnames             = lookup('profile::presto::server::ssl_certnames', { 'default_value' => [] }),
    Boolean       $generate_certificate      = lookup('profile::presto::server::generate_certificate', { 'default_value' => false }),
    Boolean       $use_kerberos              = lookup('profile::presto::use_kerberos', { 'default_value' => true }),
    Boolean       $monitoring_enabled        = lookup('profile::presto::monitoring_enabled', { 'default_value' => false }),
    Array[String] $firewall_access           = lookup('profile::presto::server::firewall_access'),
    Optional[Hash[String, Hash[String, String]]] $presto_clusters_secrets = lookup('presto_clusters_secrets', { 'default_value' => {} }),
) {
    # node.environment must not contain any -
    $sanitize_cluster_name = regsubst($cluster_name, '-', '', 'G')
    $default_node_properties = {
        'node.environment'              => $sanitize_cluster_name,
        'node.data-dir'                => '/srv/presto',
        'node.internal-address-source' => 'FQDN',
    }

    $default_config_properties = {
        'jmx.rmiregistry.port'               => 8279,
        'discovery.uri'                      => $discovery_uri,

        # flat will try to schedule splits on the host where the data is located by reserving
        # 50% of the work queue for local splits. It is recommended to use flat for clusters
        # where distributed storage runs on the same nodes as Presto workers.
        # You should change this if your Presto cluster is not colocated with storage.
        'node-scheduler.network-topology'    => 'flat',

        # Enables accessing the Presto UI over http. Access it as follows:
        # ssh -NL 8280:an-test-coord1002.eqiad.wmnet:8280 an-test-coord1002.eqiad.wmnet
        # (for the test cluster, for the production cluster use an-coord1003).
        # Then visit http://localhost:8280 (which should redirect to http://localhost:8280/ui/)
        'http-server.http.port'              => 8280,
        'http-server.http.enabled'           => true,
    }

    if $use_kerberos {
        $hostname_suffix = $::realm ? {
            'labs'  => '.eqiad.wmflabs',
            default => "${::site}.wmnet",
        }

        $keystore_password = $presto_clusters_secrets[$cluster_name]['ssl_keystore_password']
        $ssl_keystore_path = '/etc/presto/ssl/server.p12'
        $ssl_truststore_path = '/etc/ssl/certs/java/cacerts'
        $ssl_truststore_password = 'changeit'

        if $generate_certificate {
            # Generate a certificate for each presto server. These will be used to secure traffic between
            # 1) the clients and the co-ordinator and 2) between each server in the cluster
            # The co-ordinator will use several SubJectAltNames in order to support DNS discovery
            $ssl_cert = profile::pki::get_cert('discovery2026', $facts['networking']['fqdn'], {
                'hosts'  => $ssl_certnames,
                'outdir' => '/etc/presto/ssl',
                'owner'  => 'presto',
                notify   => Sslcert::X509_to_pkcs12['presto_keystore'],
                require  => Package['presto-server'],
                }
            )
            sslcert::x509_to_pkcs12 { 'presto_keystore' :
                owner       => 'presto',
                group       => 'presto',
                public_key  => $ssl_cert['chained'],
                private_key => $ssl_cert['key'],
                outfile     => $ssl_keystore_path,
                password    => $keystore_password,
                require     => Package['presto-server'],
                notify      => Service['presto-server'],
            }
        } else {
            # TODO: consider using profile::pki::get_cert
            puppet::expose_agent_certs { '/etc/presto':
                user         => 'root',
                group        => 'presto',
                provide_p12  => true,
                provide_pem  => false,
                p12_password => $keystore_password,
                require      => Package['presto-server'],
            }
        }

        file { '/usr/local/bin/presto':
            owner   => 'root',
            group   => 'root',
            mode    => '0555',
            content => template('profile/presto/presto_client_ssl_kerberos.erb'),
            require => Package['presto-server'],
        }
    }

    if $presto_clusters_secrets[$cluster_name] {
        $ssl_keystore_password = $presto_clusters_secrets[$cluster_name]['ssl_keystore_password']
        $default_ssl_properties = {
            'http-server.https.keystore.path' => $ssl_keystore_path,
            'http-server.https.keystore.key' => $ssl_keystore_password,
            'internal-communication.https.required' => true,
            'internal-communication.https.keystore.path' => $ssl_keystore_path,
            'internal-communication.https.keystore.key' => $ssl_keystore_password,
            'internal-communication.https.trust-store-path' => '/etc/ssl/certs/java/cacerts',
            'internal-communication.https.trust-store-password' => 'changeit',
            'http-server.https.port' => 8281,
            'http-server.https.enabled' => true,
        }
    } else {
        $default_ssl_properties = {}
    }

    if $use_kerberos {
        $default_kerberos_properties = {
            'internal-communication.kerberos.enabled' => true,
            'http-server.authentication.type' => 'KERBEROS',
            'http.authentication.krb5.config' => '/etc/krb5.conf',
            'http.server.authentication.krb5.keytab' => '/etc/security/keytabs/presto/presto.keytab',
            'http.server.authentication.krb5.service-name' => 'presto',
        }
    } else {
        $default_kerberos_properties = {}
    }

    # Sensible defaults for the resource groups manager. Only consumed when
    # $resource_groups_enabled is true; hieradata overrides individual values.
    $default_resource_config = {
        # global
        'glob_mem_limit'         => '100%',
        'glob_concur_limit'      => 40,
        'glob_max_queued'        => 400,
        # superset (parent of dashboards and sqllab)
        'ss_mem_limit'           => '50%',
        'ss_concur_limit'        => 15,
        'ss_max_queued'          => 70,
        'ss_sched_weight'        => 6,
        # superset dashboards and charts
        'ss_dash_mem_limit'      => '45%',
        'ss_dash_concur_limit'   => 12,
        'ss_dash_max_queued'     => 40,
        'ss_dash_sched_weight'   => 3,
        'ss_dash_time_limit'     => '10m',
        # superset SQL Lab
        'ss_sqllab_mem_limit'    => '25%',
        'ss_sqllab_concur_limit' => 7,
        'ss_sqllab_max_queued'   => 30,
        'ss_sqllab_sched_weight' => 1,
        'ss_sqllab_time_limit'   => '30m',
        # growthbook
        'gb_mem_limit'           => '40%',
        'gb_concur_limit'        => 8,
        'gb_max_queued'          => 200,
        'gb_sched_weight'        => 3,
        'gb_time_limit'          => '30m',
        # standard
        'std_mem_limit'          => '20%',
        'std_concur_limit'       => 15,
        'std_max_queued'         => 100,
        'std_sched_weight'       => 2,
        'std_time_limit'         => '30m',
    }

    # Merge in any overrides for properties
    $_node_properties = $default_node_properties + $node_properties
    $_config_properties = $default_config_properties + $config_properties + $default_ssl_properties + $default_kerberos_properties
    $_resource_config = $default_resource_config + $resource_config

    if $monitoring_enabled {
        include ::profile::presto::monitoring::server
        $jmx_agent_port = $::profile::presto::monitoring::server::prometheus_jmx_exporter_server_port
        $jmx_agent_config_file = $::profile::presto::monitoring::server::jmx_exporter_config_file
        $extra_jvm_configs = "-javaagent:/usr/share/java/prometheus/jmx_prometheus_javaagent.jar=[::]:${jmx_agent_port}:${jmx_agent_config_file}"
    } else {
        $extra_jvm_configs = undef
    }

    class { '::presto::server':
        enabled                     => $enabled,
        node_properties             => $_node_properties,
        config_properties           => $_config_properties,
        resource_groups_enabled     => $resource_groups_enabled,
        resource_config             => $_resource_config,
        spill_enabled               => $spill_enabled,
        join_spill_enabled          => $join_spill_enabled,
        log_properties              => $log_properties,
        catalogs                    => $catalogs,
        system_access_control_rules => $system_access_control_rules,
        access_control_rules        => $access_control_rules,
        heap_max                    => $heap_max,
        java_version                => $java_version,
        extra_jvm_configs           => $extra_jvm_configs,
    }

    if $presto_clusters_secrets[$cluster_name] {
        firewall::service { 'presto-https':
            proto    => 'tcp',
            port     => $_config_properties['http-server.https.port'],
            src_sets => $firewall_access,
        }
    } else {
        firewall::service { 'presto-http':
            proto    => 'tcp',
            port     => $_config_properties['http-server.http.port'],
            src_sets => $firewall_access,
        }
    }

    firewall::service { 'presto-jmx-rmiregistry':
        proto    => 'tcp',
        port     => $_config_properties['jmx.rmiregistry.port'],
        src_sets => $firewall_access,
    }
}
