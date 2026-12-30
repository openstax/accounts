require 'rails_helper'

RSpec.describe Sfapi::SampleAdoptions do
  let(:user) { FactoryBot.create(:user, :terms_agreed, role: :instructor, salesforce_contact_id: '003X') }
  let(:collection) { Sfapi::UserAdoptions.new(user) }
  let(:unconfigured) { { url: nil, api_key: nil } }

  def set_up(environment, sfapi)
    allow(Rails.application.secrets).to receive(:environment_name).and_return(environment)
    allow(Rails.application.secrets).to receive(:sfapi).and_return(sfapi)
  end

  before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

  %w[development dev].each do |environment|
    it "stands in for an unconfigured sfapi in #{environment}, without a Sentry message" do
      set_up(environment, unconfigured)
      expect(Sentry).not_to receive(:capture_message)

      expect(collection).to be_available
      expect(collection.confirmed.size).to eq(3)
      expect(collection.confirmed_for(SchoolYear.current).map(&:students)).to eq([120])
    end
  end

  it 'gives nothing to a user with no Contact' do
    set_up('dev', unconfigured)
    user.update_column(:salesforce_contact_id, nil)

    expect(collection.all).to eq([])
  end

  %w[qa staging production].each do |environment|
    it "is never used in #{environment}: a missing configuration is an outage there" do
      set_up(environment, unconfigured)
      expect(Sentry).to receive(:capture_message).with(/Sfapi adoptions unavailable/, level: :warning)

      expect(collection).not_to be_available
      expect(collection.all).to eq([])
    end
  end

  it 'gives way to a configured sfapi in dev' do
    set_up('dev', { url: 'https://sfapi.test', api_key: 'key' })
    stub_sfapi_adoptions(user, [sfapi_adoption(book: 'Physics')])

    expect(collection.all.map(&:book_name)).to eq(['Physics'])
  end
end
