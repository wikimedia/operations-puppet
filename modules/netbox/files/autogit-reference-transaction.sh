#!/bin/sh
# SPDX-License-Identifier: Apache-2.0

# MANAGED BY PUPPET DO NOT EDIT

# See https://git-scm.com/docs/githooks#_reference_transaction or man githooks
[ "$1" = committed ] || exit 0
exec git update-server-info
