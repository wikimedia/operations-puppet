# SPDX-License-Identifier: Apache-2.0
# == Class amd_rocm
#
# Deploy AMD's ROCm suite and GPU drivers.
# https://rocm.github.io/ROCmInstall.html
#
# == Parameters
#
# [*version*]
#  The ROCm version to deploy in digits without dots.
#  The version corresponds to a component in reprepro,
#  so please check the supported versions before setting it.
#  Default: "61"
#
class amd_rocm (
    String $version = '61',
) {

    $supported_versions = ['61', '724-jammy']

    if ! ($version in $supported_versions) {
        fail('The version of ROCm requested is not supported or misspelled.')
    }

    # All supported versions are only in bookworm-wikimedia.
    if debian::codename::ge('trixie') {
        fail('The amd_rocm class does not support Trixie or later, only Bookworm.')
    }

    # Note: the miopen-opencl package is imported
    # in the amd-rocm component, but not listed
    # in the packages below for the following reason:
    # Unpacking miopen-opencl (2.0.0-7a8f787) ...
    # [..]
    # trying to overwrite '/opt/rocm/miopen/bin/MIOpenDriver',
    # which is also in package miopen-hip 2.0.0-7a8f787
    $_basepkgs = [
        'fake-mesa-amdgpu-va-drivers',
        'hsa-rocr-dev',
        'miopen-hip',
        'radeontop',
        'rccl',
        'rocblas',
        'rocfft',
        'rocm-cmake',
        'rocm-dev',
        'rocm-device-libs',
        'rocm-libs',
        'rocm-opencl',
        'rocm-opencl-dev',
        'rocm-utils',
        'rocrand',
        'rocm-smi-lib',
    ]

    # The amd-rocm724-jammy component does not mirror mivisionx and
    # migraphx, so only install them for versions that have them.
    if $version == '61' {
        $basepkgs = $_basepkgs + ['mivisionx', 'migraphx']
    } else {
        $basepkgs = $_basepkgs
    }

    apt::package_from_component { "amd-rocm${version}":
        component => "thirdparty/amd-rocm${version}",
        packages  => $basepkgs,
    }
}
