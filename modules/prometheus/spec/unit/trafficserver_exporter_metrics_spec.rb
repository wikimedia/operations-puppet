# SPDX-License-Identifier: Apache-2.0
require 'yaml'

describe 'prometheus trafficserver_exporter metrics.yaml' do
  filename = File.expand_path('../../files/trafficserver_exporter/metrics.yaml', __dir__)

  let(:metrics) { YAML.safe_load(File.read(filename)) }

  it 'is valid YAML' do
    expect { metrics }.not_to raise_error
  end

  it 'is a non-empty mapping of metrics definitions' do
    expect(metrics).to be_a(Hash)
    expect(metrics).not_to be_empty
  end

  it 'gives every metric documentation, type and values' do
    metrics.each do |name, metric|
      expect(metric).to include('documentation', 'type', 'values'), "trafficserver metric #{name} is malformed"
      expect(metric['values']).to be_an(Array), "trafficserver metric #{name}: values must be a list"
    end
  end
end
