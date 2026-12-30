# The most students one report may give for a book: 999, the same as openstax.org's adoption
# form, or a larger count already on file for that book. Salesforce confirms what it receives
# with no review, so this is the only check on a count.
class StudentCountLimit
  MAX = 999

  def initialize(user)
    @user = user
  end

  def for(title:, book_name: nil)
    matching = larger_counts.select do |entry|
      entry[:title] == title || (book_name.present? && entry[:book_name] == book_name)
    end

    [MAX, *matching.map { |entry| entry[:students] }].max
  end

  # {salesforce_abbreviation => limit}, only for books whose limit is above MAX.
  def larger_by_book
    return {} if larger_counts.empty?

    AdoptionBookCatalog.books
                       .to_h { |book| [book.salesforce_abbreviation, self.for(title: book.title, book_name: book.salesforce_abbreviation)] }
                       .select { |_, limit| limit > MAX }
  end

  private

  def larger_counts
    @larger_counts ||= (reports + @user.adoptions.confirmed)
                       .select { |entry| entry.students.to_i > MAX }
                       .map { |entry| { title: title_of(entry), book_name: book_name_of(entry), students: entry.students } }
  end

  def reports
    @user.adoption_reports.using.where('students > ?', MAX).to_a
  end

  def title_of(entry)
    entry.is_a?(AdoptionReport) ? entry.book_title : entry.title
  end

  def book_name_of(entry)
    entry.is_a?(AdoptionReport) ? entry.salesforce_book_name : entry.book_name
  end
end
