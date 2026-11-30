# SPDX-License-Identifier: Apache-2.0
# @summary Install external-services-apply, which deploys the changes in the general values file
#   of a Kubernetes cluster to the external-services release of admin_ng. For a cluster that sets
#   external_services_auto_apply in kubernetes::clusters, deploy the additions automatically when
#   Puppet changes the file. Removals stay manual.
# @param deployment_server The FQDN of the active deployment server. Only this host deploys
#   automatically.
# @param general_dir The directory that contains the general values files of the clusters.
class profile::kubernetes::deployment_server::external_services_auto_apply (
    Stdlib::Fqdn     $deployment_server = lookup('deployment_server'),
    Stdlib::Unixpath $general_dir       = lookup('profile::kubernetes::deployment_server::global_config::general_dir', { 'default_value' => '/etc/helmfile-defaults' }),
) {
    stdlib::ensure_packages(['python3-yaml'])

    $script_path = '/usr/local/sbin/external-services-apply'
    file { $script_path:
        ensure => file,
        owner  => 'root',
        group  => 'root',
        mode   => '0544',
        source => 'puppet:///modules/profile/kubernetes/deployment_server/external_services_apply.py',
    }

    $is_active_server = $deployment_server == $facts['networking']['fqdn']

    # Declare the units of all the clusters, so that Puppet removes them when a cluster opts out.
    k8s::fetch_clusters(false).each |String $cluster_name, K8s::ClusterConfig $cluster_config| {
        $ensure = stdlib::ensure($is_active_server and $cluster_config['external_services_auto_apply'])
        $unit_name = "external-services-auto-apply-${cluster_name}"
        $values_path = "${general_dir}/general-${cluster_name}.yaml"

        systemd::unit { "${unit_name}.service":
            ensure  => $ensure,
            content => epp('profile/kubernetes/deployment_server/external-services-auto-apply.service.epp', {
                'cluster_name' => $cluster_name,
                'script_path'  => $script_path,
                'values_path'  => $values_path,
            }),
            require => File[$script_path],
        }

        systemd::service { $unit_name:
            ensure    => $ensure,
            unit_type => 'path',
            restart   => true,
            content   => epp('profile/kubernetes/deployment_server/external-services-auto-apply.path.epp', {
                'cluster_name' => $cluster_name,
                'values_path'  => $values_path,
                'service_unit' => "${unit_name}.service",
            }),
            require   => Systemd::Unit["${unit_name}.service"],
        }

        # systemd::unit accepts only a Wmflib::Team. Use the alertmanager team of the cluster
        # instead, so that the SystemdUnitFailed alert goes to the maintainers of the cluster.
        $team = $cluster_config['alertmanager_team']
        $owner_metric = @("METRIC")
            # HELP systemd_unit_owner The team owner of the systemd unit
            # TYPE systemd_unit_owner gauge
            systemd_unit_owner{team="${team}", name="${unit_name}.service"} 1.0
            systemd_unit_owner{team="${team}", name="${unit_name}.path"} 1.0
            | METRIC
        file { "/var/lib/prometheus/node.d/${unit_name}_owner.prom":
            ensure  => stdlib::ensure($ensure, 'file'),
            content => $owner_metric,
        }
    }
}
