require 'rails_helper'

describe ApplicationController, type: :controller do

  let!(:user)               { FactoryBot.create :user, :terms_agreed }
  let!(:app_token)          { FactoryBot.create :doorkeeper_access_token, resource_owner_id: nil }
  let!(:application)        { app_token.application }
  let!(:user_token)         { FactoryBot.create :doorkeeper_access_token,
                                                 application: nil,
                                                 resource_owner_id: user.id }
  let!(:app_and_user_token) { FactoryBot.create :doorkeeper_access_token,
                                                 application: application,
                                                 resource_owner_id: user.id }

  let!(:anonymous_api_user)    { OpenStax::Api::ApiUser.new(nil, -> { nil }) }
  let!(:user_api_user)         { OpenStax::Api::ApiUser.new(user_token, -> { nil }) }
  let!(:app_api_user)          { OpenStax::Api::ApiUser.new(app_token, -> { nil }) }
  let!(:app_and_user_api_user) { OpenStax::Api::ApiUser.new(app_and_user_token, -> { nil }) }

  context 'security log' do
    context 'non-api controller' do
      context 'anonymous user' do
        it 'does not set the user or application fields' do
          expect{ controller.send :security_log, :unknown }.to change{ SecurityLog.count }.by(1)
          security_log = SecurityLog.first
          expect(security_log.user).to be_nil
          expect(security_log.application).to be_nil
        end
      end

      context 'human user' do
        before{ controller.sign_in! user }

        it 'sets the user field but not the application field' do
          expect{ controller.send :security_log, :unknown }.to change{ SecurityLog.count }.by(1)
          security_log = SecurityLog.first
          expect(security_log.user).to eq user
          expect(security_log.application).to be_nil
        end
      end
    end

    context 'api controller' do
      before{ controller.class.send :attr_accessor, :current_api_user }
      after do
        controller.class.send :undef_method, :current_api_user
        controller.class.send :undef_method, :current_api_user=
      end

      context 'anonymous user' do
        before{ controller.current_api_user = anonymous_api_user }

        it 'does not set the user or application fields' do
          expect{ controller.send :security_log, :unknown }.to change{ SecurityLog.count }.by(1)
          security_log = SecurityLog.first
          expect(security_log.user).to be_nil
          expect(security_log.application).to be_nil
        end
      end

      context 'human user (cookie)' do
        before{ controller.current_api_user = user_api_user }

        it 'sets the user field but not the application field' do
          expect{ controller.send :security_log, :unknown }.to change{ SecurityLog.count }.by(1)
          security_log = SecurityLog.first
          expect(security_log.user).to eq user
          expect(security_log.application).to be_nil
        end
      end

      context 'application (client credentials)' do
        before{ controller.current_api_user = app_api_user }

        it 'sets the application field but not the user field' do
          expect{ controller.send :security_log, :unknown }.to change{ SecurityLog.count }.by(1)
          security_log = SecurityLog.first
          expect(security_log.user).to be_nil
          expect(security_log.application).to eq application
        end
      end

      context 'application (authorization code)' do
        before{ controller.current_api_user = app_and_user_api_user }

        it 'sets both user and application fields' do
          expect{ controller.send :security_log, :unknown }.to change{ SecurityLog.count }.by(1)
          security_log = SecurityLog.first
          expect(security_log.user).to eq user
          expect(security_log.application).to eq application
        end
      end
    end
  end

  context 'posthog session linking' do
    let(:api_key) { Rails.application.secrets.posthog_project_api_key }
    let(:session_id) { '0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b' }
    let(:now_ms) { (Time.current.to_f * 1000).to_i }
    let(:sesid) { [now_ms - 60_000, session_id, now_ms - 120_000] }
    let(:consent) { 'consentid:abc,consent:yes,action:yes,necessary:yes,functional:no,analytics:yes' }

    def set_posthog_cookie(value)
      request.cookies["ph_#{api_key}_posthog"] = value.is_a?(String) ? value : value.to_json
    end

    before do
      request.cookies['cookieyes-consent'] = consent
      set_posthog_cookie('distinct_id' => 'anon-123', '$sesid' => sesid)
      allow(OXPosthog).to receive(:log)
      allow(OXPosthog).to receive(:log_anonymous)
    end

    def logged_props
      props = nil
      expect(OXPosthog).to have_received(:log) { |_user, _event, extra| props = extra }
      props
    end

    def logged_anonymous_props
      props = nil
      expect(OXPosthog).to have_received(:log_anonymous) { |_id, _event, extra| props = extra }
      props
    end

    it 'sends the session id with consent' do
      controller.send(:log_posthog, user, 'ev')

      expect(logged_props).to include('$session_id': session_id)
    end

    it 'keeps client_app alongside the session id' do
      allow(controller).to receive(:get_client_app).and_return(double(name: 'Tutor'))

      controller.send(:log_posthog, user, 'ev')

      expect(logged_props).to include('$session_id': session_id, client_app: 'Tutor')
    end

    context 'return_to' do
      def stub_stored_url(url)
        allow(controller).to receive(:stored_url).and_return(url)
        controller.send(:log_posthog, user, 'ev')
      end

      it 'sends the host and first path segment' do
        stub_stored_url('https://openstax.org/books/biology-2e/pages/1-introduction')

        expect(logged_props).to include(return_to: 'openstax.org/books')
      end

      it 'sends only the host for a bare host' do
        stub_stored_url('https://assignable.openstax.org')

        expect(logged_props).to include(return_to: 'assignable.openstax.org')
      end

      it 'drops the query string and fragment' do
        stub_stored_url('https://openstax.org/books?token=secret#frag')

        expect(logged_props).to include(return_to: 'openstax.org/books')
      end

      it 'is omitted without a stored url' do
        stub_stored_url(nil)

        expect(logged_props).not_to have_key(:return_to)
      end

      it 'is omitted when the url does not parse' do
        stub_stored_url('http://exa mple.com:bad port/x')

        expect(logged_props).not_to have_key(:return_to)
      end

      it 'is omitted for a relative url with no host' do
        stub_stored_url('/books/foo')

        expect(logged_props).not_to have_key(:return_to)
      end
    end

    it 'lets explicit extra props win' do
      controller.send(:log_posthog, user, 'ev', '$session_id': 'explicit', client_app: 'Mine')

      expect(logged_props).to include('$session_id': 'explicit', client_app: 'Mine')
    end

    it 'sends no session id without consent' do
      request.cookies['cookieyes-consent'] = 'consentid:abc,analytics:no'

      controller.send(:log_posthog, user, 'ev')

      expect(logged_props).not_to have_key(:'$session_id')
    end

    it 'sends no session id when the consent cookie is absent' do
      request.cookies.delete('cookieyes-consent')

      controller.send(:log_posthog, user, 'ev')

      expect(logged_props).not_to have_key(:'$session_id')
    end

    context 'session limits' do
      it 'drops a session idle for more than 30 minutes' do
        set_posthog_cookie('$sesid' => [now_ms - 31.minutes.in_milliseconds, session_id, now_ms - 40.minutes.in_milliseconds])

        controller.send(:log_posthog, user, 'ev')

        expect(logged_props).not_to have_key(:'$session_id')
      end

      it 'keeps a session idle for under 30 minutes' do
        set_posthog_cookie('$sesid' => [now_ms - 29.minutes.in_milliseconds, session_id, now_ms - 40.minutes.in_milliseconds])

        controller.send(:log_posthog, user, 'ev')

        expect(logged_props).to include('$session_id': session_id)
      end

      it 'drops a session older than 24 hours even when it is active' do
        set_posthog_cookie('$sesid' => [now_ms - 1000, session_id, now_ms - 25.hours.in_milliseconds])

        controller.send(:log_posthog, user, 'ev')

        expect(logged_props).not_to have_key(:'$session_id')
      end

      it 'keeps a long session that started under 24 hours ago' do
        set_posthog_cookie('$sesid' => [now_ms - 1000, session_id, now_ms - 23.hours.in_milliseconds])

        controller.send(:log_posthog, user, 'ev')

        expect(logged_props).to include('$session_id': session_id)
      end
    end

    context 'malformed cookies' do
      [
        ['null', 'null'],
        ['an array', '[]'],
        ['a string', '"x"'],
        ['a number', '42'],
        ['invalid json', '{not json'],
        ['invalid utf-8', "{\"a\":\"\xff\"}"],
        ['no $sesid', { 'distinct_id' => 'anon-123' }],
        ['a null $sesid', { '$sesid' => nil }],
        ['a string $sesid', { '$sesid' => 'abc' }],
        ['a hash $sesid', { '$sesid' => { 'a' => 1 } }],
        ['an empty $sesid', { '$sesid' => [] }],
        ['a short $sesid', { '$sesid' => [1, '0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b'] }],
        ['a non-uuid session id', { '$sesid' => [:now, 'not-a-uuid', :now] }],
        ['a numeric session id', { '$sesid' => [:now, 12345, :now] }],
        ['a uuid with trailing text', { '$sesid' => [:now, "0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b\nx", :now] }],
        ['string timestamps', { '$sesid' => ['1', '0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b', '1'] }],
        ['boolean timestamps', { '$sesid' => [true, '0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b', false] }],
        ['null timestamps', { '$sesid' => [nil, '0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b', nil] }],
        ['infinite timestamps', '{"$sesid":[1e999,"0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b",1e999]}'],
      ].each do |name, value|
        it "sends no session id and does not raise for #{name}" do
          value = value.transform_values { |v| v.is_a?(Array) ? v.map { |x| x == :now ? now_ms : x } : v } if value.is_a?(Hash)
          set_posthog_cookie(value)

          expect { controller.send(:log_posthog, user, 'ev') }.not_to raise_error
          expect(logged_props).not_to have_key(:'$session_id')
        end
      end
    end

    context 'anonymous events' do
      it 'sends the session id with consent' do
        controller.send(:log_posthog_anonymous, 'user_login_failed', reason: 'x')

        expect(OXPosthog).to have_received(:log_anonymous).with(
          'anon-123', 'user_login_failed', { '$session_id': session_id, reason: 'x' }
        )
      end

      it 'sends no session id without consent but keeps the distinct id' do
        request.cookies['cookieyes-consent'] = 'analytics:no'

        controller.send(:log_posthog_anonymous, 'user_login_failed')

        expect(OXPosthog).to have_received(:log_anonymous).with('anon-123', 'user_login_failed', {})
      end

      it 'sends no session id for an expired session' do
        set_posthog_cookie('distinct_id' => 'anon-123', '$sesid' => [now_ms - 1.hour.in_milliseconds, session_id, now_ms - 2.hours.in_milliseconds])

        controller.send(:log_posthog_anonymous, 'user_login_failed')

        expect(logged_anonymous_props).to eq({})
      end

      it 'does not raise on a malformed cookie' do
        set_posthog_cookie('null')

        expect { controller.send(:log_posthog_anonymous, 'user_login_failed') }.not_to raise_error
        expect(OXPosthog).to have_received(:log_anonymous).with(nil, 'user_login_failed', {})
      end
    end
  end
end
