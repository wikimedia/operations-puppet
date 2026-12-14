# SPDX-License-Identifier: Apache-2.0
# @summary Trusted GitLab runner for Machine Learning image builds
class role::ml_gitlab_runner {
    include profile::base::production
    include profile::firewall
    include profile::amd_gpu
    include profile::gitlab::runner
}
