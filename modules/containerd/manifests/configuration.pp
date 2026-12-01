# SPDX-License-Identifier: Apache-2.0
# @summary
#   Configure containerd
#
# @param ensure
#   Ensure containerd configuration is present
#
# @param sandbox_image
#   The sandbox (Kubernetes pause) image to use
#
# @param dragonfly_enabled
#   Whether to configure containerd to use dragonfly dfdaemon as a registry mirror
#
# @param registry_username
#  The username to use when accessing the container registry
#
# @param registry_password
#  The password to use when accessing the container registry
#
#  @param runsc_config
#   A hash of runsc configuration options to configure gVisor as a container runtime
#   for  containerd. If empty, gVisor will not be configured.
#
# @param image_pull_progress_timeout
#   Maximum duration the CRI plugin will wait without seeing image pull progress
#   (including the unpack/apply step) before cancelling the pull. Go duration
#   string, e.g. "5m0s". Leave unset to use containerd's built-in default.
#
class containerd::configuration (
    Wmflib::Ensure $ensure = present,
    String $sandbox_image = 'docker-registry.discovery.wmnet/pause:3.6-1',
    Boolean $dragonfly_enabled = false,
    Optional[String] $registry_username = undef,
    Optional[String] $registry_password = undef,
    Hash[String, Hash[String, String]] $runsc_config = {},
    Optional[String] $image_pull_progress_timeout = undef,
) {
    file { '/etc/containerd':
        ensure => stdlib::ensure($ensure, 'directory'),
        owner  => 'root',
        group  => 'root',
        mode   => '0755',
    }

    if $registry_username and $registry_password {
        # uses strict encoding since the default adds newlines
        $registry_auth = base64('encode', "${registry_username}:${registry_password}", 'strict')
    } else {
        $registry_auth = undef
    }

    # On Trixie containerd runs with a different cni bin dir default: /usr/lib/cni
    # Our calico debian packages deploy the calico binaries to /opt/cni/bin.
    if debian::codename::ge('trixie') {
        $cni_bin_dir = '/opt/cni/bin'
    } else {
        $cni_bin_dir = undef
    }

    file { '/etc/containerd/config.toml':
        ensure  => stdlib::ensure($ensure, 'file'),
        owner   => 'root',
        group   => 'root',
        mode    => '0440',
        content => template('containerd/containerd-config.toml.erb'),
        notify  => Service['containerd'],
    }

    $runsc_config.each |$label, $config| {
        file { "/etc/containerd/runsc-${label}.toml":
            ensure  => stdlib::ensure($ensure, 'file'),
            owner   => 'root',
            group   => 'root',
            mode    => '0440',
            content => template('containerd/runsc-config.toml.erb'),
            notify  => Service['containerd'],
        }
    }
}
