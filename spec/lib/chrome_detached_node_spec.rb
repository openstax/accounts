require 'rails_helper'

RSpec.describe ChromeDetachedNodeAsStale do
  def respond_with(error, message)
    Selenium::WebDriver::Remote::Response.new(
      500, 'value' => { 'error' => error, 'message' => message, 'stacktrace' => '' }
    )
  end

  it 'raises an error Capybara retries when the node left with its page' do
    message = 'unknown error: unhandled inspector error: ' \
              '{"code":-32000,"message":"Node with given id does not belong to the document"}'

    expect { respond_with('unknown error', message) }
      .to raise_error(Selenium::WebDriver::Error::StaleElementReferenceError)
  end

  it 'leaves other unknown errors alone' do
    expect { respond_with('unknown error', 'unknown error: something else') }
      .to raise_error(Selenium::WebDriver::Error::UnknownError)
  end

  it 'leaves successful responses alone' do
    response = Selenium::WebDriver::Remote::Response.new(200, 'value' => { 'x' => 1 })
    expect(response['value']).to eq('x' => 1)
  end
end
