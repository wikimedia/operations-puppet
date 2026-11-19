# SPDX-License-Identifier: Apache-2.0
# @summary converge live Kafka topic configuration to Puppet-declared state
#
# Renders the desired topic configuration from hieradata and runs
# kafka-configurator against the local cluster to converge it.
#
# The tool is a reconcile-and-exit CLI, not a daemon. Divergence has two
# sources -- the declared state changed (hieradata), or the live cluster
# was mutated out-of-band -- and each gets its own trigger into the same
# systemd oneshot unit:
#
#   * Puppet notifies the unit whenever the rendered desired state
#     changes, so a merged hieradata change converges within one agent
#     run rather than waiting for the next tick
#   * A timer runs it on a schedule, bounding the lifetime of drift
#     Puppet cannot see: a hand-run `kafka configs --alter` changes the
#     cluster without changing any file on any host
#
# @param runner_host
#   The single host allowed to converge this cluster. Every other host
#   ensures the runner artifacts are absent, so only one broker
#   converges the cluster, apart from the old and new runner
#   overlapping until the old host's next Puppet run. Moving
#   runner_host (or unsetting it) tears down the old runner rather
#   than leaving its timer converging a frozen desired state. The
#   broker roles include this class on every broker, so the default
#   is unset: nobody runs.
# @param topics
#   Desired per-topic configuration overrides, as
#   {topic => {config => {key => value}}}. Topics absent from the
#   cluster are skipped; overrides not listed here are left alone.
# @param features
#   Feature settings passed to kafka-configurator.
# @param dry_run
#   True (the default) passes --dry-run, so runs report the pending diff
#   without writing; a cluster stays in this mode until its dry-run
#   output has shown no unexpected changes for long enough to trust it.
#   Set false to let the tool apply the diff.
# @param interval
#   systemd OnCalendar expression for how often to reconcile actual
#   state with desired state.
# @param bootstrap
#   librdkafka bootstrap.servers value, so host:port (or a comma
#   separated list of them) rather than a bare hostname.
#   Defaults to this host's own listener, TLS when the broker has
#   ssl_enabled and plaintext otherwise; metadata discovery finds the
#   rest of the cluster from there. Not localhost, whose name would
#   not match the broker certificate.
# @param tool
#   Path to the kafka-configurator executable, as installed by the
#   kafka-configurator package.
class profile::kafka::configurator (
    Optional[Stdlib::Fqdn]         $runner_host   = lookup('profile::kafka::configurator::runner_host', {'default_value' => undef}),
    Hash[String, Hash]             $topics        = lookup('profile::kafka::configurator::topics', {'default_value' => {}}),
    Hash[String, Hash[String, Boolean]] $features = lookup('profile::kafka::configurator::features'),
    Boolean                        $dry_run       = lookup('profile::kafka::configurator::dry_run', {'default_value' => true}),
    Systemd::Timer::Datetime       $interval      = lookup('profile::kafka::configurator::interval', {'default_value' => '*-*-* *:00/30:00'}),
    Optional[String[1]]            $bootstrap     = lookup('profile::kafka::configurator::bootstrap', {'default_value' => undef}),
    Stdlib::Absolutepath           $tool          = lookup('profile::kafka::configurator::tool', {'default_value' => '/usr/bin/kafka-configurator'}),
) {
    # We need the broker profile evaluated first because we depend on
    # its listener and cert variables below
    require profile::kafka::broker

    $config_dir  = '/etc/kafka-configurator'
    $config_file = "${config_dir}/config.yaml"
    $user        = 'kafka-configurator'

    # Installed on every broker, not just the runner, so moving
    # runner_host doesn't depend on a package install
    stdlib::ensure_packages('kafka-configurator')
    systemd::sysuser { $user: }

    if $runner_host == $facts['networking']['fqdn'] {

        # The following block requests the tool's dedicated PKI cert
        #
        # Its cert makes its Kafka principal User:CN=kafka-configurator
        #
        # That principal is not in super.users, so the tool can only do what the
        # cluster's ACLs (profile::kafka::broker::acls) grant it
        #
        # Without Describe allowed on a given topic the broker hides it,
        # thus the tool skips it as nonexistent
        #
        # broker.pp only sets up PKI when ssl_enabled,
        # so a plaintext-only broker gets a plaintext-only client
        #
        # The key is owned by the kafka-configurator system user, which
        # can't read the broker's key. The broker's certificate is a
        # superuser
        #
        # librdkafka will not present a bare leaf (it silently connects
        # with no client identity), so this is the chained file
        if $profile::kafka::broker::ssl_enabled {
            # Under $config_dir because /etc/cfssl, the default, is
            # only readable by root. That also means removing
            # $config_dir from a former runner removes the key
            $ssl_cert = profile::pki::get_cert('kafka', $user, {
                'outdir'  => "${config_dir}/ssl",
                'owner'   => $user,
                'profile' => 'kafka_11',
                'require' => Systemd::Sysuser[$user],
            })
            $cluster  = {
                'bootstrap' => pick($bootstrap, "${facts['networking']['fqdn']}:${profile::kafka::broker::ssl_port}"),
                'ssl'       => {
                    'ca'          => '/etc/ssl/certs/wmf-ca-certificates.crt',
                    'certificate' => $ssl_cert['chained'],
                    'key'         => $ssl_cert['key'],
                },
            }
            $cert_files = [File[$ssl_cert['chained']]]
        } else {
            $cluster = {
                'bootstrap' => pick($bootstrap, "${facts['networking']['fqdn']}:${profile::kafka::broker::plaintext_port}"),
            }
            $cert_files = []
        }

        $config = {
            'cluster'  => $cluster,
            'features' => $features,
            'topics'   => $topics,
        }

        file { $config_dir:
            ensure => directory,
            owner  => 'root',
            group  => 'root',
            mode   => '0555',
        }

        file { $config_file:
            ensure  => file,
            owner   => 'root',
            group   => 'root',
            mode    => '0444',
            content => stdlib::to_yaml($config),
            require => File[$config_dir],
            # If the desired state declared in hiera changed, run the
            # reconciliation as part of the puppet run
            notify  => Exec['kafka-configurator reconcile'],
        }

        $dry_run_flag = $dry_run.bool2str(' --dry-run', '')

        systemd::timer::job { 'kafka-configurator':
            ensure          => present,
            description     => 'Converge Kafka topic configuration to Puppet-declared state',
            command         => "${tool} --config ${config_file}${dry_run_flag}",
            user            => $user,
            interval        => {'start' => 'OnCalendar', 'interval' => $interval},
            logging_enabled => true,
            require         => [File[$config_file], Package['kafka-configurator'], Systemd::Sysuser[$user]],
            # dry_run and the tool path live in the unit's command line,
            # not in config.yaml, so a change to them rewrites only the
            # unit. Run the reconciliation now rather than leaving the
            # new command unused until the next tick
            notify          => Exec['kafka-configurator reconcile'],
        }

        exec { 'kafka-configurator reconcile':
            command     => '/bin/systemctl start kafka-configurator.service',
            refreshonly => true,
            # On a new runner the certificate has to exist
            # before the first run
            require     => [Systemd::Timer::Job['kafka-configurator']] + $cert_files,
        }
    } else {
        # A moved runner_host or a disabled cluster must tear down the
        # old runner: an orphaned timer would keep converging the
        # cluster with a frozen desired state
        systemd::timer::job { 'kafka-configurator':
            ensure      => absent,
            description => 'Converge Kafka topic configuration to Puppet-declared state',
            command     => "${tool} --config ${config_file}",
            user        => $user,
            interval    => {'start' => 'OnCalendar', 'interval' => $interval},
            # Even when absent, the job's log directory names $user as
            # its owner, and Puppet fails on an owner that doesn't exist
            require     => Systemd::Sysuser[$user],
        }

        file { $config_dir:
            ensure  => absent,
            recurse => true,
            force   => true,
        }
    }
}
