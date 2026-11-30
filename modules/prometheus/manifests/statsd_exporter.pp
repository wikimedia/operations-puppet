# == Define: prometheus::statsd_exporter
#
# Prometheus exporter for statsd metrics.
#
# = Parameters
#
# [*mappings*]
#   The mappings configuration for statsd exporter.
#   See also https://github.com/prometheus/statsd_exporter#metric-mapping-and-configuration
#
# [*relay_address*]
#   The host:port address where to relay received UDP traffic.
#
# [*listen_address*]
#   The host:port address where to listen for Prometheus connections.
#
# [*arguments*]
#   Additional command line arguments for prometheus-statsd-exporter.
#
# [*timer_type*]
#   summary or histogram
#
# [*histogram_buckets*]
#   Buckets for the histogram. An array of floats. Defaults to what upstream
#   defaults to
#
# [*prometheus_instance*]
#   This determines which prometheus instance scrapes these statsd metrics.
#   defaults to 'ops'
#
# [*ttl*]
#   Defines expriation time for stale metrics.
#   Valid values are integer duration(s) with valid time unit(s): ns, us, ms, s, m, h. Can be combined, e.g 1h30m.
#   defaults to '0' - metrics do not expire
#
class prometheus::statsd_exporter (
    Enum['summary', 'histogram'] $timer_type,
    Array[Variant[Integer, Float]] $histogram_buckets,
    Array[Hash] $mappings = [],
    String $relay_address = '',
    String $listen_address = ':9112',
    String $arguments = '',
    Boolean $enable_scraping = true,
    String $prometheus_instance = 'ops',
    String $ttl = '0'
) {
    stdlib::ensure_packages('prometheus-statsd-exporter')

    $basedir = '/etc/prometheus'
    $config = "${basedir}/statsd_exporter.conf"
    $defaults = {
      'timer_type' => $timer_type,
      'buckets'    => $histogram_buckets,
      'quantiles'  => [
        { 'quantile' => 0.99,
          'error'    => 0.001  },
        { 'quantile' => 0.95,
          'error'    => 0.001  },
        { 'quantile' => 0.75,
          'error'    => 0.001  },
        { 'quantile' => 0.50,
          'error'    => 0.005  },
      ],
      'ttl' => $ttl
    }

    if (!defined(File[$basedir])) {
        file { $basedir:
            ensure => directory,
            mode   => '0555',
            owner  => 'root',
            group  => 'root',
        }
    }

    file { $config:
        content => stdlib::to_yaml({'defaults' => $defaults, 'mappings' => $mappings}),
        owner   => 'root',
        group   => 'root',
        mode    => '0444',
        notify  => Service['prometheus-statsd-exporter'],
    }

    $relay_arg = $relay_address ? {
        ''      => '',
        default => "--statsd.relay-address=${relay_address}",
    }

    file { '/etc/default/prometheus-statsd-exporter':
        ensure  => present,
        mode    => '0444',
        owner   => 'root',
        group   => 'root',
        content => join(['ARGS="',
            "--statsd.mapping-config=${config}",
            $relay_arg,
            "--web.listen-address=${listen_address}",
            $arguments,
        '"'], ' '),
        notify  => Service['prometheus-statsd-exporter'],
    }

    service { 'prometheus-statsd-exporter':
        ensure  => running,
    }

    profile::auto_restarts::service { 'prometheus-statsd-exporter': }
}
