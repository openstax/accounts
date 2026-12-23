require 'rails_helper'

RSpec.describe PendingImpact do
  let(:user) { FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE) }
  let(:year) { SchoolYear.current }
  let!(:biology) { Book.create!(book_uuid: SecureRandom.uuid, title: 'Biology 2e', salesforce_name: 'Biology') }
  let!(:physics) { Book.create!(book_uuid: SecureRandom.uuid, title: 'College Physics 2e', salesforce_name: 'College Physics') }

  def report!(book, students:, status: 'using', school_year: year)
    AdoptionReport.create!(user: user, book: book, book_title: book.title, salesforce_book_name: book.salesforce_name,
                           school_year: school_year, source: 'books_modal', status: status, students: students)
  end

  def confirm!(book, school_year: year)
    @confirmed = (@confirmed || []) << sfapi_adoption(book: book.salesforce_name, school_year: school_year, students: 10)
    stub_sfapi_adoptions(user, @confirmed)
  end

  it 'counts this year\'s using reports that have no confirmed adoption yet' do
    report!(biology, students: 120)
    report!(physics, students: 45)
    report!(physics, students: 30, school_year: SchoolYear.label_for(SchoolYear.base_year_for(Time.zone.today) - 1))

    pending = described_class.new(user)

    expect(pending.books).to eq(2)
    expect(pending.students).to eq(165)
  end

  it 'drops a report once Salesforce confirms that book for the year' do
    report!(biology, students: 120)
    report!(physics, students: 45)
    confirm!(biology)

    expect(described_class.new(user).reports.map(&:book_title)).to eq(['College Physics 2e'])
  end

  it 'leaves out reports a reviewer rejected, since they will never count' do
    report!(biology, students: 5000).update_columns(review_status: 'rejected')
    report!(physics, students: 45)

    expect(described_class.new(user).reports.map(&:book_title)).to eq(['College Physics 2e'])
  end

  it 'keeps a report pending while sfapi cannot be reached' do
    report!(biology, students: 120)
    stub_sfapi_adoptions_down(user)

    expect(described_class.new(user).reports.map(&:book_title)).to eq(['Biology 2e'])
  end

  it 'ignores not-using answers' do
    report!(biology, students: 120, status: 'not_using')

    expect(described_class.new(user)).not_to be_any
  end
end
