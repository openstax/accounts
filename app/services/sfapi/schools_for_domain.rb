module Sfapi
  # The schools an email address at this domain may belong to, likeliest first. sfapi
  # decides which: it knows the domains Salesforce holds, and the campuses under them.
  class SchoolsForDomain
    # sfapi limits this route per IP address, and every signup shares the server's.
    CACHE_DURATION = 12.hours
    DOMAIN_FORMAT = /\A(?=.{1,253}\z)([a-z0-9-]{1,63}\.)+[a-z0-9-]{2,63}\z/.freeze

    def self.call(domain)
      new(domain).call
    end

    def initialize(domain)
      @domain = domain.to_s.strip.downcase
    end

    def call
      return [] unless Client.configured? && DOMAIN_FORMAT.match?(@domain)

      ids = salesforce_ids
      schools = School.not_placeholder.where(salesforce_id: ids).index_by(&:salesforce_id)
                      .values_at(*ids).compact

      # A lone school gets filled in, so it must be the only match, not the only one synced here.
      schools.one? && ids.many? ? [] : schools
    rescue Unavailable => e
      Rails.logger.warn("School lookup by email domain failed: #{e.message}")
      []
    end

    private

    def salesforce_ids
      Rails.cache.fetch("sfapi/schools_for_domain/#{@domain}", expires_in: CACHE_DURATION) do
        Client.new.get('/schools', domain: @domain).fetch('schools').pluck('id')
      rescue NotFound
        []
      end
    end
  end
end
