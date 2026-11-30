#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# NOTE: This file is managed by Puppet.
#
# Settings for the single-user servers of the jupyter-analytics JupyterHub.
# jupyterhub-singleuser.sh puts the directory of this file in JUPYTER_CONFIG_PATH,
# so other Jupyter servers on the host do not read it.

import os
import pwd

from nb_conda_kernels import CondaKernelSpecManager
from nb_conda_kernels.manager import RUNNER_COMMAND

c = get_config()  # noqa: F821

CONDA_KERNEL_LAUNCHER = os.environ.get(
    'JUPYTER_CONDA_KERNEL_LAUNCHER', '/etc/jupyterhub/conda_kernel_launcher.sh'
)


class WMFCondaKernelSpecManager(CondaKernelSpecManager):
    """Start the conda kernels with conda_kernel_launcher.sh, and give them short names.

    The runner of nb_conda_kernels sources <conda root>/bin/activate with the
    environment as an argument. In conda-analytics, conda-pack supplies that script.
    It ignores the argument and activates the base environment.

    nb_conda_kernels shows the python kernel of ~/.conda/envs/<name> as
    "Python [conda env:.conda-<name>]". Show "Python (<name>)" instead. The kernel
    names do not change, so notebooks keep their kernels.
    """

    def _all_specs(self):
        specs = super()._all_specs()
        n = len(RUNNER_COMMAND)
        for spec in specs.values():
            argv = spec['argv']
            # argv is RUNNER_COMMAND + [conda root, environment] + kernel command.
            if argv[:n] == RUNNER_COMMAND:
                spec['argv'] = [CONDA_KERNEL_LAUNCHER] + argv[n + 1:]
            metadata = spec.get('metadata', {})
            if 'conda_env_path' in metadata:
                env_name = os.path.basename(metadata['conda_env_path'])
                spec['display_name'] = f"{metadata['conda_language']} ({env_name})"
        return specs


# Offer the conda environments of the user as kernels.
c.ServerApp.kernel_spec_manager_class = WMFCondaKernelSpecManager

# Do not offer the base environments. Users cannot install packages into them.
c.CondaKernelSpecManager.env_filter = (
    r'^/opt/(conda-analytics|conda-analytics-next|jupyter-analytics)$'
)

# Do not offer the python of the server environment as a kernel.
c.CondaKernelSpecManager.ensure_native_kernel = False

# Start terminals as login shells with the shell of the user, as SSH does.
# SystemdSpawner gives all users the same SHELL, so set SHELL again.
# Only the single-user server must read the settings in JUPYTER_CONFIG_PATH.
login_shell = pwd.getpwuid(os.getuid()).pw_shell or '/bin/bash'
c.ServerApp.terminado_settings = {
    'shell_command': [
        '/usr/bin/env', '-u', 'JUPYTER_CONFIG_PATH', f'SHELL={login_shell}',
        login_shell, '-l',
    ],
}

# jupyter_app_launcher needs jupyter-server-proxy only for tiles of the local-server type.
# Our tiles do not use it, so do not let the servers forward requests to local ports.
c.ServerApp.jpserver_extensions = {'jupyter_server_proxy': False}
