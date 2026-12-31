# sfapi is the service that caches Salesforce for OpenStax apps.
module Sfapi
  class Error < StandardError
    attr_reader :status

    def initialize(message = nil, status: nil)
      @status = status
      super(message)
    end
  end

  class NotFound < Error; end
  class Unavailable < Error; end
end
