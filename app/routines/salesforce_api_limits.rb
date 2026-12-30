# Reads the org's remaining daily API requests from Salesforce's /limits
# resource, so a bulk task can stop before it starves every other integration.
class SalesforceApiLimits
  class ReadError < StandardError; end

  Reading = Struct.new(:limit, :remaining)

  def self.daily_api_requests(client)
    new(client).daily_api_requests
  end

  def initialize(client)
    @client = client
  end

  def daily_api_requests
    entry = @client.limits['DailyApiRequests']
    max = Integer(entry['Max'])
    remaining = Integer(entry['Remaining'])
    Reading.new(max, remaining)
  rescue StandardError => e
    raise ReadError, "could not read DailyApiRequests from /limits: #{e.class}: #{e.message}"
  end
end
