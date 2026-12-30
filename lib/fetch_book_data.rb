require 'net/http'

# Service object for pulling in book data from the CMS
class FetchBookData
  CMS_API_URL = Rails.application.secrets.cms_api_url
  TITLES_URL = "#{CMS_API_URL}v2/pages/?type=books.Book&format=json&limit=250&fields=_,title,book_subjects,book_state,salesforce_abbreviation"
  SLUGS_URL = "#{CMS_API_URL}v2/pages/?type=books.Book&format=json&limit=250&fields=_,slug,salesforce_abbreviation"
  SUBJECTS_URL = "#{CMS_API_URL}v2/pages/subjects/"
  OPEN_TIMEOUT = 5
  # The CMS took 2-4 seconds to build the subjects list with its cache cold (Dec 2026).
  READ_TIMEOUT = 15
  CACHE_DURATION = 1.day
  # Part of both cache keys. Bump it when what these methods return changes for
  # the same CMS data (as when the book-state filter changed), so a deploy does
  # not serve the previous filter's results out of the shared cache for a day.
  CACHE_VERSION = 2
  # Same states as the book selector on openstax.org. An allowlist, so a book
  # with no state or a state added later stays hidden until it is listed here.
  # Deprecated books are older editions: left in, one that sorts ahead of its
  # live edition wins the per-abbreviation de-duplication and the picker shows
  # the old title and cover. See
  # https://github.com/openstax/openstax-cms/blob/main/books/constants.py#L7
  LISTED_BOOK_STATES = %w[live new_edition_available coming_soon].freeze

  # Neither is cached when empty, so a failed fetch is retried on the next call
  # instead of leaving the book picker empty for a day.
  def titles
    @titles ||= Rails.cache.fetch(
      "BookData.titles.v#{CACHE_VERSION}", expires_in: CACHE_DURATION, skip_nil: true
    ) { fetch_titles.presence } || []
  end

  def books_by_subject
    @books_by_subject ||= Rails.cache.fetch(
      "BookData.books_by_subject.v#{CACHE_VERSION}", expires_in: CACHE_DURATION, skip_nil: true
    ) { fetch_books_by_subject.presence } || []
  end

  # Every book page in any state, so retired editions still resolve.
  # Not cached when empty, so a failed fetch is retried on the next call.
  def abbreviations_by_slug
    @abbreviations_by_slug ||= Rails.cache.fetch(
      "BookData.abbreviations_by_slug.v#{CACHE_VERSION}", expires_in: CACHE_DURATION, skip_nil: true
    ) { fetch_abbreviations_by_slug.presence } || {}
  end

  def fetch_titles
    results = cms_fetch(TITLES_URL)
    return [] if results.blank?

    items = results.fetch('items', [])
    books = items.select { |i| LISTED_BOOK_STATES.include?(i['book_state']) }

    books_with_subject = []

    books.each { |book|
      book_name = book.fetch('title', nil)
      book_salesforce_name = book.fetch('salesforce_abbreviation', nil)
      next if book_name.nil? || book_salesforce_name.nil?

      subjects = book.fetch('book_subjects', [])

      subjects.each { |subject|
        subject_name = subject.fetch('subject_name', 'missing subject_name')

        books_with_subject << [subject_name, [[book_name, book_salesforce_name]]]
      }
    }

    books_with_subject
  end

  def fetch_abbreviations_by_slug
    results = cms_fetch(SLUGS_URL)
    return {} if results.blank?

    results.fetch('items', []).each_with_object({}) do |item, map|
      slug = item.dig('meta', 'slug')
      abbreviation = item['salesforce_abbreviation']
      map[slug] = abbreviation if slug.present? && abbreviation.present?
    end
  end

  def fetch_books_by_subject
    results = cms_fetch(SUBJECTS_URL)
    return [] if results.blank?

    books = results.fetch('books', [])
    books = books.select { |b| LISTED_BOOK_STATES.include?(b['book_state']) }
    books = books.select { |b| b['salesforce_abbreviation'].present? && b['title'].present? }

    subject_map = {}

    books.each do |book|
      subjects = book.fetch('subjects', [])
      subjects.each do |subject_name|
        subject_map[subject_name] ||= []
        subject_map[subject_name] << {
          title: book['title'],
          salesforce_abbreviation: book['salesforce_abbreviation'],
          cover_url: book['cover_url']
        }
      end
    end

    subject_map.sort_by { |name, _| name }.map do |name, subject_books|
      {
        subject_name: name,
        books: subject_books.sort_by { |b| b[:title] }.uniq { |b| b[:salesforce_abbreviation] }
      }
    end
  end

  private ###################

  def cms_fetch(uri)
    uri = URI(uri)

    begin
      Net::HTTP.start(
        uri.host, uri.port, use_ssl: true, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT
      ) do |http|
        response = http.request(Net::HTTP::Get.new(uri))
        body = JSON.parse(response.body)
        return body
      end
    rescue Net::OpenTimeout, Net::ReadTimeout
      Sentry.capture_message("Fetching book data from the CMS timed out")
      return nil
    rescue => ee
      # We don't want explosions here to trickle out and impact callers
      Sentry.capture_exception(ee)
      return nil
    end
  end
end
