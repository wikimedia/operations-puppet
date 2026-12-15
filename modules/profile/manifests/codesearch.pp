# SPDX-License-Identifier: Apache-2.0
class profile::codesearch (
    Hash[String, Integer] $ports = lookup('profile::codesearch::ports'),
    Integer $lock_file_min_age = lookup('profile::codesearch::lock_file_min_age'),
    Boolean $tls_proxy = lookup('profile::codesearch::tls_proxy', {'default_value' => false}),
    String[1] $frontend_image = lookup('profile::codesearch::frontend_image', {'default_value' => 'codesearch-frontend'}),
    String[1] $hound_image = lookup('profile::codesearch::hound_image', {'default_value' => 'docker-registry.wikimedia.org/wikimedia/labs-codesearch:hound'}),
    Enum['latest', 'present'] $clone_ensure = lookup('profile::codesearch::clone_ensure', {'default_value' => 'latest'}),
    Boolean $scripts_from_puppet = lookup('profile::codesearch::scripts_from_puppet', {'default_value' => false}),
    Stdlib::Port $frontend_port = lookup('profile::codesearch::frontend_port', {'default_value' => 80}),
    Optional[Stdlib::HTTPSUrl] $hound_base_public = lookup('profile::codesearch::hound_base_public', {'default_value' => undef}),
    Boolean $wmf_only = lookup('profile::codesearch::wmf_only', {'default_value' => false}),
    Array[Stdlib::Fqdn] $external_git_hosts = lookup('profile::codesearch::external_git_hosts', {'default_value' => []}),
    Optional[Stdlib::HTTPUrl] $http_proxy = lookup('http_proxy', {'default_value' => undef}),
    Optional[String[1]] $banner = lookup('profile::codesearch::banner', {'default_value' => undef}),
    Stdlib::Unixpath $hound_gitconfig_path = lookup('profile::codesearch::hound_gitconfig_path', {'default_value' => '/root/.gitconfig'}),
    Boolean $repos_from_config = lookup('profile::codesearch::repos_from_config', {'default_value' => false}),
) {

    # envoy terminates TLS for the CDN in production
    if $tls_proxy {
        include profile::tlsproxy::envoy
    }

    ferm::conf { 'docker-preserve':
        ensure => present,
        prio   => 20,
        source => 'puppet:///modules/codesearch/ferm/docker-preserve.conf',
    }

    ferm::service { 'codesearch':
        proto  => 'tcp',
        port   => '3002',
        # Disallow direct access from other WMCS projects. They must use the
        # stable (and rate-limited) codesearch-backend.wmcloud.org URL instead.
        #
        # Allow access from local Docker containers (e.g. codesearch-frontend)
        # https://phabricator.wikimedia.org/T361899
        srange => '($CACHES 172.17.0.0/16)',
    }

    class { '::codesearch':
        ports                => $ports,
        lock_file_min_age    => $lock_file_min_age,
        frontend_image       => $frontend_image,
        hound_image          => $hound_image,
        clone_ensure         => $clone_ensure,
        scripts_from_puppet  => $scripts_from_puppet,
        frontend_port        => $frontend_port,
        hound_base_public    => $hound_base_public,
        wmf_only             => $wmf_only,
        external_git_hosts   => $external_git_hosts,
        http_proxy           => $http_proxy,
        banner               => $banner,
        hound_gitconfig_path => $hound_gitconfig_path,
        repos_from_config    => $repos_from_config,
    }
}
