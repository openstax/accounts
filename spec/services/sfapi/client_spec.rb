require 'rails_helper'
require 'vcr_helper'
require 'webmock/rspec'

RSpec.describe Sfapi::Client do
  let(:url) { 'https://sfapi.test/api/v1/schools' }

  before { allow(Rails.application.secrets).to receive(:sfapi_url).and_return('https://sfapi.test/') }

  it 'sends the query and returns parsed JSON' do
    stub_request(:get, url).with(query: { domain: 'rice.edu' }).to_return(body: '{"count":0}')

    expect(described_class.new.get('/schools', domain: 'rice.edu')).to eq('count' => 0)
  end

  it 'raises NotFound for a 404' do
    stub_request(:get, url).to_return(status: 404, body: '{}')

    expect { described_class.new.get('/schools') }.to raise_error(Sfapi::NotFound)
  end

  it 'raises Unavailable for any other status' do
    [422, 429, 500, 503].each do |status|
      stub_request(:get, url).to_return(status: status, body: '{}')

      expect { described_class.new.get('/schools') }
        .to raise_error(Sfapi::Unavailable) { |e| expect(e.status).to eq(status) }
    end
  end

  it 'raises Unavailable for a body that is not JSON' do
    stub_request(:get, url).to_return(body: '<html>')

    expect { described_class.new.get('/schools') }.to raise_error(Sfapi::Unavailable, /not JSON/)
  end

  it 'raises Unavailable when sfapi cannot be reached' do
    [Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED, SocketError, OpenSSL::SSL::SSLError].each do |error|
      stub_request(:get, url).to_raise(error)

      expect { described_class.new.get('/schools') }.to raise_error(Sfapi::Unavailable, /#{error.name}/)
    end
  end
end
