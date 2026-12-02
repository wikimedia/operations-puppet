# SPDX-License-Identifier: Apache-2.0
require_relative '../../../../rake_modules/spec_helper'

describe 'profile::extbackups::client' do
  on_supported_os(WMFConfig.test_on(13, 13)).each do |os, os_facts|
    context "on #{os}" do
      let(:facts) { os_facts }

      context 'with default (absent) hiera' do
        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_class('extbackups::client').with_ensure('absent') }
      end

      context 'present' do
        let(:params) do
          {
            ensure: 'present',
            server: 'backup.example.org',
            rest_password: 'secret1',
            instance_key: 'instance-key',
          }
        end

        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_package('restic') }
      end
    end
  end
end
