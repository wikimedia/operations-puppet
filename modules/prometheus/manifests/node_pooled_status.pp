# SPDX-License-Identifier: Apache-2.0
# = Define: prometheus::node_pooled_status
#
# Periodically export hosts depool/pool states (via node_exporter textfile collector).
define prometheus::node_pooled_status (
    Wmflib::Ensure $ensure,
) {

    file { '/usr/local/bin/prometheus-pooled-status':
        ensure => stdlib::ensure($ensure, 'file'),
        mode   => '0555',
        owner  => 'root',
        group  => 'root',
        source => 'puppet:///modules/prometheus/usr/local/bin/prometheus-pooled-status.py',
    }

    systemd::timer::job { 'prometheus-node-pooled-status':
        ensure      => $ensure,
        description => 'Regular job to collect pooled status of hosts',
        user        => 'prometheus',
        command     => '/usr/local/bin/prometheus-pooled-status -o /var/lib/prometheus/node.d/pooled_status.prom',
        interval    => {'start' => 'OnCalendar', 'interval' => '*:0/15'}, # every 15 minutes
    }
}
