require 'rails_helper'

RSpec.describe Sfapi::UserAdoptions do
  let(:user) { FactoryBot.create(:user, :terms_agreed, role: :instructor) }
  let(:memory_cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:url) { "#{SfapiHelpers::SFAPI_BASE}/adoptions" }

  before do
    stub_sentry
    allow(Rails).to receive(:cache).and_return(memory_cache)
  end

  def collection
    described_class.new(user)
  end

  context 'with adoptions' do
    let(:rows) do
      [sfapi_adoption(book: 'Biology', title: 'Biology 2e', school_year: '2026 - 27', students: 50, savings: 5000.5),
       sfapi_adoption(book: 'Calculus Vol 1', school_year: '2025 - 26', students: 20),
       sfapi_adoption(book: 'Physics', school_year: '2026 - 27', confirmation_type: 'Third Party Adoption')]
    end

    before { stub_sfapi_adoptions(user, rows) }

    it 'reads, types and filters the adoptions' do
      expect(collection).to be_available
      adoption = collection.all.first

      expect(adoption).to have_attributes(school_year_label: '2026 - 27', school_year_start: 2026, students: 50,
                                          savings: BigDecimal('5000.5'), confirmation_date: Date.new(2026, 9, 1))
      expect(collection.all.size).to eq(3)
      expect(collection.confirmed.size).to eq(2)
      expect(collection.confirmed_for('2026 - 27').map(&:book_name)).to eq(['Biology'])
      expect(collection).to be_any
    end

    it 'matches the local book on salesforce_name in one query for the whole collection' do
      Book.create!(book_uuid: SecureRandom.uuid, title: 'Biology 2e (local)', salesforce_name: 'Biology')
      Book.create!(book_uuid: SecureRandom.uuid, title: 'Calculus Volume 1', salesforce_name: 'Calculus Vol 1')

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql] =~ /FROM "books"/ }
      ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { collection.all }

      expect(queries.size).to eq(1)
      expect(collection.all.map(&:title)).to eq(['Biology 2e (local)', 'Calculus Volume 1', 'Physics'])
    end

    it 'does not call sfapi again for a second collection within five minutes' do
      collection.all
      collection.all
      described_class.new(user).all

      expect(WebMock).to have_requested(:get, url).with(query: { accounts_uuid: user.uuid }).once
    end

    it 'asks again once the cached payload has expired' do
      collection.all
      Timecop.travel(6.minutes.from_now) { described_class.new(user).all }

      expect(WebMock).to have_requested(:get, url).with(query: { accounts_uuid: user.uuid }).twice
    end

    it 'is rebuilt after User#reload' do
      first = user.adoptions
      user.reload

      expect(user.adoptions).not_to equal(first)
    end
  end

  describe 'titles' do
    it 'prefers the local book, then the CMS catalog, then the official name, then the name' do
      Book.create!(book_uuid: SecureRandom.uuid, title: 'Local Title', salesforce_name: 'Local')
      allow_any_instance_of(FetchBookData).to receive(:books_by_subject).and_return(
        [{ subject_name: 'Math', books: [{ title: 'Catalog Title', salesforce_abbreviation: 'Catalog' }] }]
      )
      stub_sfapi_adoptions(user, [
        sfapi_adoption(book: 'Local', title: 'Official A'),
        sfapi_adoption(book: 'Catalog', title: 'Official B'),
        sfapi_adoption(book: 'Elsewhere', title: 'Official C'),
        sfapi_adoption(book: 'Bare', title: nil)
      ])

      expect(collection.all.map(&:title)).to eq(['Local Title', 'Catalog Title', 'Official C', 'Bare'])
    end

    it 'still names the book when the CMS cannot be read' do
      allow_any_instance_of(FetchBookData).to receive(:books_by_subject).and_raise(StandardError)
      stub_sfapi_adoptions(user, [sfapi_adoption(book: 'Elsewhere', title: 'Official C')])

      expect(collection.all.map(&:title)).to eq(['Official C'])
    end

    it 'has no title when sfapi sends no book' do
      stub_sfapi_adoptions(user, [sfapi_adoption(book: nil)])

      expect(collection.all.first.title).to be_nil
    end
  end

  describe 'who is asked about' do
    it 'does not call sfapi for a user with no Contact id, and is available and empty' do
      expect(user.salesforce_contact_id).to be_blank

      expect(collection).to be_available
      expect(collection.all).to eq([])
      expect(WebMock).not_to have_requested(:get, url).with(query: hash_including({}))
    end

    it 'does not call sfapi for a student or a self-learner' do
      %i[student self_learner].each do |role|
        other = FactoryBot.create(:user, :terms_agreed, role: role, salesforce_contact_id: '003X')

        expect(described_class.new(other)).to be_available
        expect(described_class.new(other).all).to eq([])
      end
      expect(WebMock).not_to have_requested(:get, url).with(query: hash_including({}))
    end

    it 'treats a Contact with no adoptions as available and empty' do
      stub_sfapi_adoptions(user, [])

      expect(collection).to be_available
      expect(collection).not_to be_any
    end
  end

  describe 'when sfapi fails' do
    before { stub_sfapi_adoptions_down(user) }

    it 'is empty and unavailable, and never raises' do
      expect(collection).not_to be_available
      expect(collection.all).to eq([])
      expect(collection.confirmed).to eq([])
      expect(collection.confirmed_for('2026 - 27')).to eq([])
      expect(collection).not_to be_any
    end

    it 'covers timeouts, a bad body and a missing configuration the same way' do
      stub_request(:get, url).with(query: { accounts_uuid: user.uuid }).to_timeout
      expect(collection).not_to be_available

      memory_cache.clear
      stub_request(:get, url).with(query: { accounts_uuid: user.uuid }).to_return(status: 200, body: '{"adoptions":"nope"}')
      expect(collection).not_to be_available

      memory_cache.clear
      allow(Rails.application.secrets).to receive(:sfapi).and_return({ url: nil, api_key: nil })
      expect(collection).not_to be_available
    end

    it 'stops asking for 30 seconds, for every user, and reports once' do
      other = FactoryBot.create(:user, :terms_agreed, role: :instructor, salesforce_contact_id: '003Y')
      stub_request(:get, url).with(query: { accounts_uuid: other.uuid }).to_return(status: 502, body: '{}')

      expect(collection).not_to be_available
      expect(described_class.new(other)).not_to be_available
      expect(described_class.new(user)).not_to be_available

      expect(WebMock).to have_requested(:get, url).with(query: hash_including({})).once
      expect(Sentry).to have_received(:capture_message).once
    end

    it 'tries again after the pause, and caches the recovery' do
      expect(collection).not_to be_available

      stub_sfapi_adoptions(user, [sfapi_adoption])
      Timecop.travel(31.seconds.from_now) do
        expect(described_class.new(user)).to be_available
        expect(described_class.new(user).confirmed.size).to eq(1)
      end
    end

    it 'does not put the uuid in the Sentry text' do
      collection.available?

      expect(Sentry).to have_received(:capture_message).with(satisfy { |text| !text.include?(user.uuid) }, anything)
    end
  end
end
