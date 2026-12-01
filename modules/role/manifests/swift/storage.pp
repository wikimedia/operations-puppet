class role::swift::storage {
    include profile::base::production
    include profile::firewall
    include profile::conftool::client
    include profile::swift::storage
    include toil::systemd_scope_cleanup

    include profile::prometheus::statsd_exporter

    include profile::swift::performance
}
