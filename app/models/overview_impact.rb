# What the overview's "Your impact" card shows for one instructor: lifetime numbers from
# Salesforce-confirmed adoptions (read from sfapi), how many saved books they have answered for
# this year, and whatever this year's reports are still waiting on confirmation.
class OverviewImpact
  attr_reader :user

  def initialize(user)
    @user = user
  end

  def any_confirmed?
    adoptions.any?
  end

  def students
    @students ||= adoptions.sum { |adoption| adoption.students.to_i }
  end

  def savings
    @savings ||= adoptions.sum { |adoption| adoption.savings || 0 }
  end

  def years
    @years ||= adoptions.filter_map(&:school_year_label).uniq.size
  end

  def saved_books_count
    saved_titles.size
  end

  def answered_saved_books_count
    @answered_saved_books_count ||= (saved_titles & user.titles_answered_for(school_year)).size
  end

  def school_year
    SchoolYear.current
  end

  def pending
    @pending ||= PendingImpact.new(user)
  end

  def confirmed_unavailable?
    !user.adoptions.available?
  end

  # Nothing confirmed and nothing waiting: the card invites a first report. Never while the
  # confirmed numbers can't be loaded, since they might not be nothing.
  def empty?
    !confirmed_unavailable? && !any_confirmed? && !pending.any?
  end

  private

  def saved_titles
    @saved_titles ||= user.user_books.includes(:book).filter_map { |saved| saved.book&.title }.uniq
  end

  def adoptions
    @adoptions ||= user.adoptions.confirmed
  end
end
