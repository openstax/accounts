require 'net/http'

module Sfapi
  # Reads sfapi's public routes, which need no key.
  class Client
    API_PATH = '/api/v1'.freeze
    OPEN_TIMEOUT = 1
    READ_TIMEOUT = 2

    NETWORK_ERRORS = [
      Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Net::ProtocolError
    ].freeze

    def self.configured?
      Rails.application.secrets.sfapi_url.present?
    end

    def get(path, params = {})
      uri = URI.parse("#{Rails.application.secrets.sfapi_url.to_s.chomp('/')}#{API_PATH}#{path}")
      uri.query = URI.encode_www_form(params) if params.present?

      response = Net::HTTP.start(
        uri.host, uri.port,
        use_ssl: uri.scheme == 'https', open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT
      ) { |http| http.request(Net::HTTP::Get.new(uri, 'Accept' => 'application/json')) }

      parse(response)
    rescue *NETWORK_ERRORS => e
      raise Unavailable, "sfapi request failed (#{e.class.name})"
    end

    private

    def parse(response)
      status = response.code.to_i
      raise NotFound.new('sfapi returned 404', status: status) if status == 404
      raise Unavailable.new("sfapi returned #{status}", status: status) unless status == 200

      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      raise Unavailable.new('sfapi returned a body that is not JSON', status: status)
    end
  end
end
