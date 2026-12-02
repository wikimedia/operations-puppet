# == Class role::kafka::jumbo::broker
# Sets up a Kafka broker in the 'jumbo' Kafka cluster.
#
class role::kafka::jumbo::broker {
    include profile::firewall
    include profile::kafka::broker
    # Disabled unless profile::kafka::configurator::runner_host is set for the cluster
    include profile::kafka::configurator

    include profile::base::production
}
