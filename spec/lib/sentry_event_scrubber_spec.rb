require 'rails_helper'

RSpec.describe SentryEventScrubber, type: :lib do
  # The app's own initializer, which only calls Sentry.init in production.
  let(:config) do
    Sentry::Configuration.new.tap do |config|
      allow(Sentry).to receive(:init).and_yield(config)
      allow(Rails.env).to receive(:production?).and_return(true)
      load Rails.root.join('config/initializers/sentry.rb')
      allow(Rails.env).to receive(:production?).and_call_original

      config.dsn = 'http://key@sentry.localdomain/42'
      config.enabled_environments = [config.environment]
      config.transport.transport_class = Sentry::DummyTransport
      config.background_worker_threads = 0
    end
  end
  let(:client) { Sentry::Client.new(config) }
  let(:scope) { Sentry::Scope.new }

  def sent_event(url = '/', **env)
    scope.set_rack_env(Rack::MockRequest.env_for("https://accounts.openstax.org#{url}", env))
    client.capture_event(client.event_from_message('boom'), scope)
    client.transport.events.last.to_hash
  end

  def breadcrumb(data)
    scope.add_breadcrumb(Sentry::Breadcrumb.new(category: 'test', data: data))
    sent_event.dig(:breadcrumbs, :values).last[:data].deep_symbolize_keys
  end

  it 'drops cookies and credential headers, and keeps the other headers' do
    event = sent_event(
      'HTTP_COOKIE' => 'oxa=sso-jwt; _accounts_session_production=abc',
      'HTTP_AUTHORIZATION' => 'Bearer api-jwt',
      'HTTP_X_CSRF_TOKEN' => 'csrf-value',
      'HTTP_USER_AGENT' => 'Chrome'
    )

    expect(event[:request].to_json).not_to match(/sso-jwt|_accounts_session|api-jwt|csrf-value/)
    expect(event.dig(:request, :headers)).to include('User-Agent' => 'Chrome')
  end

  it 'sends no form, JSON body, query string or IP address' do
    form = sent_event('/i/login?token=reset-me', method: 'POST', params: { login_form: { password: 'hunter2' } },
                                                 'REMOTE_ADDR' => '203.0.113.9')
    json = sent_event('/api/users', method: 'POST', input: '{"password":"hunter2"}',
                                    'CONTENT_TYPE' => 'application/json')

    expect(form[:request].to_json).not_to match(/hunter2|reset-me|203\.0\.113/)
    expect(json[:request].to_json).not_to match(/hunter2/)
    expect(form.dig(:request, :url)).to eq 'https://accounts.openstax.org/i/login'
  end

  it 'masks credentials in the referring page and an emailed link' do
    event = sent_event(
      '/i/verify_email_by_code/email-code',
      'HTTP_REFERER' => 'https://accounts.openstax.org/i/change_password?token=reset-me&a=1'
    )

    expect(event[:request].to_json).not_to match(/email-code|reset-me/)
    expect(event.dig(:request, :headers, 'Referer')).to end_with('?token=[Filtered]&a=1')
  end

  it 'masks credentials in breadcrumbs' do
    expect(breadcrumb(path: '/oauth/authorize?code=abc&client_id=7', params: { 'pin' => '123456' }))
      .to eq(path: '/oauth/authorize?code=[Filtered]&client_id=7', params: { pin: '[Filtered]' })
    expect(breadcrumb(location: 'https://tutor.example.org/callback#access_token=abc&x=1'))
      .to eq(location: 'https://tutor.example.org/callback#access_token=[Filtered]&x=1')
  end

  it 'leaves the body and query of our own HTTP calls out of breadcrumbs' do
    data = { url: 'https://example.my.salesforce.com/services/oauth2/token', method: 'POST',
             query: 'access_token=abc', body: 'grant_type=client_credentials&client_secret=shh' }

    expect(breadcrumb(data)).to eq(data.slice(:url, :method))
  end

  it 'does not have the SDK record the body of our own HTTP calls' do
    expect(config.send_default_pii).to eq false
  end

  {
    'Started GET "/i/verify_email_by_code/email-code" for 203.0.113.9' =>
      'Started GET "/i/verify_email_by_code/[Filtered]" for 203.0.113.9',
    'Redirected to https://app.example.org/callback?code=abc&x=1' =>
      'Redirected to https://app.example.org/callback?code=[Filtered]&x=1',
    'Completed 200 OK in 12ms' => 'Completed 200 OK in 12ms'
  }.each do |line, scrubbed|
    it "sends the log line #{scrubbed.inspect}" do
      scope.add_breadcrumb(Sentry::Breadcrumb.new(category: 'logger', message: line))

      expect(sent_event.dig(:breadcrumbs, :values).last[:message]).to eq scrubbed
    end
  end

  it 'still reports the error, without request data, when scrubbing fails' do
    allow(described_class).to receive(:scrub_headers).and_raise('unexpected')
    event = sent_event('/i/login?token=reset-me', 'HTTP_COOKIE' => 'oxa=sso-jwt')

    expect(event[:message]).to eq 'boom'
    expect(event[:request].to_json).not_to match(/reset-me|sso-jwt/)
  end

  it 'passes through an event that has no request' do
    client.capture_event(client.event_from_message('cron failed'), scope)

    expect(client.transport.events.last.to_hash).to include(message: 'cron failed')
  end
end
