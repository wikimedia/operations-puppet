# SPDX-License-Identifier: Apache-2.0
# https://community-crm.wikimedia.org
#
# Community civicrm instance
#
# maintainer: fr-tech
# phabricator-tag: Fundraising-Backlog
#
# @param civi_mail_user local user account for civicrm mail default mailbox
# @param civicrm_site_key civicrm instance specific site key
# @param civicrm_cred_keys civicrm instance specific credentials keys list
# @param civicrm_sign_keys civicrm instance specific signing keys list
# @param config_nonce a unique value to use in the site configuration dir
# @param db_pass password for civicrm admin db user
# @param git_branch branch to check out of git for civicrm code
# @param hash_salt salt for one-time login links, cancel links, form tokens, etc.

class profile::community_civicrm (
    String $civi_mail_user = lookup('profile::community_civicrm::civi_mail_user', {'default_value' => 'interests'}),
    String $civicrm_site_key = lookup('profile::community_civicrm::civicrm_site_key'),
    String $civicrm_cred_keys = lookup('profile::community_civicrm::civicrm_cred_keys'),
    String $civicrm_sign_keys = lookup('profile::community_civicrm::civicrm_sign_keys'),
    String $config_nonce = lookup('profile::community_civicrm::config_nonce'),
    String $db_pass = lookup('profile::community_civicrm::dbpassword'),
    String $git_branch = lookup('profile::community_civicrm::git_branch', {'default_value' => 'main'}),
    String $hash_salt = lookup('profile::community_civicrm::hash_salt'),
){

    motd::script { 'deployment_info':
        ensure   => present,
        priority => 99,
        content  => template('community_civicrm/deployment_info.motd.erb'),
    }

    include profile::community_civicrm::db
    include profile::community_civicrm::httpd
    include profile::community_civicrm::mail

    class { 'community_civicrm':
        civi_mail_user    => $civi_mail_user,
        civicrm_site_key  => $civicrm_site_key,
        civicrm_cred_keys => $civicrm_cred_keys,
        civicrm_sign_keys => $civicrm_sign_keys,
        config_nonce      => $config_nonce,
        db_pass           => $db_pass,
        hash_salt         => $hash_salt,
        git_branch        => $git_branch,
        site_name         => $profile::community_civicrm::httpd::site_name,
    }

}
