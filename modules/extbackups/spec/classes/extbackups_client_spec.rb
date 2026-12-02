# SPDX-License-Identifier: Apache-2.0
require_relative '../../../../rake_modules/spec_helper'

describe 'extbackups::client' do
  on_supported_os(WMFConfig.test_on(13, 13)).each do |os, os_facts|
    context "on #{os}" do
      let(:facts) { os_facts }
      let(:params) do
        {
          server: 'backup.example.org',
          username: 'host1',
          rest_password: sensitive('secret1'),
          instance_key: sensitive('instance-key'),
        }
      end

      it { is_expected.to compile.with_all_deps }
      it { is_expected.to contain_package('restic') }
      it { is_expected.to contain_package('at') }
      it { is_expected.to contain_file('/etc/extbackups/restic.key').with_mode('0400') }
      it 'writes the repository URL' do
        content = catalogue.resource('File', '/etc/extbackups/restic.env')[:content]
        expect(content).to match(%r{RESTIC_REPOSITORY='rest:https://host1:secret1@backup\.example\.org:8443/host1/'})
        expect(content).to match(%r{RESTIC_PASSWORD_FILE='/etc/extbackups/restic\.key'})
      end
      it 'writes the instance key' do
        content = catalogue.resource('File', '/etc/extbackups/restic.key')[:content]
        expect(content).to eq("instance-key\n")
      end

      context 'with ensure absent' do
        let(:params) { super().merge(ensure: 'absent') }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_file('/etc/extbackups/restic.env').with_ensure('absent') }
        it { is_expected.not_to contain_package('restic') }
      end
    end
  end
end
