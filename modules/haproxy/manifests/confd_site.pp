# SPDX-License-Identifier: Apache-2.0
# @summary Defines a haproxy site configuration file managed by confd
# @param ensure Whether the file should exist or not
# @param content The content of the confd go template, as a string
# @param watch_keys List of keys to watch relative to the value assigned in $prefix
# @param prefix Prefix to use for all keys; it will actually be joined with the global confd prefix
# @param extra_site_files List of haproxy::site resource titles for configuration files to include in confd's configuration validation command
define haproxy::confd_site (
    Wmflib::Ensure $ensure,
    String $content,
    Array[String[1]] $watch_keys,
    String $prefix = '',
    Array[String[1]] $extra_site_files = [],
) {
    $safe_title = regsubst($title, '[^a-zA-Z0-9]', '_', 'G')

    $extra_site_file_names = $extra_site_files.map |String[1] $file| { "/etc/haproxy/conf.d/${file.regsubst('[\W_]', '-', 'G')}.cfg" }
    $files = (['/etc/haproxy/haproxy.cfg'] + $extra_site_file_names)
        .map |Stdlib::Unixpath $path| { "-f ${path}" }
        .join(' ')

    confd::file { "/etc/haproxy/conf.d/${safe_title}.cfg":
        ensure     => $ensure,
        content    => $content,
        watch_keys => $watch_keys,
        prefix     => $prefix,
        check      => "/usr/sbin/haproxy -c -V ${files} -f",
        reload     => '/usr/bin/systemctl reload haproxy.service',
        require    => HAProxy::Site[$extra_site_files],
        before     => Service['haproxy'],
    }
}
