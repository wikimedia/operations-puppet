# == Define mariadb::config::file
# Render a mysql config file using the given $settings hash.
#
# == Usage
#   mariadb::config::file { 'myhost':
#       'settings' => {
#           'client' => {
#               'host' => 'myhost.example.org',
#               'port' => 3307,
#           },
#       },
#   }
#
# This will render /etc/mysql/conf.d/myhost.cnf with the content:
#
#   [client]
#   host = myhost.example.org
#   port = 3307
#
# You could then use this file with the mysql CLI by doing:
#   mysql --defaults-extra-file=/etc/mysql/conf.d/myhost.cnf
#
# == Parameters
#   [*settings*]    - Hash of settings.  Should be of the form: { 'section_name' => {'key1' => 'value1', ... } ... }
#   [*path*]        - Path at which to create the file.  Default: /etc/mysql/conf.d/${title}.cnf
#   [*owner*]       - Owner of the file.  Default: root
#   [*group*]       - Group owner of the file.  Default: root
#   [*mode*]        - File mode.  Default: 0440
#   [*show_diff*]   - Whether to log changes to console. Default: false.
#   [*ensure*]      - Either 'present' or 'absent'.  Default: present.
#
define mariadb::config::file(
    Hash[String[1], Hash[String[1], Any]] $settings,
    Stdlib::Unixpath                      $path      = "/etc/mysql/conf.d/${title}.cnf",
    String[1]                             $owner     = 'root',
    String[1]                             $group     = 'root',
    Stdlib::Filemode                      $mode      = '0440',
    Boolean                               $show_diff = false,
    Wmflib::Ensure                        $ensure    = 'present',
) {
    file { $path:
        ensure    => $ensure,
        owner     => $owner,
        group     => $group,
        mode      => $mode,
        content   => template('mariadb/my.conf.cnf.erb'),
        show_diff => false,
    }
}
