# SPDX-License-Identifier: Apache-2.0
require_relative '../../../../rake_modules/spec_helper'

describe 'extbackups::server' do
  on_supported_os(WMFConfig.test_on(13, 13)).each do |os, os_facts|
    context "on #{os}" do
      let(:facts) { os_facts }
      let(:params) do
        {
          image: 'docker-registry.example.org/rclone:1',
          tls_cert: '/etc/extbackups/tls/cert.pem',
          tls_key: '/etc/extbackups/tls/key.pem',
          remote: 'cloud',
          remote_path: 'bucket/backups',
          remotes: { 'cloud' => { 'type' => 's3', 'access_key_id' => sensitive('key') } },
          users: { 'host1' => sensitive('secret1'), 'host2' => sensitive('secret2') },
          htpasswd_salt: sensitive('12345678'),
        }
      end

      it { is_expected.to compile.with_all_deps }
      it { is_expected.to contain_package('podman-compose') }
      it 'serves restic with private repos and TLS' do
        is_expected.to contain_file('/etc/extbackups/compose.yaml')
          .with_content(/\A---/)
          .with_content(%r{serve restic cloud:bucket/backups})
          .with_content(/--append-only/)
          .with_content(%r{--cert /run/secrets/tls_cert})
      end
      it { is_expected.to contain_file('/etc/extbackups/rclone.conf').with_mode('0400') }
      it { is_expected.to contain_file('/etc/extbackups/haproxy.cfg').with_mode('0400') }
      it { is_expected.to contain_file('/etc/extbackups/htpasswd').with_mode('0400') }
      it 'writes the rclone remotes, unwrapping secrets' do
        content = catalogue.resource('File', '/etc/extbackups/rclone.conf')[:content]
        expect(content).to match(/^\[cloud\]$/)
        expect(content).to match(/^type = s3$/)
        expect(content).to match(/^access_key_id = key$/)
      end
      it 'writes one apr1 htpasswd line per user' do
        lines = catalogue.resource('File', '/etc/extbackups/htpasswd')[:content].lines
        expect(lines.length).to eq(2)
        expect(lines[0]).to match(/\Ahost1:\$apr1\$/)
        expect(lines[1]).to match(/\Ahost2:\$apr1\$/)
      end

      context 'with ensure absent' do
        let(:params) { { ensure: 'absent' } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_file('/etc/extbackups/compose.yaml').with_ensure('absent') }
        it { is_expected.not_to contain_package('podman') }
      end

      context 'without TLS' do
        let(:params) do
          {
            image: 'docker-registry.example.org/rclone:1',
            remote: 'cloud',
            remote_path: 'bucket/backups',
            remotes: { 'cloud' => { 'type' => 's3', 'access_key_id' => sensitive('key') } },
            users: { 'host1' => sensitive('secret1'), 'host2' => sensitive('secret2') },
            htpasswd_salt: sensitive('12345678'),
          }
        end
        it { is_expected.to compile.with_all_deps }
        it 'serves restic with private repos and TLS' do
          is_expected.to contain_file('/etc/extbackups/compose.yaml')
            .with_content(/\A---/)
            .without_content(/--cert /)
        end
      end
    end
  end
end
