# == Define mariadb::config::client
# Convenience wrapper for mariadb::config::file that only set a few [client] settings.
# You must set at least one of user, pass, host or port.
#
# == Usage
#   mariadb::config::client { 'myuser':
#       user => 'myser',
#       pass => 'mypass',
#   }
#
# This will render /etc/mysql/conf.d/myuser-client.cnf with the content:
#
#   [client]
#   user = myuser
#   password = mypass
#   #host =
#   #port =
#
# You can also set host and port if you like.
#
# == Parameters
#   [*user*]        - MySQL user to use for this client connection.
#   [*pass*]        - MySQL password to use for this client connection.
#   [*host*]        - MySQL host to use to for this client connection.
#   [*port*]        - MySQL port to use for this client connection.
#   [*db*]          - MariaDB database to use by default for this connection.
#
#   [*path*]        - Path at which to create the file.  Default: /etc/mysql/conf.d/${title}-client.cnf
#   [*owner*]       - Owner of the file.  Default: root
#   [*group*]       - Group owner of the file.  Default: root
#   [*mode*]        - File mode.  Default: 0440
#   [*show_diff*]   - Whether to log changes to console. Default: false when password is set.
#   [*ensure*]      - Either 'present' or 'absent'.  Default: present.
#
define mariadb::config::client(
    Optional[String[1]]    $user      = undef,
    Optional[String[1]]    $pass      = undef,
    Optional[Stdlib::Host] $host      = undef,
    Optional[Stdlib::Port] $port      = undef,
    Optional[String[1]]    $db        = undef,
    Stdlib::Unixpath       $path      = "/etc/mysql/conf.d/${title}-client.cnf",
    String[1]              $owner     = 'root',
    String[1]              $group     = 'root',
    Stdlib::Filemode       $mode      = '0440',
    Optional[Boolean]      $show_diff = undef,
    Wmflib::Ensure         $ensure    = 'present',
)
{
    if !($user or $pass or $host or $port) {
        fail('mariadb::config::client needs at least one of user, pass, host, or port to be set.')
    }

    $_show_diff = $show_diff.lest || { $pass == undef }

    mariadb::config::file { "${title}-client":
        ensure    => $ensure,
        settings  => {
            'client' => {
                'user'     => $user,
                'password' => $pass,
                'host'     => $host,
                'port'     => $port,
                'database' => $db,
            },
        },
        path      => $path,
        owner     => $owner,
        group     => $group,
        mode      => $mode,
        show_diff => $_show_diff,
    }
}
