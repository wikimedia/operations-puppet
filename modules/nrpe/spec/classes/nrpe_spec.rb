require_relative '../../../../rake_modules/spec_helper'

describe 'nrpe' do
  on_supported_os(WMFConfig.test_on).each do |os, facts|
    context "On #{os}" do
      let(:facts) { facts }
      let(:params) { { allowed_hosts: ['10.10.10.10'] } }

      context "default run" do
        it { should contain_package('monitoring-plugins') }
        it { should contain_package('monitoring-plugins-basic') }
        it { should contain_package('monitoring-plugins-standard') }
      end
    end
  end
end
