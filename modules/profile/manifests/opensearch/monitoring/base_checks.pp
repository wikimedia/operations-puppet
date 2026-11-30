# SPDX-License-Identifier: Apache-2.0
# @summary Removes the OpenSearch Icinga checks, replaced by alerts in the
#   alerts repo (team-search-platform/cirrussearch.yaml, team-sre/opensearch.yaml).
#   TODO: remove this class once the checks are absent everywhere (T371083).
class profile::opensearch::monitoring::base_checks {
    require ::profile::opensearch::server

    class { 'icinga::elasticsearch::base_plugin': }

    $configured_ports = $::profile::opensearch::server::filtered_instances.reduce([]) |$ports, $instance_params| {
        $ports + [$instance_params[1]['http_port']]
    }

    $configured_ports.each |$port| {
        nrpe::monitor_service { "opensearch_shards_${port}":
            ensure       => absent,
            nrpe_command => "/usr/lib/nagios/plugins/check_elasticsearch.py --url http://localhost:${port}",
            description  => "OpenSearch health check for shards on ${port}",
        }

        nrpe::monitor_service { "opensearch_unassigned_shard_check_${port}":
            ensure       => absent,
            nrpe_command => "/usr/lib/nagios/plugins/check_elasticsearch_unassigned_shards.py --url http://localhost:${port}",
            description  => "OpenSearch unassigned shard check - ${port}",
        }
    }
}
