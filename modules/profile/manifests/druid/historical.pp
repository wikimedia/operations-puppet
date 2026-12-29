# SPDX-License-Identifier: Apache-2.0
# Class: profile::druid::historical
#
class profile::druid::historical(
    Hash[String, Any] $properties            = lookup('profile::druid::historical::properties', {'default_value' => {}}),
    Hash[String, String] $env                = lookup('profile::druid::historical::env', {'default_value' => {}}),
    Boolean $daemon_autoreload               = lookup('profile::druid::daemons_autoreload', {'default_value' => true}),
    Optional[Array[String]] $firewall_access = lookup('profile::druid::firewall_access'),
    Boolean $monitoring_enabled              = lookup('profile::druid::historical::monitoring_enabled', {'default_value' => false}),
    Boolean $restart_on_failure              = lookup('profile::druid::historical::restart_on_failure', {'default_value' => false}),
) {

    require ::profile::druid::common

    # If monitoring is enabled, then include the monitoring profile and set $java_opts
    # for exposing the Prometheus JMX Exporter in the Druid Broker process.
    if $monitoring_enabled {
        require ::profile::druid::monitoring::historical
        $monitoring_java_opts = $::profile::druid::monitoring::historical::java_opts
    } else {
        $monitoring_java_opts = undef
    }

    # The suggestion for the Historical daemon is to set the
    # druid.processing.numThreads to ncores.
    # https://druid.apache.org/docs/latest/operations/basic-cluster-tuning.html#process-specific-guidelines
    # This is useful since we have historicals running on different hw.
    # As consequence, the MaxDirectMemorySize java opt needs to be set according to a formula, otherwise
    # the Historical will refuse to start.
    if !('druid.processing.numThreads' in $properties) {
        $extra_properties = {
            'druid.processing.numThreads' => $facts['processors']['count']
        }
        # max direct memory = druid.processing.buffer.sizeBytes[268,435,456] * (druid.processing.numMergeBuffers[10] + druid.processing.numThreads[64] + 1)
        $max_direct_memory = Integer($properties['druid.processing.buffer.sizeBytes']) * (Integer($properties['druid.processing.numMergeBuffers']) + Integer($facts['processors']['count']) + 1)
        $max_direct_memory_java_opt = "-XX:MaxDirectMemorySize=${max_direct_memory}"
    } else {
        $extra_properties = {}
        $max_direct_memory = undef
        $max_direct_memory_java_opt = undef
    }

    if $monitoring_java_opts or $max_direct_memory_java_opt {
        if $env['DRUID_EXTRA_JVM_OPTS'] {
            $druid_extra_env_var = {
                'DRUID_EXTRA_JVM_OPTS' => "${env['DRUID_EXTRA_JVM_OPTS']} ${max_direct_memory_java_opt} ${monitoring_java_opts}"
            }
        } else {
            $druid_extra_env_var = {
                'DRUID_EXTRA_JVM_OPTS' => "${max_direct_memory} ${monitoring_java_opts}"
            }
        }
    }

    $class_prefix = 'org.apache.druid'

    # Druid historical Service
    class { '::druid::historical':
        properties       => stdlib::merge($properties, $extra_properties),
        env              => stdlib::merge($env, $druid_extra_env_var),
        should_subscribe => $daemon_autoreload,
        logger_prefix    => $class_prefix,
    }

    # Have systemd restart the historical if it dies, for example when it is
    # killed by the kernel OOM killer or exits because of
    # -XX:+ExitOnOutOfMemoryError, rather than waiting for the next Puppet run.
    # The start limit stops a crash loop. Once it is reached, Puppet starts
    # the service again on a later run, after the interval has passed.
    $restart_override = @(OVERRIDE)
        [Unit]
        StartLimitIntervalSec=30min
        StartLimitBurst=3

        [Service]
        Restart=on-failure
        RestartSec=30s
        | OVERRIDE

    systemd::override { 'restart-on-failure':
        ensure  => stdlib::ensure($restart_on_failure),
        unit    => 'druid-historical',
        content => $restart_override,
    }

    firewall::service { 'druid-historical':
        proto    => 'tcp',
        port     => $::druid::historical::runtime_properties['druid.port'],
        src_sets => $firewall_access,
    }
}
