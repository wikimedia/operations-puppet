# Deployment Server - including kubernetes stuff.
class role::deployment_server::kubernetes {

    include role::deployment_server
    # Kubernetes deployments
    include profile::kubernetes::deployment_server
    include profile::kubernetes::client
    include profile::kubernetes::deployment_server::helmfile
    include profile::kubernetes::deployment_server::external_services_auto_apply
    include profile::kubernetes::deployment_server::monitoring
    include profile::kubernetes::deployment_server::mediawiki
    include profile::kubernetes::deployment_server::sophroid_config
    include profile::kubernetes::deployment_server::deploy_service
    # Image catalog is no longer needed, so we only leave it in place for the
    # old Bullseye hosts.
    if debian::codename::eq('bullseye') {
        include profile::imagecatalog
    }
    include profile::docker::engine
    include profile::docker::ferm
    include profile::docker::prune_old_images
    include profile::airflow_devenv
    include profile::mariadb::client
}
