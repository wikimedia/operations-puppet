# SPDX-License-Identifier: Apache-2.0
# @summary Installs restic and the per-instance configuration needed to back up to
#   an extbackups::server. The backup itself is started by an external orchestrator
#   (an atd job that sources the generated env file).
#
# @param server the host running extbackups::server
# @param rest_password password of $username in the server's htpasswd file (must be
#   URL-safe as it is embedded in the repository URL)
# @param instance_key the restic key password specific to this instance. The restic
#   master key is deliberately never deployed to any host.
# @param ensure present to install and configure, absent to remove
# @param port the port of the server
# @param username htpasswd user, and name of the repository path (/<username>/)
# @param ca_bundle CA bundle used to validate the server's certificate
class extbackups::client (
    String[1]            $server,
    Sensitive[String[1]] $rest_password,
    Sensitive[String[1]] $instance_key,
    Wmflib::Ensure       $ensure        = 'present',
    Stdlib::Port         $port          = 8443,
    Stdlib::Unixpath     $ca_bundle     = '/etc/ssl/certs/ca-certificates.crt',
    Optional[String[1]]  $username      = undef,
    Optional[Boolean]    $use_tls       = true,
) {
    $config_dir = '/etc/extbackups'
    $file_ensure = $ensure ? {
        'present' => 'file',
        default   => 'absent',
    }

    if $ensure == 'present' {
        stdlib::ensure_packages(['at', 'restic'])

        ensure_resource('file', $config_dir, {
            ensure => 'directory',
            owner  => 'root',
            group  => 'root',
            mode   => '0750',
        })
    }

    $password_file = "${config_dir}/restic.key"

    file { $password_file:
        ensure    => $file_ensure,
        owner     => 'root',
        group     => 'root',
        mode      => '0400',
        show_diff => false,
        content   => Sensitive("${instance_key.unwrap}\n"),
    }

    $scheme = $use_tls ? {
        false   => 'http',
        default => 'https',
    }

    if $username != undef {
        $repository = "rest:${scheme}://${username}:${rest_password.unwrap}@${server}:${port}/"
    } else {
        $repository = "rest:${scheme}://${server}:${port}/"
    }

    file { "${config_dir}/restic.env":
        ensure    => $file_ensure,
        owner     => 'root',
        group     => 'root',
        mode      => '0400',
        show_diff => false,
        content   => Sensitive(epp('extbackups/restic.env.epp', {
            repository    => $repository,
            password_file => $password_file,
            ca_bundle     => $ca_bundle,
        })),
    }
}
