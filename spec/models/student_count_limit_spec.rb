require 'rails_helper'

RSpec.describe StudentCountLimit do
  let(:user) { FactoryBot.create(:user, :terms_agreed, role: User::INSTRUCTOR_ROLE) }

  before do
    allow(AdoptionBookCatalog).to receive(:books).and_return(
      [%w[Biology\ 2e Biology], %w[College\ Physics Physics]].map do |title, name|
        AdoptionBookCatalog::Book.new(title: title, salesforce_abbreviation: name)
      end
    )
  end

  it 'lists only the books with a larger count on file' do
    stub_sfapi_adoptions(user, [sfapi_adoption(book: 'Biology', students: 1200), sfapi_adoption(book: 'Physics', students: 90)])

    expect(described_class.new(user).larger_by_book).to eq('Biology' => 1200)
  end

  it 'falls back to 999 while sfapi cannot be reached' do
    stub_sfapi_adoptions_down(user)

    limit = described_class.new(user)
    expect(limit.larger_by_book).to eq({})
    expect(limit.for(title: 'Biology 2e', book_name: 'Biology')).to eq 999
  end
end
