require 'net/http'
require 'json'

module Sfapi
  class Client
    API_PATH = '/api/v1'.freeze
    OPEN_TIMEOUT = 2
    READ_TIMEOUT = 4
    WRITE_READ_TIMEOUT = 30

    NETWORK_ERRORS = [
      Timeout::Error, Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError,
      IOError, EOFError, OpenSSL::SSL::SSLError, Net::ProtocolError
    ].freeze

    def self.configured?
      config = Rails.application.secrets.sfapi || {}
      config[:url].present? && config[:api_key].present?
    end

    def initialize(url: nil, api_key: nil, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT)
      config = Rails.application.secrets.sfapi || {}
      @url = (url || config[:url]).to_s.chomp('/')
      @api_key = (api_key || config[:api_key]).to_s
      @open_timeout = open_timeout
      @read_timeout = read_timeout
    end

    def get(path, params = {}, read_timeout: nil)
      request(Net::HTTP::Get, path, params: params, read_timeout: read_timeout)
    end

    def post(path, body, read_timeout: nil)
      request(Net::HTTP::Post, path, body: body, read_timeout: read_timeout)
    end

    private

    def request(klass, path, params: nil, body: nil, read_timeout: nil)
      raise Unavailable, 'sfapi is not configured' if @url.blank? || @api_key.blank?

      uri = URI.parse("#{@url}#{API_PATH}#{path}")
      uri.query = URI.encode_www_form(params) if params.present?

      req = klass.new(uri)
      req['Authorization'] = "Bearer #{@api_key}"
      req['Accept'] = 'application/json'
      if body
        req['Content-Type'] = 'application/json'
        req.body = body.to_json
      end

      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                                    open_timeout: @open_timeout,
                                                    read_timeout: read_timeout || @read_timeout) do |http|
        http.request(req)
      end

      handle(response)
    rescue *NETWORK_ERRORS => e
      raise Unavailable, "sfapi request failed (#{e.class.name})"
    end

    def handle(response)
      status = response.code.to_i
      case status
      when 200..299 then parse(response, status)
      when 404 then raise NotFound.new('sfapi returned 404', status: status)
      when 409 then raise Conflict.new('sfapi returned 409', status: status)
      when 422 then raise Invalid.new('sfapi returned 422', status: status)
      else raise Unavailable.new("sfapi returned #{status}", status: status)
      end
    end

    def parse(response, status)
      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      raise Unavailable.new('sfapi returned a body that is not JSON', status: status)
    end
  end
end
