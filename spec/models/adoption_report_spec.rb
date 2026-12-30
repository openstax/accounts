require 'rails_helper'

RSpec.describe AdoptionReport, type: :model do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { FactoryBot.create(:user, :terms_agreed, role: User::INSTRUCTOR_ROLE) }

  def build_report(overrides = {})
    described_class.new({
      user: user,
      book_title: 'Test Book',
      school_year: '2025 - 26',
      status: 'using',
      source: 'books_modal'
    }.merge(overrides))
  end

  describe 'validations' do
    it 'is valid with the required attributes' do
      expect(build_report).to be_valid
    end

    it 'requires book_title' do
      report = build_report(book_title: nil)
      expect(report).not_to be_valid
      expect(report.errors[:book_title]).to be_present
    end

    it 'requires school_year' do
      report = build_report(school_year: nil)
      expect(report).not_to be_valid
      expect(report.errors[:school_year]).to be_present
    end

    it 'only accepts known statuses' do
      report = build_report(status: 'maybe')
      expect(report).not_to be_valid
      expect(report.errors[:status]).to be_present
    end

    it 'only accepts known sources' do
      report = build_report(source: 'carrier_pigeon')
      expect(report).not_to be_valid
      expect(report.errors[:source]).to be_present
    end

    it 'only accepts the four Salesforce how_using values, or nil' do
      expect(build_report(how_using: nil)).to be_valid
      expect(build_report(how_using: AdoptionReport::HOW_USING_OPTIONS.last)).to be_valid
      expect(build_report(how_using: 'Sort of')).not_to be_valid
    end

    it 'only accepts known surfaces, or nil' do
      expect(build_report(surface: nil)).to be_valid
      expect(build_report(surface: 'impact')).to be_valid
      expect(build_report(surface: 'footer')).not_to be_valid
    end

    it 'is unique per user, Salesforce book name and school year' do
      build_report(salesforce_book_name: 'Biology', book_title: 'Biology 2e').save!
      dup = build_report(salesforce_book_name: 'Biology', book_title: 'Biology for AP')
      expect(dup).not_to be_valid
    end

    it 'requires students to be a non-negative integer when present' do
      report = build_report(students: -1)
      expect(report).not_to be_valid
      expect(report.errors[:students]).to be_present
    end

    it 'allows students to be blank' do
      report = build_report(students: nil)
      expect(report).to be_valid
    end

    it 'enforces uniqueness of book_title scoped to user and school_year' do
      build_report.save!

      duplicate = build_report
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:book_title]).to be_present
    end

    it 'allows the same book_title for a different school year' do
      build_report.save!

      other_year = build_report(school_year: '2026 - 27')
      expect(other_year).to be_valid
    end

    it 'allows the same book_title for a different user' do
      build_report.save!

      other_user_report = build_report(user: FactoryBot.create(:user, :terms_agreed))
      expect(other_user_report).to be_valid
    end
  end

  describe 'scopes' do
    it 'unpushed returns only reports without a salesforce_pushed_at' do
      pushed = build_report(book_title: 'Pushed Book', salesforce_pushed_at: Time.zone.now)
      pushed.save!(validate: false)
      unpushed = build_report(book_title: 'Unpushed Book')
      unpushed.save!

      expect(described_class.unpushed).to include(unpushed)
      expect(described_class.unpushed).not_to include(pushed)
    end

    it 'using returns only reports with status using' do
      using = build_report(book_title: 'Using Book', status: 'using')
      using.save!
      not_using = build_report(book_title: 'Not Using Book', status: 'not_using')
      not_using.save!

      expect(described_class.using).to include(using)
      expect(described_class.using).not_to include(not_using)
    end
  end

  describe '.current_school_year_label' do
    it 'returns the year starting in July of the current calendar year when on or after July 1' do
      travel_to(Time.zone.local(2026, 7, 1)) do
        expect(described_class.current_school_year_label).to eq('2026 - 27')
      end
    end

    it 'still returns the previous year on June 30' do
      travel_to(Time.zone.local(2026, 6, 30, 23, 0)) do
        expect(described_class.current_school_year_label).to eq('2025 - 26')
      end
    end

    it 'returns the previous year start when before July' do
      travel_to(Time.zone.local(2026, 3, 1)) do
        expect(described_class.current_school_year_label).to eq('2025 - 26')
      end
    end
  end

  describe '.pushable' do
    def create_report!(overrides = {})
      build_report({ salesforce_book_name: 'Bio', how_using: described_class::HOW_USING_OPTIONS.first }.merge(overrides)).tap(&:save!)
    end

    it 'includes complete modal and check-in rows' do
      modal = create_report!(book_title: 'A', salesforce_book_name: 'A')
      check_in = create_report!(book_title: 'B', salesforce_book_name: 'B', source: 'check_in')

      expect(described_class.pushable).to contain_exactly(modal, check_in)
    end

    it 'excludes check-in rows missing a book name or a use, not-using rows and pushed rows' do
      create_report!(book_title: 'A', salesforce_book_name: nil, source: 'check_in')
      create_report!(book_title: 'B', salesforce_book_name: 'B', source: 'check_in', how_using: nil)
      create_report!(book_title: 'C', salesforce_book_name: 'C', source: 'check_in', status: 'not_using')
      create_report!(book_title: 'D', salesforce_book_name: 'D', source: 'check_in', salesforce_pushed_at: Time.current)

      expect(described_class.pushable).to be_empty
    end

    it 'sends a considering book again once it becomes "using", even with nothing else changed' do
      report = build_report(status: 'considering', source: 'books_status', salesforce_book_name: 'Biology',
                            how_using: described_class::HOW_USING_OPTIONS.first, salesforce_pushed_at: 1.day.ago)
      report.save!

      report.update!(status: 'using', source: 'books_modal')

      expect(report.reload.salesforce_pushed_at).to be_nil
      expect(described_class.pushable).to include(report)
    end
  end

  describe 'local book-status answers' do
    it 'accepts considering and browsing from the Books tab' do
      %w[considering browsing].each_with_index do |status, index|
        report = build_report(status: status, source: 'books_status', book_title: "Book #{index}", salesforce_book_name: "B#{index}")
        expect(report).to be_valid
      end
    end

    it 'never makes them pushable, even with a book name and a use' do
      %w[considering browsing].each do |status|
        %w[books_status books_modal check_in].each do |source|
          build_report(status: status, source: source, book_title: "#{status}-#{source}", salesforce_book_name: "#{status}-#{source}",
                       how_using: described_class::HOW_USING_OPTIONS.first).save!
        end
      end

      expect(described_class.pushable).to be_empty
    end
  end

  describe '#school_year_start' do
    it 'parses the leading 4-digit year out of a "YYYY - YY" label' do
      report = build_report(school_year: '2026 - 27')
      expect(report.school_year_start).to eq(2026)
    end

    it 'returns nil when the label has no leading year' do
      report = build_report(school_year: 'not a year')
      expect(report.school_year_start).to be_nil
    end
  end

  describe 'student count limit' do
    it 'accepts 999 students and refuses 1000' do
      expect(build_report(students: 999)).to be_valid

      report = build_report(students: 1000)
      expect(report).not_to be_valid
      expect(report.errors[:students]).to be_present
    end

    it 'only limits reports of a book in use' do
      expect(build_report(students: 5000, status: 'not_using')).to be_valid
    end

    it 'accepts a count up to the larger one Salesforce confirmed for the same book' do
      stub_sfapi_adoptions(user, [sfapi_adoption(book: 'Biology', school_year: '2024 - 25', students: 1500)])

      expect(build_report(salesforce_book_name: 'Biology', students: 1500)).to be_valid
      expect(build_report(salesforce_book_name: 'Biology', students: 1501)).not_to be_valid
      expect(build_report(salesforce_book_name: 'Physics', students: 1500)).not_to be_valid
    end

    it 'keeps a larger count already saved editable' do
      report = build_report(salesforce_book_name: 'Biology', students: 40).tap(&:save!)
      report.update_columns(students: 2000)

      expect(report.reload.update(how_using: described_class::HOW_USING_OPTIONS.second)).to be true
    end
  end
end
