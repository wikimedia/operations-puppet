#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# NOTE: This file is managed by Puppet.
#
# Starts jupyterhub-singleuser from the jupyter-analytics environment.
# All arguments go to jupyterhub-singleuser.

set -e

: "${JUPYTER_ENV_PREFIX:=/opt/jupyter-analytics}"
: "${JUPYTER_SERVER_CONFIG_DIR:=/etc/jupyterhub/server_config}"

# Add our settings to the search path for Jupyter configuration files. The settings
# of the user in ~/.jupyter have a higher priority. Kernels and terminals remove this variable.
export JUPYTER_CONFIG_PATH="${JUPYTER_SERVER_CONFIG_DIR}"

# jupyter_app_launcher reads the launcher tiles from this directory.
export JUPYTER_APP_LAUNCHER_PATH="${JUPYTER_SERVER_CONFIG_DIR}"

# Kaleido (Plotly image export) does not find chromium-headless-shell by name.
# Give it the path on hosts that have the package. See T435660.
if [[ -x /usr/bin/chromium-headless-shell ]]; then
    export BROWSER_PATH=/usr/bin/chromium-headless-shell
fi

exec "${JUPYTER_ENV_PREFIX}/bin/jupyterhub-singleuser" "$@"
