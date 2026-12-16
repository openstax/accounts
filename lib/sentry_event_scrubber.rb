# Removes credentials from an event before it is sent to Sentry. The rest of the
# request stays, since the submitted form is often what explains the error.
class SentryEventScrubber
  MASK = '[Filtered]'.freeze

  SENSITIVE_KEY = /
    passw | secret | token | _key | crypt | salt | certificate | otp | ssn | signature |
    confirmation_(pin|code) | (\A|\[)(pin|code|state)\]?\z
  /ix

  CREDENTIAL_HEADERS = %w[Authorization Proxy-Authorization Cookie X-Csrf-Token].freeze
  URL_KEYS = %i[path location url].freeze

  QUERY_PAIR = /([^&;=?#]+)=([^&;#]*)/
  # This link signs the visitor in, and its code is in the path.
  EMAIL_CODE_PATH = %r{(/verify_email_by_code/)[^/?#]+}

  class << self
    def call(event, _hint = nil)
      scrub_request(event.request) if event.request
      event.breadcrumbs&.each do |crumb|
        scrub_breadcrumb(crumb)
      end
      event
    rescue StandardError => e
      Rails.logger.error("SentryEventScrubber failed, sending without request data: #{e.class}")
      drop_request_data(event)
    end

    private

    def scrub_request(request)
      request.cookies = nil
      request.url = scrub_url(request.url)
      request.query_string = scrub_query(request.query_string)
      request.headers = scrub_headers(request.headers)
      request.data = scrub_body(request.data)
    end

    def scrub_headers(headers)
      return if headers.nil?

      headers = headers.except(*CREDENTIAL_HEADERS)
      headers['Referer'] = scrub_url(headers['Referer']) if headers.key?('Referer')
      headers
    end

    def scrub_body(body)
      return body if body.blank?
      return scrub_params(body) if body.is_a?(Hash)

      scrub_params('body' => JSON.parse(body))['body'].to_json
    rescue JSON::ParserError
      MASK
    end

    def scrub_breadcrumb(crumb)
      return unless crumb.data.is_a?(Hash)

      data = scrub_params(crumb.data)
      URL_KEYS.each do |key|
        data[key] = scrub_url(data[key]) if data.key?(key)
      end
      data[:query] = scrub_query(data[:query]) if data.key?(:query)
      crumb.data = data
    end

    def scrub_params(params)
      ActiveSupport::ParameterFilter.new([SENSITIVE_KEY], mask: MASK).filter(params)
    end

    def scrub_url(url)
      return if url.nil?

      base, separator, rest = url.to_s.partition(/[?#]/)
      base.gsub(EMAIL_CODE_PATH, "\\1#{MASK}") + separator + scrub_query(rest)
    end

    def scrub_query(query)
      query&.to_s&.gsub(QUERY_PAIR) do |pair|
        name = Regexp.last_match(1)
        SENSITIVE_KEY.match?(CGI.unescape(name)) ? "#{name}=#{MASK}" : pair
      end
    end

    def drop_request_data(event)
      event.breadcrumbs = nil
      if (request = event.request)
        request.url = request.query_string = request.cookies = request.headers = request.data = nil
      end
      event
    end
  end
end
