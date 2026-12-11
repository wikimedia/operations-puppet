# SPDX-License-Identifier: Apache-2.0
# @summary Prepares a host to send restic backups to an extbackups server. The backup
#   is started by an external orchestrator via atd.
#
# @param ensure present to install and configure, absent to remove
# @param server host running the rclone-serve-restic pod
# @param port the server's port
# @param username htpasswd user and repository name, defaults to undefined
# @param rest_password password for the htpasswd user (private hiera)
# @param instance_key restic key password for this instance (private hiera). The
#   restic master key is never deployed.
class profile::extbackups::client (
    Wmflib::Ensure       $ensure        = lookup('profile::extbackups::client::ensure'),
    Optional[String[1]]  $server        = lookup('profile::extbackups::client::server'),
    Stdlib::Port         $port          = lookup('profile::extbackups::client::port'),
    Optional[String[1]]  $username      = lookup('profile::extbackups::client::username', {default_value => undef}),
    Optional[String[1]]  $rest_password = lookup('profile::extbackups::client::rest_password', {default_value => undef}),
    Optional[String[1]]  $instance_key  = lookup('profile::extbackups::client::instance_key', {default_value => undef}),
    Optional[Boolean]    $use_tls       = lookup('profile::extbackups::client::use_tls', {default_value => true}),
) {
    if $ensure == 'present' {
        unless $server and $rest_password and $instance_key {
            fail('profile::extbackups::client: server, rest_password and instance_key are required')
        }
        class { 'extbackups::client':
            ensure        => $ensure,
            server        => $server,
            port          => $port,
            username      => $username,
            rest_password => Sensitive($rest_password),
            instance_key  => Sensitive($instance_key),
            use_tls       => $use_tls,
        }
    } else {
        class { 'extbackups::client':
            ensure        => $ensure,
            server        => pick($server, 'localhost'),
            port          => $port,
            rest_password => Sensitive('unused'),
            instance_key  => Sensitive('unused'),
        }
    }
}
