# SPDX-License-Identifier: Apache-2.0
# == Class: profile::webperf::processors
#
# Provision the webperf data processors. Consumes from EventLogging (via Kafka),
# and produces to Prometheus, and Graphite (via StatsD).
#
# Contact: Performance Team
# See also: <https://wikitech.wikimedia.org/wiki/Webperf>
#
# Services:
#
# - statsv
# - navtiming
#
class profile::webperf::processors(
    String       $statsd        = lookup('statsd'),
    Stdlib::Fqdn $graphite_host = lookup('graphite_host'),
    Array[Variant[Integer, Float]] $histogram_buckets = lookup('profile::webperf::processors::histogram_buckets', { 'default_value' => [0.005,0.01,0.025,0.05,0.1,0.25,0.5,1,2.5,5,10,30,60],}),
    Optional[String] $kafka_cluster_statsv = lookup('profile::webperf::processors::kafka_cluster_statsv', { 'default_value' => undef }),
    String $kafka_cluster_navtiming = lookup('profile::webperf::processors::kafka_cluster_navtiming', { 'default_value' => 'jumbo-eqiad' }),
){

    $statsd_parts = split($statsd, ':')
    $statsd_host = $statsd_parts[0]
    $statsd_port = 0 + Integer($statsd_parts[1])

    # In production, statsv is on main kafka, not analytics or jumbo kafka.
    # Note that at any given time, all statsv varnishkafka producers are
    # configured to send to only one kafka cluster (usually main-eqiad).
    # statsv in an inactive datacenter will not process any messages, as
    # varnishkafka will not produce any messages to that DC's kafka cluster.
    # This is configured by the value of the hiera param
    # profile::cache::kafka::statsv::kafka_cluster_name when the statsv varnishkafka
    # profile is included (as of this writing on text caches).
    $_kafka_cluster_statsv = $kafka_cluster_statsv ? {
      undef   => "main-${::site}",
      default => $kafka_cluster_statsv,
    }
    $kafka_statsv_config = kafka_config($_kafka_cluster_statsv)
    $kafka_statsv_brokers = $kafka_statsv_config['brokers']['ssl_string']

    $kafka_ssl_cafile = profile::base::certificates::get_trusted_ca_path()

    class { '::webperf::statsv':
        kafka_brokers           => $kafka_statsv_brokers,
        kafka_security_protocol => 'SSL',
        statsd_host             => $statsd_host,
        statsd_port             => $statsd_port,
        # Point --dogstatsd to Prometheus via statsd_exporter (T355837)
        dogstatsd_host          => '127.0.0.1',
        dogstatsd_port          => 9125,
        kafka_ssl_cafile        => $kafka_ssl_cafile,
    }
    class { 'profile::prometheus::statsd_exporter':
        prometheus_instance => 'ext',
        relay_address       => '', # unset to disable relaying
        timer_type          => 'histogram',
        histogram_buckets   => $histogram_buckets
    }

    # In production, EventLogging is on the jumbo kafka. Unlike the main one,
    # this is not yet mirrored to other data centers, so for prod, assume
    # eqiad.
    $kafka_navtiming_config  = kafka_config($kafka_cluster_navtiming)
    $kafka_navtiming_brokers = $kafka_navtiming_config['brokers']['ssl_string']

    # Aggregate client-side latency measurements collected via the
    # NavigationTiming MediaWiki extension and send them to Graphite.
    # See <https://www.mediawiki.org/wiki/Extension:NavigationTiming>
    class { '::webperf::navtiming':
        kafka_brokers           => $kafka_navtiming_brokers,
        kafka_security_protocol => 'SSL',
        statsd_host             => $statsd_host,
        statsd_port             => $statsd_port,
        kafka_ssl_cafile        => $kafka_ssl_cafile,
    }

    # navtiming exports Prometheus metrics on port 9230.
    if $::realm == 'labs' {
        firewall::service { 'prometheus-navtiming-exporter':
            proto    => 'tcp',
            port     => 9230,
            src_sets => ['LABS_NETWORKS'],
        }
    }
}
