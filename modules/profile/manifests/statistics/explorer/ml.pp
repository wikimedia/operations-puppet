# SPDX-License-Identifier: Apache-2.0
# == Class profile::statistics::explorer::ml
#
# This class is meant to collect scripts and configs related
# to the Machine Learning team.
#
class profile::statistics::explorer::ml(
    $swift_s3_access_key   = lookup('profile::statistics::explorer::ml::swift_s3_access_key'),
    $swift_s3_secret_key   = lookup('profile::statistics::explorer::ml::swift_s3_password'),
    $swift_endpoint        = lookup('profile::statistics::explorer::ml::swift_endpoint', {'default_value' => 'https://thanos-swift.discovery.wmnet'}),
    $ceph_eqiad_access_key = lookup('profile::statistics::explorer::ml::ceph_eqiad_access_key'),
    $ceph_eqiad_secret_key = lookup('profile::statistics::explorer::ml::ceph_eqiad_secret_key'),
    $ceph_eqiad_endpoint   = lookup('profile::statistics::explorer::ml::ceph_eqiad_endpoint', {'default_value' => 'https://rgw.eqiad.dpe.anycast.wmnet'}),
    $ceph_codfw_access_key = lookup('profile::statistics::explorer::ml::ceph_codfw_access_key'),
    $ceph_codfw_secret_key = lookup('profile::statistics::explorer::ml::ceph_codfw_secret_key'),
    $ceph_codfw_endpoint   = lookup('profile::statistics::explorer::ml::ceph_codfw_endpoint', {'default_value' => 'https://rgw.codfw.dpe.anycast.wmnet'}),
) {
    require profile::statistics::explorer::s3cfg

    stdlib::ensure_packages([
      # Packages used by the Content Translation team
      # to test a replacement of NLLB on AMD GPUs.
      'ocl-icd-libopencl1',
      'ocl-icd-opencl-dev',
      # Packages required for model_upload Python script
      'python3-boto3',
      'python3-urllib3'
      ])

    $swift_cfg_file = '/etc/s3cmd/cfg.d/ml-team.cfg'
    file { $swift_cfg_file:
        ensure    => file,
        owner     => 'root',
        group     => 'deploy-ml-service',
        mode      => '0440',
        show_diff => false,
        content   => template('profile/statistics/explorer/s3cfg/s3cfg.erb'),
    }

    # Ceph-backed S3 config files, one per DPE Ceph cluster. Unlike
    # Thanos-Swift above (one multi-DC store behind a single discovery
    # name), these are two independently-credentialed clusters, one per
    # site (T445528).
    $ceph_s3_clusters = {
        'dpe-ceph-eqiad' => {
            'access_key' => $ceph_eqiad_access_key,
            'secret_key' => $ceph_eqiad_secret_key,
            'endpoint'   => $ceph_eqiad_endpoint,
        },
        'dpe-ceph-codfw' => {
            'access_key' => $ceph_codfw_access_key,
            'secret_key' => $ceph_codfw_secret_key,
            'endpoint'   => $ceph_codfw_endpoint,
        },
    }

    $ceph_s3_clusters.each |$cluster_name, $cluster_data| {
        file { "/etc/s3cmd/cfg.d/${cluster_name}.cfg":
            ensure    => file,
            owner     => 'root',
            group     => 'deploy-ml-service',
            mode      => '0440',
            show_diff => false,
            content   => epp('profile/statistics/explorer/ml/s3cfg.epp', $cluster_data),
        }
    }

    file {'/usr/local/bin/model-upload':
        ensure  => file,
        owner   => 'root',
        group   => 'deploy-ml-service',
        mode    => '0550',
        content => template('profile/statistics/explorer/ml/model-upload.py'),
    }

    # Allow the ML team admins only to work on the wmf-ml-models
    # directory on each statistics explorer node. This will add extra safety
    # fences to avoid malicious/accidental tampering of model objects
    # published for the outside community.
    file { '/srv/published/wmf-ml-models':
        ensure  => directory,
        mode    => '0775',
        owner   => 'root',
        group   => 'deploy-ml-service',
        require => File['/srv/published'],
    }
}
