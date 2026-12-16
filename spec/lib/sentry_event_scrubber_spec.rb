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

  def sent_json(body)
    sent_event('/api/users', method: 'POST', input: body, 'CONTENT_TYPE' => 'application/json')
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

  it 'masks credentials in a submitted form and keeps the other fields' do
    params = {
      login_form: { email: 'ada@example.org', password: 'hunter2' },
      confirm: { pin: '123456' },
      user: { school_state: 'Texas' }
    }
    event = sent_event('/i/login', method: 'POST', params: params)

    expect(event.dig(:request, :data)).to eq(
      'login_form' => { 'email' => 'ada@example.org', 'password' => '[Filtered]' },
      'confirm' => { 'pin' => '[Filtered]' },
      'user' => { 'school_state' => 'Texas' }
    )
  end

  it 'masks credentials in a JSON body' do
    event = sent_json({ username: 'ada', client_secret: 'shh', users: [{ password: 'pw' }] }.to_json)

    expect(JSON.parse(event.dig(:request, :data))).to eq(
      'username' => 'ada',
      'client_secret' => '[Filtered]',
      'users' => [{ 'password' => '[Filtered]' }]
    )
  end

  it 'masks a whole body it cannot parse' do
    event = sent_json('{"password":"hunter2')

    expect(event.dig(:request, :data)).to eq '[Filtered]'
  end

  it 'masks credentials in the query string, the referring page and an emailed link' do
    event = sent_event(
      '/i/verify_email_by_code/email-code?token=reset-me&sp%5Bsignature%5D=signed&return_to=%2Fhome',
      'HTTP_REFERER' => 'https://accounts.openstax.org/i/change_password?token=reset-me&a=1'
    )

    expect(event[:request].to_json).not_to match(/email-code|reset-me|signed/)
    expect(event.dig(:request, :query_string)).to end_with('&return_to=%2Fhome')
    expect(event.dig(:request, :headers, 'Referer')).to end_with('?token=[Filtered]&a=1')
  end

  it 'masks credentials in breadcrumbs' do
    expect(breadcrumb(path: '/oauth/authorize?code=abc&client_id=7', params: { 'pin' => '123456' }))
      .to eq(path: '/oauth/authorize?code=[Filtered]&client_id=7', params: { pin: '[Filtered]' })
    expect(breadcrumb(location: 'https://tutor.example.org/callback#access_token=abc&x=1'))
      .to eq(location: 'https://tutor.example.org/callback#access_token=[Filtered]&x=1')
    expect(breadcrumb(url: 'https://graph.facebook.com/me', query: 'access_token=abc&fields=name'))
      .to eq(url: 'https://graph.facebook.com/me', query: 'access_token=[Filtered]&fields=name')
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
