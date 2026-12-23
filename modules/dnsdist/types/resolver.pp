# SPDX-License-Identifier: Apache-2.0
# @summary dnsdist's recursive resolver and its configuration
#
# @param name
#   name of the backend recursor
#
# @param ip
#   IP address the recursor listens on
#
# @param port
#   port the recursor listens on
#
# @param sockets
#   number of sockets to use for the backend resolver

type Dnsdist::Resolver = Struct[{
    name    => String,
    ip      => Stdlib::IP::Address::Nosubnet,
    port    => Stdlib::Port,
    sockets => Integer[1],
}]
