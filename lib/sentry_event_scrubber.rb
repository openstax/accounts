# Removes credentials from an event before it is sent to Sentry. With
# `send_default_pii` off the SDK already leaves out bodies, cookies and query
# strings; it still sends headers, and breadcrumbs with URLs and log lines.
class SentryEventScrubber
  MASK = '[Filtered]'.freeze

  SENSITIVE_KEY = /
    passw | secret | token | _key | crypt | salt | certificate | otp | ssn | signature |
    confirmation_(pin|code) | (\A|\[)(pin|code|state)\]?\z
  /ix

  CREDENTIAL_HEADERS = %w[Authorization Proxy-Authorization Cookie X-Csrf-Token].freeze
  URL_KEYS = %i[path location url].freeze

  QUERY_PAIR = /([^&;=?#\s"']+)=([^&;#\s"']*)/
  # This link signs the visitor in, and its code is in the path.
  EMAIL_CODE_PATH = %r{(/verify_email_by_code/)[^/?#\s"']+}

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
      request.url = scrub_text(request.url)
      request.headers = scrub_headers(request.headers)
    end

    def scrub_headers(headers)
      return if headers.nil?

      headers = headers.except(*CREDENTIAL_HEADERS)
      headers['Referer'] = scrub_text(headers['Referer']) if headers.key?('Referer')
      headers
    end

    def scrub_breadcrumb(crumb)
      crumb.message = scrub_text(crumb.message)
      return unless crumb.data.is_a?(Hash)

      data = scrub_params(crumb.data.except(:body, :query))
      URL_KEYS.each do |key|
        data[key] = scrub_text(data[key]) if data.key?(key)
      end
      crumb.data = data
    end

    def scrub_params(params)
      ActiveSupport::ParameterFilter.new([SENSITIVE_KEY], mask: MASK).filter(params)
    end

    # A URL, or a log line with one in it.
    def scrub_text(text)
      return if text.nil?

      text.to_s.gsub(EMAIL_CODE_PATH, "\\1#{MASK}").gsub(QUERY_PAIR) do |pair|
        name = Regexp.last_match(1)
        SENSITIVE_KEY.match?(CGI.unescape(name)) ? "#{name}=#{MASK}" : pair
      end
    end

    def drop_request_data(event)
      event.breadcrumbs = nil
      event.request.url = event.request.headers = nil if event.request
      event
    end
  end
end
