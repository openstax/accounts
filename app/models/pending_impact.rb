# This school year's "using" reports that Salesforce hasn't confirmed yet. Salesforce takes a
# few minutes to turn a report into an adoption, so without this a report wouldn't change
# anything the instructor sees until then. A report stops being pending once a confirmed
# adoption for the same book and school year exists. While sfapi can't be reached nothing
# counts as confirmed, so every report stays pending.
class PendingImpact
  attr_reader :school_year

  def initialize(user, school_year: SchoolYear.current)
    @user = user
    @school_year = school_year
  end

  def reports
    @reports ||= @user.adoption_reports.using.where(school_year: school_year)
                      .where("review_status IS NULL OR review_status <> 'rejected'").order(:book_title)
                      .reject { |report| confirmed?(report) }
  end

  def any?
    reports.any?
  end

  def students
    reports.sum { |report| report.students.to_i }
  end

  def books
    reports.size
  end

  private

  def confirmed?(report)
    confirmed_keys.any? do |book_id, name, title|
      (report.book_id && report.book_id == book_id) ||
        (report.salesforce_book_name.present? && report.salesforce_book_name == name) ||
        report.book_title == title
    end
  end

  def confirmed_keys
    @confirmed_keys ||= @user.adoptions.confirmed_for(school_year)
                             .map { |adoption| [adoption.book&.id, adoption.book_name, adoption.title] }
  end
end
