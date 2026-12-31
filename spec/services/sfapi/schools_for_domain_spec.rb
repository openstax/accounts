require 'rails_helper'
require 'vcr_helper'
require 'webmock/rspec'

RSpec.describe Sfapi::SchoolsForDomain do
  let(:url) { 'https://sfapi.test/api/v1/schools' }
  let!(:main) { FactoryBot.create :school, name: 'Main Campus', salesforce_id: '001MAIN' }
  let!(:north) { FactoryBot.create :school, name: 'North Campus', salesforce_id: '001NORTH' }

  before { allow(Rails.application.secrets).to receive(:sfapi_url).and_return('https://sfapi.test') }

  def stub_sfapi(*ids, domain: 'rice.edu')
    stub_request(:get, url).with(query: { domain: domain })
      .to_return(body: { schools: ids.map { |id| { id: id } } }.to_json)
  end

  it "returns our schools in sfapi's order" do
    stub_sfapi('001NORTH', '001MAIN')

    expect(described_class.call(' Rice.edu ')).to eq [north, main]
  end

  it 'leaves out schools not synced here' do
    stub_sfapi('001NORTH', '001NEW', '001MAIN')

    expect(described_class.call('rice.edu')).to eq [north, main]
  end

  it 'returns nothing when only one of several matches is synced here' do
    stub_sfapi('001NEW', '001MAIN')

    expect(described_class.call('rice.edu')).to eq []
  end

  it 'never returns the placeholder' do
    FactoryBot.create :school, name: School::PLACEHOLDER_NAME, salesforce_id: '001HOME'
    stub_sfapi('001HOME')

    expect(described_class.call('rice.edu')).to eq []
  end

  it 'returns nothing when sfapi finds no school or cannot answer' do
    [404, 429, 500].each do |status|
      stub_request(:get, url).with(query: { domain: 'rice.edu' }).to_return(status: status, body: '{}')

      expect(described_class.call('rice.edu')).to eq []
    end
  end

  it 'does not ask sfapi about anything but a domain' do
    ['', nil, 'rice', 'someone@rice.edu', 'rice..edu', "rice.edu\nx", "#{'a' * 260}.edu"].each do |domain|
      expect(described_class.call(domain)).to eq []
    end
  end

  it 'is off without a url' do
    allow(Rails.application.secrets).to receive(:sfapi_url).and_return(nil)

    expect(described_class.call('rice.edu')).to eq []
  end

  context 'with a cache' do
    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    it 'asks once per domain, also when nothing was found' do
      found = stub_sfapi('001MAIN')
      missing = stub_request(:get, url).with(query: { domain: 'gmail.com' }).to_return(status: 404)

      2.times do
        expect(described_class.call('rice.edu')).to eq [main]
        expect(described_class.call('gmail.com')).to eq []
      end

      expect(found).to have_been_requested.once
      expect(missing).to have_been_requested.once
    end

    it 'asks again after a failure' do
      stub_request(:get, url).with(query: { domain: 'rice.edu' }).to_return(status: 503)
      expect(described_class.call('rice.edu')).to eq []

      stub_sfapi('001MAIN')
      expect(described_class.call('rice.edu')).to eq [main]
    end
  end
end
