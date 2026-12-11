# SPDX-License-Identifier: Apache-2.0
# @summary Runs `rclone serve restic` in a podman pod (via podman-compose) that
#   receives restic backups from clients and stores them on a cloud remote.
#
# @param ensure present to install and run the pod, absent to remove it
# @param image the container image providing rclone (no default registry is assumed).
#   Required when ensure is present.
# @param port the TCP port rclone listens on (TLS)
# @param remote name of the rclone remote (a key of $remotes) to store backups on.
#   Required when ensure is present.
# @param remote_path path (bucket/prefix) within the remote
# @param remotes rclone remotes: name => options. Values may be Sensitive.
# @param users htpasswd users: name => password. With --private-repos each user can
#   only reach the repository under /<name>/.
# @param htpasswd_salt 8 character salt for the apr1 password hashes
# @param tls_cert path to the TLS certificate (chain) for rclone. Required when present.
# @param tls_key path to the TLS private key. Required when present.
# @param append_only if true clients can't delete or overwrite existing data
# @param http_proxy proxy used by the container to reach the cloud provider
# @param team the team owning the service
class extbackups::server (
    Wmflib::Ensure                                      $ensure        = 'present',
    Optional[String[1]]                                 $image         = undef,
    Optional[Stdlib::Unixpath]                          $tls_cert      = undef,
    Optional[Stdlib::Unixpath]                          $tls_key       = undef,
    Optional[String[1]]                                 $remote        = undef,
    Stdlib::Port                                        $port          = 8443,
    String                                              $remote_path   = '',
    Hash[String[1], Hash[String[1], Variant[String, Integer, Boolean, Sensitive[String]]]] $remotes = {},
    Hash[String[1], Sensitive[String[1]]]               $users         = {},
    Optional[Sensitive[String[8,8]]]                    $htpasswd_salt = undef,
    Boolean                                             $append_only   = true,
    Optional[Stdlib::HTTPUrl]                           $http_proxy    = undef,
    Optional[Boolean]                                   $use_tls       = true,
    Optional[Wmflib::Team]                              $team          = undef,
) {
    $config_dir = '/etc/extbackups'
    $file_ensure = $ensure ? {
        'present' => 'file',
        default   => 'absent',
    }

    if $ensure == 'present' {
        #unless $image and $tls_cert and $tls_key and $remote {
        #    fail('extbackups::server: image, tls_cert, tls_key and remote are required')
        #}
        unless $image and $remote {
            fail('extbackups::server: image and remote are required')
        }
        unless $remote in $remotes {
            fail("extbackups::server: remote '${remote}' is not defined in \$remotes")
        }
        unless $users.empty or $htpasswd_salt {
            fail('extbackups::server: htpasswd_salt is required when users are defined')
        }
        stdlib::ensure_packages(['crun', 'podman', 'podman-compose', 'uidmap'])
        # Buggy and unnecessary T370255
        systemd::mask { 'podman-auto-update.service': }

        # The directory is shared with extbackups::client. When removing, only the
        # managed files are removed so that the other class isn't affected.
        ensure_resource('file', $config_dir, {
            ensure => 'directory',
            owner  => 'root',
            group  => 'root',
            mode   => '0750',
        })
    }

    $serve_target = $remote_path ? {
        ''      => "${remote}:",
        default => "${remote}:${remote_path}",
    }

    $compose_content = $ensure ? {
        'present' => epp('extbackups/compose.yaml.epp', {
            image        => $image,
            port         => $port,
            serve_target => $serve_target,
            append_only  => $append_only,
            config_dir   => $config_dir,
            tls_cert     => $tls_cert,
            tls_key      => $tls_key,
            bind_address => '127.0.0.1',
            http_proxy   => $http_proxy,
            use_htpasswd => !$users.empty,
        }),
        default   => '',
    }
    $haproxy_content = $ensure ? {
        'present' => epp('extbackups/haproxy.cfg.epp', {
            port     => $port,
            tls_cert => $use_tls ? {
                false   => undef,
                default => $tls_cert,
            },
            tls_key  => $tls_key,
        }),
        default   => '',
    }
    $rclone_content = $ensure ? {
        'present' => epp('extbackups/rclone.conf.epp', { remotes => $remotes }),
        default   => '',
    }

    $htpasswd_content = $htpasswd_salt ? {
        undef   => '',
        default => $users.map |$user, $password| {
            "${user}:${htpasswd($password.unwrap, $htpasswd_salt.unwrap)}\n"
        }.join(''),
    }

    file { "${config_dir}/compose.yaml":
        ensure  => $file_ensure,
        owner   => 'root',
        group   => 'root',
        mode    => '0640',
        content => $compose_content,
    }

    file { "${config_dir}/rclone.conf":
        ensure    => $file_ensure,
        owner     => 'root',
        group     => 'root',
        mode      => '0400',
        show_diff => false,
        content   => Sensitive($rclone_content),
    }

    file { "${config_dir}/haproxy.cfg":
        ensure    => $file_ensure,
        owner     => 'root',
        group     => 'root',
        mode      => '0400',
        show_diff => false,
        content   => $haproxy_content,
    }

    file { "${config_dir}/htpasswd":
        ensure    => $file_ensure,
        owner     => 'root',
        group     => 'root',
        mode      => '0400',
        show_diff => false,
        content   => Sensitive($htpasswd_content),
    }
}
