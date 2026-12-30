require 'rails_helper'

RSpec.describe BookCatalogSync do
  let(:entries) do
    [{ book_uuid: SecureRandom.uuid, title: 'Biology 2e', salesforce_name: 'Biology', assignable_book: true },
     { book_uuid: SecureRandom.uuid, title: 'Chemistry 2e', salesforce_name: 'Chemistry' }]
  end

  it 'upserts a Book for every CMS entry without calling Salesforce' do
    expect(OpenStax::Salesforce).not_to receive(:configuration)

    expect { described_class.call(entries) }.to change(Book, :count).by(2)

    expect(Book.find_by(book_uuid: entries.first[:book_uuid])).to have_attributes(title: 'Biology 2e', salesforce_name: 'Biology')
  end

  it 'updates an existing Book and keeps going when one entry fails' do
    Book.create!(book_uuid: entries.last[:book_uuid], title: 'Old title')
    allow(Rails.logger).to receive(:error)
    broken = { book_uuid: ' ', title: 'No uuid' }

    described_class.call([broken] + entries)

    expect(Book.find_by(book_uuid: entries.last[:book_uuid]).title).to eq('Chemistry 2e')
    expect(Book.find_by(book_uuid: entries.first[:book_uuid])).to be_present
    expect(Rails.logger).to have_received(:error).with(/Failed to sync book/)
  end
end
