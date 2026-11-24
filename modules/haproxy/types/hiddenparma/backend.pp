# SPDX-License-Identifier: Apache-2.0
# @summary defines a backend server for a hiddenparma enabled haproxy install
type HAProxy::Hiddenparma::Backend = Struct[{
  address => String[1],
  acl     => Optional[String[1]],
  options => Optional[Array[String[1]]],
}]
