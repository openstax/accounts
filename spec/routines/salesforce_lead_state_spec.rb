require 'rails_helper'

describe SalesforceLeadState do
  let(:lead_class) { OpenStax::Salesforce::Remote::Lead }

  def sent_to_salesforce(lead)
    lead.send(:attributes_for_sfdb).slice('State', 'StateCode', 'Country', 'CountryCode')
  end

  def existing_lead(attributes)
    lead_class.new({ id: '00Q000000000001' }.merge(attributes)).tap(&:clear_changes_information)
  end

  it 'moves a lead off the placeholder country with names only, no state code' do
    lead = existing_lead(country: 'United Arab Emirates')

    described_class.assign(lead, state: 'TX', country: 'United States')

    expect(sent_to_salesforce(lead)).to eq('State' => 'Texas', 'Country' => 'United States')
  end

  ['Texas', 'texas', 'Tx', 'TX '].each do |state|
    it "writes #{state.inspect} as Texas" do
      lead = lead_class.new
      described_class.assign(lead, state: state, country: 'United States')
      expect(lead.state).to eq('Texas')
    end
  end

  {
    'PR' => 'Puerto Rico', 'GU' => 'Guam', 'AS' => 'American Samoa',
    'VI' => 'United States Virgin Islands', 'Virgin Islands' => 'United States Virgin Islands'
  }.each do |state, name|
    it "files #{state} under United States Territory" do
      lead = lead_class.new
      described_class.assign(lead, state: state, country: 'United States')
      expect([lead.state, lead.country]).to eq([name, 'United States Territory'])
    end
  end

  it 'clears a leftover state when the country changes' do
    lead = existing_lead(state: 'Texas', country: 'United States')

    described_class.assign(lead, state: 'Ontario', country: 'Canada')

    expect(sent_to_salesforce(lead)).to eq('State' => nil, 'Country' => 'Canada')
  end

  it 'leaves the state alone when it has no usable one and the country is the same' do
    lead = existing_lead(state: 'Ontario', country: 'Canada')

    described_class.assign(lead, state: nil, country: 'Canada')

    expect(sent_to_salesforce(lead)).to be_empty
  end

  it 'clears the state for a school stored with a blank one' do
    lead = existing_lead(state: 'Texas', country: 'United States')

    described_class.assign(lead, state: '', country: 'United States')

    expect(sent_to_salesforce(lead)).to eq('State' => '')
  end

  it 'never puts a US state under another country' do
    lead = lead_class.new
    described_class.assign(lead, state: 'WA', country: 'Australia')
    expect([lead.state, lead.country]).to eq([nil, 'Australia'])
  end

  [nil, ''].each do |country|
    it "sends a blank country code on a new lead when the country is #{country.inspect}" do
      lead = lead_class.new(email: 'a@example.com')
      described_class.assign(lead, state: 'WA', country: country)
      expect(sent_to_salesforce(lead)).to eq('CountryCode' => nil)
    end
  end

  it 'clears a guessed country and state from an existing lead' do
    lead = existing_lead(state: 'Washington', country: 'United States')

    described_class.assign(lead, state: nil, country: nil)

    expect(sent_to_salesforce(lead)).to eq('State' => nil, 'Country' => nil)
  end

  describe '.rejected?' do
    def message(code, *fields)
      "#{code}: nope\nRESPONSE: #{[{ message: 'nope', errorCode: code, fields: fields }].to_json}"
    end

    it 'recognizes a refusal over the state alone' do
      expect(described_class.rejected?(message('FIELD_INTEGRITY_EXCEPTION', 'StateCode'))).to eq(true)
      expect(described_class.rejected?(message('FIELD_INTEGRITY_EXCEPTION', 'State'))).to eq(true)
    end

    it 'ignores every other refusal' do
      expect(described_class.rejected?(message('FIELD_INTEGRITY_EXCEPTION', 'State', 'School__c'))).to eq(false)
      expect(described_class.rejected?(message('STRING_TOO_LONG', 'State'))).to eq(false)
      expect(described_class.rejected?(nil)).to eq(false)
    end
  end
end
