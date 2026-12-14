#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# The command only runs on the actuve deployment server. It's a simple and crude way to avoid running
# 2 autoremove commands at the same time, which would probably create some conflicts.
if [ ! -f /etc/update-motd.d/01-inactive-warning ]; then
    airflow-devenv autoremove;
fi