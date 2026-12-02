# SPDX-License-Identifier: Apache-2.0
# @summary Manages timers to update ipblocks data
# @param active_server Server to run the timer on
# @param http_proxy the HTTP proxy to use
class profile::conftool::requestctl_client::fetch_ipblocks (
    String                     $root_token    = lookup('profile::conftool::hiddenparma::root_token'),
    Stdlib::Fqdn               $active_server = lookup('profile::conftool::requestctl_client::fetch_ipblocks::active_server'),
    Optional[Stdlib::HTTPSUrl] $base_url      = lookup('profile::conftool::requestctl_client::base_url', { 'default_value' => undef }),
    Optional[Stdlib::HTTPUrl]  $http_proxy    = lookup('http_proxy'),
) {
    # TODO: should this clean up the timer from the non-active hosts?
    if $active_server == $facts['networking']['fqdn'] {
        class { 'external_clouds_vendors':
            user        => 'root',
            manage_user => false,
            http_proxy  => $http_proxy,
            api_token   => $root_token,
            base_url    => $base_url,
        }
    }
}
