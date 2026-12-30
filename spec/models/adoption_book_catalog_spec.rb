require 'rails_helper'

RSpec.describe AdoptionBookCatalog do
  let(:cms_books) do
    [
      { subject_name: 'Math', books: [{ title: 'Calculus Volume 1', salesforce_abbreviation: 'Calculus Vol 1' }] },
      { subject_name: 'Science', books: [
        { title: 'AP® Biology', salesforce_abbreviation: 'AP Bio' },
        { title: 'Biology 2e', salesforce_abbreviation: 'Biology' }
      ] },
      { subject_name: 'Science 2', books: [{ title: 'Biology 2e', salesforce_abbreviation: 'Biology' }] }
    ]
  end

  before { allow_any_instance_of(FetchBookData).to receive(:books_by_subject).and_return(cms_books) }

  it 'lists each book once, sorted by title' do
    expect(described_class.books.map(&:salesforce_abbreviation)).to eq(['AP Bio', 'Biology', 'Calculus Vol 1'])
  end

  describe '.how_using_by_book_for' do
    let(:user) { FactoryBot.create(:user, :terms_agreed, role: 'instructor') }

    it 'keys by abbreviation through the title and keeps the newest answer' do
      Book.create!(book_uuid: SecureRandom.uuid, title: 'AP® Biology', salesforce_name: 'AP Biology')
      stub_sfapi_adoptions(user, [
        sfapi_adoption(book: 'AP Biology', school_year: '2024 - 25', how_using: AdoptionReport::HOW_USING_OPTIONS.second),
        sfapi_adoption(book: 'AP Biology', school_year: '2026 - 27', how_using: AdoptionReport::HOW_USING_OPTIONS.last)
      ])

      expect(described_class.how_using_by_book_for(user)).to eq('AP Bio' => AdoptionReport::HOW_USING_OPTIONS.last)
    end

    it 'falls back to the book name sfapi sends when the local catalog has no such title' do
      stub_sfapi_adoptions(user, [sfapi_adoption(book: 'Calculus Vol 1', how_using: AdoptionReport::HOW_USING_OPTIONS.first)])

      expect(described_class.how_using_by_book_for(user)).to eq('Calculus Vol 1' => AdoptionReport::HOW_USING_OPTIONS.first)
    end

    it 'is empty while sfapi is down' do
      stub_sfapi_adoptions_down(user)

      expect(described_class.how_using_by_book_for(user)).to eq({})
    end
  end
end
