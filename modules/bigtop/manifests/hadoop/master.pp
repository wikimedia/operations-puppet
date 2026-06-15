# SPDX-License-Identifier: Apache-2.0
# == Class bigtop::hadoop::master
# Wrapper class for Hadoop master node services:
# - NameNode
# - ResourceManager and HistoryServer (YARN)
#
# This requires that you run your primary NameNode and
# primary ResourceManager on the same host.  Standby services
# can be spread on any nodes.
#
class bigtop::hadoop::master (
    Array[String] $excluded_hosts = [],
) {
    Class['bigtop::hadoop'] -> Class['bigtop::hadoop::master']

    class { 'bigtop::hadoop::namenode::primary':
        excluded_hosts => $excluded_hosts,
    }

    class { 'bigtop::hadoop::resourcemanager':
        excluded_hosts => $excluded_hosts,
    }

    class { 'bigtop::hadoop::historyserver': }
}
