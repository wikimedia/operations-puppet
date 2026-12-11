# SPDX-License-Identifier: Apache-2.0
# @summary Runs the rclone-serve-restic pod that receives backups and stores them
#   on cloud storage. Secrets come from private hiera (see extbackups README).
#
# @param ensure present to install and run, absent to remove
# @param image container image providing rclone
# @param port TLS port rclone listens on
# @param remote name of the rclone remote to store backups on (key of the remotes)
# @param remote_path path (bucket/prefix) within the remote
# @param remotes non-secret rclone remote options: name => options
# @param remote_secrets secret rclone remote options (private hiera): name => options
# @param users htpasswd users (private hiera): name => password
# @param htpasswd_salt 8 character htpasswd salt (private hiera)
# @param pki_label the cfssl CA label used to issue the TLS certificate
# @param append_only if true clients can't delete or overwrite existing data
# @param allowed_clients hosts allowed to connect to the port
# @param http_proxy proxy used to reach the cloud provider
# @param team the team owning the service
class profile::extbackups::server (
    Wmflib::Ensure                 $ensure          = lookup('profile::extbackups::server::ensure'),
    Optional[String[1]]            $image           = lookup('profile::extbackups::server::image'),
    Stdlib::Port                   $port            = lookup('profile::extbackups::server::port'),
    Optional[String[1]]            $remote          = lookup('profile::extbackups::server::remote'),
    String                         $remote_path     = lookup('profile::extbackups::server::remote_path'),
    Hash[String[1], Hash]          $remotes         = lookup('profile::extbackups::server::remotes'),
    Hash[String[1], Hash]          $remote_secrets  = lookup('profile::extbackups::server::remote_secrets', {default_value => {}}),
    Hash[String[1], String[1]]     $users           = lookup('profile::extbackups::server::users', {default_value => {}}),
    Optional[String[8,8]]          $htpasswd_salt   = lookup('profile::extbackups::server::htpasswd_salt', {default_value => undef}),
    String[1]                      $pki_label       = lookup('profile::extbackups::server::pki_label'),
    Boolean                        $append_only     = lookup('profile::extbackups::server::append_only'),
    Array[Stdlib::Host]            $allowed_clients = lookup('profile::extbackups::server::allowed_clients'),
    Optional[Stdlib::HTTPUrl]      $http_proxy      = lookup('http_proxy'),
    Optional[Boolean]              $use_tls         = lookup('profile::extbackups::server::use_tls', {default_value => true}),
    Optional[Wmflib::Team]         $team            = lookup('profile::extbackups::server::team', {default_value => undef}),
) {
    # TODO: later we will probably want to force TLS, until then $pki_label != 'disabled' is a workaround
    if $ensure == 'present' and $use_tls {
        $ssl_paths = profile::pki::get_cert($pki_label, $facts['networking']['fqdn'], {
            'outdir'          => '/etc/extbackups/tls',
            'owner'           => 'root',
            'group'           => 'root',
            'hosts'           => [$facts['networking']['fqdn']],
        })
        $tls_cert = $ssl_paths['chained']
        $tls_key  = $ssl_paths['key']
    } else {
        $tls_cert = undef
        $tls_key  = undef
    }

    # Merge the secret options into the public ones, wrapping them in Sensitive.
    $all_remotes = $remotes.reduce({}) |$memo, $entry| {
        $name = $entry[0]
        $secret_options = ($remote_secrets[$name] =~ Hash) ? {
            true    => $remote_secrets[$name].map |$k, $v| { [$k, Sensitive($v)] }.convert_to(Hash),
            default => {},
        }
        $memo + { $name => $entry[1] + $secret_options }
    }

    $server_htpasswd_salt = $htpasswd_salt ? {
            undef   => undef,
            default => Sensitive($htpasswd_salt),
    }

    class { 'extbackups::server':
        ensure        => $ensure,
        image         => $image,
        port          => $port,
        remote        => $remote,
        remote_path   => $remote_path,
        remotes       => $all_remotes,
        users         => $users.map |$user, $password| { [$user, Sensitive($password)] }.convert_to(Hash),
        htpasswd_salt => $server_htpasswd_salt,
        tls_cert      => $tls_cert,
        tls_key       => $tls_key,
        append_only   => $append_only,
        http_proxy    => $http_proxy,
        team          => $team,
    }

    # TODO: initial work will run on a single instance, enable when required
    #unless $allowed_clients.empty {
    #    firewall::service { 'extbackups-rclone':
    #        ensure => $ensure,
    #        proto  => 'tcp',
    #        port   => $port,
    #        srange => $allowed_clients,
    #    }
    #}
}
