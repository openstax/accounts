require 'rails_helper'

RSpec.describe 'filtered log parameters', type: :request do
  let(:filter) { ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters) }

  it 'masks signup PINs, OAuth state and signed-params signatures' do
    filtered = filter.filter(
      'confirm' => { 'pin' => +'123456' },
      'state' => +'signed-state',
      'sp' => { 'signature' => +'abc' }
    )

    expect(filtered.to_json).not_to match(/123456|signed-state|abc/)
  end

  # Both the log's "Parameters:" line and Sentry's breadcrumbs come from this payload.
  def logged_params(body)
    payloads = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { payloads << payload }, 'process_action.action_controller') do
      post '/i/login', params: body, headers: { 'CONTENT_TYPE' => 'application/x-www-form-urlencoded' }
    end
    payloads.last[:params]
  end

  [
    '{"password":"hunter2","pin":123456,"state":"signed-state"}',
    '{"users":[{"password":"hunter2"}]}',
    '{"password":"hunter2=123456&signed-state"}'
  ].each do |body|
    it "masks #{body} sent as a form" do
      params = logged_params(body)

      expect(params.to_json).not_to match(/hunter2|123456|signed-state/)
      expect(params).to include('action' => 'login', '[FILTERED]' => '[FILTERED]')
    end
  end

  it 'keeps the names in an ordinary form' do
    expect(logged_params('login_form[email]=someone&login_form[password]=hunter2')['login_form'])
      .to eq('email' => 'someone', 'password' => '[FILTERED]')
  end

  it 'leaves parameters whose names only contain those words' do
    expect(filter.filter('school_state' => +'Texas', 'opinion' => +'good'))
      .to eq('school_state' => 'Texas', 'opinion' => 'good')
  end
end
