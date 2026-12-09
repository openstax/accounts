require 'rails_helper'

RSpec.describe Salesforce::AdoptionSync do
  subject(:service) { described_class.new(logger: Logger.new(nil)) }

  describe '#build_attributes' do
    let(:sf_record) do
      {
        'Id' => 'a01XYZ',
        'Name' => 'AD-100',
        'Adoption_Type__c' => '',
        'Languages__c' => 'English; Spanish',
        'Students__c' => '45',
        'Class_Start_Date__c' => '2025-01-10',
        'Related_Account__c' => '001ABC',
        'Related_Contact__c' => '003DEF',
        'Book__c' => 'bk-uuid'
      }
    end

    it 'does not overwrite string attributes with blanks' do
      attrs = service.send(:build_attributes, sf_record)
      expect(attrs).not_to include(:adoption_type)
    end

    it 'parses languages into an array' do
      attrs = service.send(:build_attributes, sf_record)
      expect(attrs[:languages]).to eq(%w[English Spanish])
    end

    it 'coerces numeric values' do
      attrs = service.send(:build_attributes, sf_record)
      expect(attrs[:students]).to eq(45)
    end

    it 'allows relationship identifiers to be nil' do
      attrs = service.send(:build_attributes, sf_record)
      expect(attrs[:salesforce_account_id]).to eq('001ABC')
      expect(attrs[:salesforce_contact_id]).to eq('003DEF')
      expect(attrs[:salesforce_book_id]).to eq('bk-uuid')
    end
  end

  describe '#fetch_batches' do
    it 'yields each page and follows Restforce pagination' do
      client = double('restforce client')
      page2 = Restforce::Collection.new({ 'records' => [{ 'Id' => 'a02' }], 'totalSize' => 2 }, client)
      page1 = Restforce::Collection.new(
        { 'records' => [{ 'Id' => 'a01' }], 'totalSize' => 2, 'nextRecordsUrl' => '/next' }, client
      )
      allow(client).to receive(:query).and_return(page1)
      allow(client).to receive(:get).with('/next').and_return(double(body: page2))

      paginating_service = described_class.new(logger: Logger.new(nil), client: client)
      batches = []
      paginating_service.send(:fetch_batches) { |batch| batches << batch.map { |record| record['Id'] } }

      expect(batches).to eq([['a01'], ['a02']])
    end
  end

  describe 'the Sentry cron monitor' do
    it 'sends a monitor_config matching the cron:day schedule, so Sentry can create the monitor' do
      client = double('restforce client')
      allow(client).to receive(:query).and_return(
        Restforce::Collection.new({ 'records' => [], 'totalSize' => 0 }, client)
      )
      allow(Sentry).to receive(:capture_check_in).and_return('the-check-in-id')

      described_class.new(logger: Logger.new(nil), client: client).call

      expect(Sentry).to have_received(:capture_check_in).with(
        described_class::CHECK_IN_SLUG,
        :in_progress,
        monitor_config: an_object_having_attributes(
          schedule: an_object_having_attributes(value: '30 8 * * *')
        )
      )
      expect(Sentry).to have_received(:capture_check_in).with(
        described_class::CHECK_IN_SLUG, :ok, check_in_id: 'the-check-in-id'
      )
    end
  end

  describe '#apply_relationships' do
    let(:school) { FactoryBot.create(:school, salesforce_id: '001SCHOOL') }
    let(:user)   { FactoryBot.create(:user, salesforce_contact_id: '003CONTACT') }
    let(:book)   { Book.create!(book_uuid: 'bk-uuid', title: 'Test Book', salesforce_book_id: 'bk-uuid') }

    it 'assigns matching school and user' do
      adoption = Adoption.new(salesforce_account_id: school.salesforce_id,
                              salesforce_contact_id: user.salesforce_contact_id,
                              salesforce_book_id: book.book_uuid)

      service.send(:apply_relationships,
                   adoption,
                   { school.salesforce_id => school },
                   { user.salesforce_contact_id => user },
                   { book.salesforce_book_id => book })

      expect(adoption.school).to eq(school)
      expect(adoption.user).to eq(user)
      expect(adoption.book).to eq(book)
    end
  end
end
