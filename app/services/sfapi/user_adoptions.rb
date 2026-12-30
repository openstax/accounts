module Sfapi
  # A user's adoptions, read from sfapi on first use and held for the life of this object.
  # Students, self-learners and users with no Salesforce Contact have none to ask for, so that
  # is an available, empty collection. When sfapi can't be reached the collection is empty and
  # `available?` is false, so callers can say "can't load" instead of showing zeros.
  class UserAdoptions
    CONFIRMED = 'OpenStax Confirmed Adoption'.freeze
    CACHE_TTL = 5.minutes
    OUTAGE_PAUSE = 30.seconds
    OUTAGE_KEY = 'sfapi/adoptions/outage'.freeze

    def initialize(user)
      @user = user
    end

    def available?
      load
      @available
    end

    def all
      load
      @all
    end

    def confirmed
      @confirmed ||= all.select(&:confirmed?)
    end

    def confirmed_for(school_year)
      confirmed.select { |adoption| adoption.school_year_label == school_year }
    end

    def any?
      all.any?
    end

    private

    def load
      return if @loaded

      @loaded = true
      payload = payload_for_user
      @available = !payload.nil?
      @all = build(payload)
    end

    def build(payload)
      rows = Array(payload && payload['adoptions']).select { |row| row.is_a?(Hash) }
      return [] if rows.empty?

      names = rows.filter_map { |row| row.dig('book', 'name') if row['book'].is_a?(Hash) }.uniq
      books = Book.where(salesforce_name: names).order(:id).to_a.uniq(&:salesforce_name).index_by(&:salesforce_name)
      catalog = -> { catalog_titles }
      rows.map do |row|
        name = row['book'].is_a?(Hash) ? row['book']['name'] : nil
        Adoption.new(row, book: books[name], catalog_titles: catalog)
      end
    end

    def catalog_titles
      @catalog_titles ||= AdoptionBookCatalog.books.to_h { |book| [book.salesforce_abbreviation, book.title] }
    rescue StandardError
      {}
    end

    def skip?
      @user.student? || @user.self_learner? || @user.salesforce_contact_id.blank?
    end

    # The payload hash, an empty one when there is nothing to ask for, or nil when sfapi failed.
    def payload_for_user
      return { 'adoptions' => [] } if skip?
      return SampleAdoptions.payload if SampleAdoptions.enabled?

      cached = Rails.cache.read(cache_key)
      return cached if cached
      return nil if Rails.cache.exist?(OUTAGE_KEY)

      fetch
    end

    def fetch
      payload = Client.new.get('/adoptions', { accounts_uuid: @user.uuid })
      raise Unavailable, 'sfapi returned an unexpected body' unless payload.is_a?(Hash) && payload['adoptions'].is_a?(Array)

      Rails.cache.write(cache_key, payload, expires_in: CACHE_TTL)
      payload
    rescue StandardError => e
      pause_after(e)
      nil
    end

    def pause_after(error)
      return unless Rails.cache.write(OUTAGE_KEY, true, expires_in: OUTAGE_PAUSE, unless_exist: true)

      Sentry.capture_message("Sfapi adoptions unavailable (#{error.class.name})", level: :warning)
    end

    def cache_key
      "sfapi/adoptions/#{@user.uuid}"
    end
  end
end
