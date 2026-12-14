# SPDX-License-Identifier: Apache-2.0
class profile::airflow_devenv {
  package { 'airflow-devenv':
    ensure => latest,
  }

  file { '/usr/local/bin/airflow-devenv-autoremove':
    ensure => present,
    owner  => 'root',
    group  => 'root',
    mode   => '0744',
    source => 'puppet:///modules/profile/kubernetes/deployment_server/airflow-devenv-autoremove.sh'
  }

  systemd::timer::job { 'airflow-devenv-autoremove':
    ensure      => 'present',
    description => 'Autoremove airflow devenvs which gitsync ref does not exist anymore.',
    user        => 'root',
    command     => '/usr/local/bin/airflow-devenv-autoremove',
    interval    => {
      'start'    => 'OnCalendar',
      'interval' => '*-*-* 01:00:00',
    },
  }

  prometheus::node_textfile { 'prometheus-export-airflow-devenv-metrics':
    ensure   => 'present',
    interval => '*:00:00',
    run_cmd  => '/usr/bin/airflow-devenv report --outfile /var/lib/prometheus/node.d/airflow_devenv.prom',
  }

}
