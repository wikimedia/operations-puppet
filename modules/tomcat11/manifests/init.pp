# SPDX-License-Identifier: Apache-2.0
# @summary module to install and configure tomcat
class tomcat11 (
    Stdlib::Host           $hostname                 = 'localhost',
    String[1]              $user                     = 'tomcat',
    String[1]              $group                    = 'tomcat',
    String                 $app_base                 = 'webapps',
    Boolean                $unpack_wars              = true,
    Boolean                $auto_deploy              = true,
    Stdlib::Port           $connector_port           = 8080,
    Integer                $connector_timeout        = 20000,
    Stdlib::Unixpath       $config_basedir           = '/etc/tomcat11',
    String[1]              $logs_dir                 = 'logs',
    String[1]              $log_pattern              = 'combined',
    Boolean                $default_servlet_debug    = false,
    Boolean                $default_servlet_listings = false,
    Boolean                $remote_ip_logging        = true,
    Optional[String[1]]    $remote_ip_internal_proxies = undef,
    Array[String[1]]       $rewrite_rules            = [],
    String[1]              $java_agent               = '',
    Hash[String[1], String[1]] $java_opts            = {'java.awt.headless'         => 'true',
                                                        'log4j2.formatMsgNoLookups' => 'true'},
){
    ensure_packages(['tomcat11'])
    $_java_opts  = $java_opts.reduce('') |$memo, $value| { "-D${value[0]}=${value[1]} ${memo}" }.strip

    file{
        default:
            ensure => file,
            owner  => 'root',
            mode   => '0640',
            group  => $group,
            notify => Service['tomcat11'];
        $config_basedir:
            ensure => directory;
        "${config_basedir}/server.xml":
            content => template('tomcat11/server.xml.erb');
        "${config_basedir}/context.xml":
            content => template('tomcat11/context.xml.erb');
        "${config_basedir}/web.xml":
            content => template('tomcat11/web.xml.erb');
        '/etc/default/tomcat11':
            mode    => '0644',
            group   => 'root',
            content => "JAVA_OPTS=\"${_java_opts} ${java_agent}\"\n";
    }

    # Rules for the RewriteValve of the host (see server.xml)
    unless $rewrite_rules.empty {
        file { "${config_basedir}/Catalina/${hostname}/rewrite.config":
        ensure  => file,
        group   => $group,
        mode    => '0640',
        content => "${rewrite_rules.join("\n")}\n",
        notify  => Service['tomcat11'],
        }
    }


    service{'tomcat11':
        ensure => 'running',
        enable => true,
    }

    # In case of in-place upgrades, ensure that the previous
    # Tomcat version is no longer present.
    service{'tomcat10':
        ensure => stopped,
    }

}
