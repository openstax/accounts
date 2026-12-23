# sfapi is the service that caches Salesforce for OpenStax apps. Messages on these errors
# carry a status or an error class, never a uuid or a response body.
module Sfapi
  class Error < StandardError
    attr_reader :status

    def initialize(message = nil, status: nil)
      @status = status
      super(message)
    end
  end

  class NotFound < Error; end
  class Conflict < Error; end
  class Invalid < Error; end
  class Unavailable < Error; end
end
