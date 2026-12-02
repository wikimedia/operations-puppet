# SPDX-License-Identifier: Apache-2.0
require_relative '../../../../rake_modules/spec_helper'

describe 'profile::extbackups::server' do
  on_supported_os(WMFConfig.test_on(13, 13)).each do |os, os_facts|
    context "on #{os}" do
      let(:facts) { os_facts }
      let(:pre_condition) { 'class { "profile::pki::client": ensure => "present" }' }

      context 'with default (absent) hiera' do
        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_class('extbackups::server').with_ensure('absent') }
      end

      context 'present' do
        let(:params) do
          {
            ensure: 'present',
            port: 8443,
            image: 'docker-registry.example.org/rclone:1',
            remote: 'cloud',
            remotes: { 'cloud' => { 'type' => 's3' } },
            remote_secrets: { 'cloud' => { 'access_key_id' => 'k' } },
            users: { 'host1' => 'secret1' },
            htpasswd_salt: '12345678',
            allowed_clients: ['10.0.0.1'],
          }
        end

        it { is_expected.to compile.with_all_deps }

        # TODO: initial work will run on a single instance, enable when required
        # it { is_expected.to contain_firewall__service('extbackups-rclone').with_port(8443) }
      end
    end
  end
end
