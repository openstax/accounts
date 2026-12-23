require 'rails_helper'

RSpec.describe Sfapi::Client do
  let(:base) { SfapiHelpers::SFAPI_BASE }

  subject(:client) { described_class.new }

  describe '#get' do
    it 'sends the bearer key and the query, and returns parsed JSON' do
      stub_request(:get, "#{base}/adoptions").with(query: { accounts_uuid: 'abc' }, headers: { 'Authorization' => 'Bearer sfapi_test_key' })
        .to_return(status: 200, body: { count: 0 }.to_json)

      expect(client.get('/adoptions', { accounts_uuid: 'abc' })).to eq('count' => 0)
    end

    it 'uses the short default timeouts' do
      stub_request(:get, "#{base}/x").to_return(status: 200, body: '{}')
      allow(Net::HTTP).to receive(:start).and_call_original

      client.get('/x')

      expect(Net::HTTP).to have_received(:start).with('sfapi.test', 443, hash_including(open_timeout: 2, read_timeout: 4))
    end

    it 'maps 404 to NotFound' do
      stub_request(:get, "#{base}/x").to_return(status: 404, body: '{"code":404,"detail":"secret-body"}')

      expect { client.get('/x') }.to raise_error(Sfapi::NotFound) { |e| expect(e.message).not_to include('secret-body') }
    end

    it 'maps 409 to Conflict and 422 to Invalid' do
      stub_request(:get, "#{base}/c").to_return(status: 409, body: '{}')
      stub_request(:get, "#{base}/i").to_return(status: 422, body: '{}')

      expect { client.get('/c') }.to raise_error(Sfapi::Conflict)
      expect { client.get('/i') }.to raise_error(Sfapi::Invalid)
    end

    it 'maps 429, 5xx, auth failures and other statuses to Unavailable' do
      [429, 500, 502, 503, 401, 403].each do |status|
        stub_request(:get, "#{base}/s#{status}").to_return(status: status, body: '{}')
        expect { client.get("/s#{status}") }.to raise_error(Sfapi::Unavailable) { |e| expect(e.status).to eq(status) }
      end
    end

    it 'maps a body that is not JSON to Unavailable' do
      stub_request(:get, "#{base}/x").to_return(status: 200, body: '<html>oops</html>')

      expect { client.get('/x') }.to raise_error(Sfapi::Unavailable, /not JSON/)
    end

    it 'maps timeouts and connection errors to Unavailable without the request details in the message' do
      stub_request(:get, "#{base}/t").with(query: { accounts_uuid: 'secret-uuid' }).to_timeout
      stub_request(:get, "#{base}/r").to_raise(Errno::ECONNREFUSED)
      stub_request(:get, "#{base}/d").to_raise(SocketError)

      expect { client.get('/t', { accounts_uuid: 'secret-uuid' }) }
        .to raise_error(Sfapi::Unavailable) { |e| expect(e.message).not_to include('secret-uuid') }
      expect { client.get('/r') }.to raise_error(Sfapi::Unavailable, /ECONNREFUSED/)
      expect { client.get('/d') }.to raise_error(Sfapi::Unavailable, /SocketError/)
    end

    it 'raises Unavailable without a request when not configured' do
      unconfigured = described_class.new(url: '', api_key: '')

      expect { unconfigured.get('/x') }.to raise_error(Sfapi::Unavailable, /not configured/)
      expect(WebMock).not_to have_requested(:any, /sfapi/)
    end
  end

  describe '#post' do
    it 'sends a JSON body with a longer read timeout when asked' do
      stub_request(:post, "#{base}/adoptions").with(body: { a: 1 }.to_json, headers: { 'Content-Type' => 'application/json' })
        .to_return(status: 202, body: { status: 'accepted' }.to_json)
      allow(Net::HTTP).to receive(:start).and_call_original

      result = client.post('/adoptions', { a: 1 }, read_timeout: Sfapi::Client::WRITE_READ_TIMEOUT)

      expect(result).to eq('status' => 'accepted')
      expect(Net::HTTP).to have_received(:start).with(anything, anything, hash_including(read_timeout: 30))
    end
  end

  describe '.configured?' do
    it 'is true with a url and key' do
      expect(described_class).to be_configured
    end
  end
end
