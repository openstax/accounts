require 'rails_helper'

RSpec.describe OXPosthog, type: :lib do
  include ActiveSupport::Testing::TimeHelpers

  let(:posthog_client) { instance_double(PostHog::Client) }

  let(:school) do
    FactoryBot.create(:school,
      name: 'Test University',
      city: 'Houston',
      state: 'TX',
      country: 'United States',
      type: 'College/University (4)',
      location: 'Domestic',
      has_assignable_contacts: true,
      assignable_integrated: true,
    )
  end

  let(:user) do
    FactoryBot.create(:user,
      state: User::ACTIVATED,
      role: :instructor,
      faculty_status: 'confirmed_faculty',
      school: school,
      adopter_status: 'current_adopter',
      using_openstax_how: :as_primary,
      school_type: :college,
      school_location: :domestic_school,
      is_profile_complete: true,
      is_sheerid_verified: true,
      which_books: 'Biology',
      how_many_students: '100-200',
      title_1_school: false,
      country_code: 'US',
      receive_newsletter: true,
      is_administrator: false,
      is_newflow: true,
      salesforce_contact_id: 'sf_contact_123',
      salesforce_lead_id: 'sf_lead_456',
    )
  end

  before do
    allow(Rails.env).to receive(:test?).and_return(false)
    allow(described_class).to receive(:posthog).and_return(posthog_client)
    allow(posthog_client).to receive(:capture)
    allow(posthog_client).to receive(:group_identify)
    described_class::IDENTIFIED_SCHOOLS.clear
  end

  describe '.log' do
    let(:non_student_keys) do
      %i[email name role faculty_status school salesforce_school_id recent_authentication_provider
         authentication_method_count salesforce_contact_id salesforce_lead_id adopter_status
         using_openstax_how account_state school_type school_location is_profile_complete
         is_sheerid_verified which_books how_many_students title_1_school country_code
         receive_newsletter is_administrator has_external_id]
    end

    def captured_set
      attrs = nil
      expect(posthog_client).to have_received(:capture) { |a| attrs = a }
      attrs[:properties][:'$set']
    end

    def sql_count(table)
      count = 0
      callback = ->(*, payload) { count += 1 if payload[:sql] =~ /\ASELECT.*FROM "#{table}"/ }
      ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { yield }
      count
    end

    it 'sends the full person property set for a non-student' do
      described_class.log(user, 'signed_up')

      expect(captured_set.keys).to match_array(non_student_keys)
    end

    it 'sends the same set minus the four identifying keys for a student' do
      user.update!(role: :student)
      described_class.log(user, 'signed_up')

      expect(captured_set.keys).to match_array(non_student_keys - %i[email name salesforce_contact_id salesforce_lead_id])
    end

    it 'does not look up email addresses for a student' do
      user.update!(role: :student)
      expect(user).not_to receive(:best_email_address_for_salesforce)

      described_class.log(user, 'signed_up')
    end

    it 'reads authentications once and reports the newest provider and the count' do
      FactoryBot.create(:authentication, user: user, provider: 'google')
      FactoryBot.create(:authentication, user: user, provider: 'facebook')
      user.reload

      queries = sql_count('authentications') { described_class.log(user, 'signed_up') }

      expect(queries).to eq 1
      expect(captured_set).to include(recent_authentication_provider: 'facebook', authentication_method_count: 2)
    end

    it 'checks for an external id once' do
      expect(user).to receive(:has_external_id?).once.and_return(true)

      described_class.log(user, 'signed_up')
    end

    context '$release_id' do
      def event_properties
        attrs = nil
        expect(posthog_client).to have_received(:capture) { |a| attrs = a }
        attrs[:properties]
      end

      it 'is sent when a release version is set' do
        allow(Rails.application.secrets).to receive(:release_version).and_return('2026.12.1')
        described_class.log(user, 'signed_up')

        expect(event_properties).to include('$release_id': '2026.12.1')
      end

      it 'is left out when no release version is set' do
        allow(Rails.application.secrets).to receive(:release_version).and_return(nil)
        described_class.log(user, 'signed_up')

        expect(event_properties).not_to have_key(:'$release_id')
      end

      it 'can be overridden by extra_props' do
        allow(Rails.application.secrets).to receive(:release_version).and_return('2026.12.1')
        described_class.log(user, 'signed_up', '$release_id': 'explicit')

        expect(event_properties).to include('$release_id': 'explicit')
      end
    end

    it 'captures an event with all $set person properties' do
      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          distinct_id: user.uuid,
          event: 'signed_up',
          properties: hash_including(
            '$set': hash_including(
              email: user.best_email_address_for_salesforce,
              name: user.full_name,
              role: 'instructor',
              faculty_status: 'confirmed_faculty',
              school: school.id,
              salesforce_school_id: school.salesforce_id,
              salesforce_contact_id: 'sf_contact_123',
              salesforce_lead_id: 'sf_lead_456',
              adopter_status: 'current_adopter',
              using_openstax_how: 'as_primary',
              account_state: User::ACTIVATED,
              school_type: 'college',
              school_location: 'domestic_school',
              is_profile_complete: true,
              is_sheerid_verified: true,
              which_books: 'Biology',
              how_many_students: '100-200',
              title_1_school: false,
              country_code: 'US',
              receive_newsletter: true,
              is_administrator: user.is_administrator,
              has_external_id: false,
            )
          )
        )
      )
    end

    it 'disables server-side GeoIP so datacenter geo never overwrites person geo' do
      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          properties: hash_including('$geoip_disable': true)
        )
      )
    end

    it 'includes $set_once with timestamps and signup_flow' do
      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          properties: hash_including(
            '$set_once': hash_including(
              uuid: user.uuid,
              created_at: user.created_at.iso8601,
              signup_flow: 'newflow',
            )
          )
        )
      )
    end

    it 'sets signup_flow to legacy when is_newflow is false' do
      user.update!(is_newflow: false)
      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          properties: hash_including(
            '$set_once': hash_including(signup_flow: 'legacy')
          )
        )
      )
    end

    it 'includes activated_at in $set_once when present' do
      user.update!(activated_at: Time.zone.parse('2025-06-15T12:00:00Z'))
      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          properties: hash_including(
            '$set_once': hash_including(activated_at: user.activated_at.iso8601)
          )
        )
      )
    end

    it 'merges extra_props into the event properties' do
      described_class.log(user, 'signed_up', source: 'educator_flow')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          properties: hash_including(source: 'educator_flow')
        )
      )
    end

    it 'includes school group association when user has a school' do
      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(groups: { school: school.id.to_s })
      )
    end

    it 'calls identify_school when user has a school' do
      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:group_identify).with(
        hash_including(
          group_type: 'school',
          group_key: school.id.to_s,
        )
      )
    end

    context 'when user has no school' do
      before { user.update!(school: nil) }

      it 'does not include groups in the capture' do
        described_class.log(user, 'signed_up')

        expect(posthog_client).to have_received(:capture).with(
          hash_excluding(:groups)
        )
      end

      it 'does not call identify_school' do
        described_class.log(user, 'signed_up')

        expect(posthog_client).not_to have_received(:group_identify)
      end
    end

    it 'uses best_email_address_for_salesforce for email' do
      email = FactoryBot.create(:email_address, user: user, verified: true)
      user.reload

      described_class.log(user, 'signed_up')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          properties: hash_including(
            '$set': hash_including(email: user.best_email_address_for_salesforce)
          )
        )
      )
    end

    context 'client_app fallback for Assignable users' do
      it 'defaults client_app to Assignable when the user has an external id' do
        FactoryBot.create(:external_id, user: user)

        described_class.log(user, 'signed_up')

        expect(posthog_client).to have_received(:capture).with(
          hash_including(properties: hash_including(client_app: 'Assignable'))
        )
      end

      it 'does not override an explicitly passed client_app' do
        FactoryBot.create(:external_id, user: user)

        described_class.log(user, 'signed_up', client_app: 'OpenStax Tutor')

        expect(posthog_client).to have_received(:capture).with(
          hash_including(properties: hash_including(client_app: 'OpenStax Tutor'))
        )
      end

      it 'sends no client_app when none is known' do
        described_class.log(user, 'signed_up')

        expect(posthog_client).to have_received(:capture) do |attrs|
          expect(attrs[:properties]).not_to have_key(:client_app)
        end
      end
    end

    context 'when the user is a student' do
      before { user.update!(role: :student) }

      let(:captured) do
        described_class.log(user, 'signed_up')
        attrs = nil
        expect(posthog_client).to have_received(:capture) { |a| attrs = a }
        attrs
      end

      it 'omits name, email and person-level Salesforce ids' do
        expect(captured[:properties][:'$set'].keys).not_to include(
          :email, :name, :salesforce_contact_id, :salesforce_lead_id
        )
      end

      it 'keeps the event, distinct_id and non-identifying properties' do
        expect(captured).to include(distinct_id: user.uuid, event: 'signed_up')
        expect(captured[:properties][:'$set']).to include(
          role: 'student',
          account_state: User::ACTIVATED,
          school_type: 'college',
          school_location: 'domestic_school',
        )
        expect(captured[:properties][:'$set_once']).to include(uuid: user.uuid, signup_flow: 'newflow')
      end

      it 'keeps the school, its group and its identify' do
        expect(captured[:properties][:'$set']).to include(school: user.school.id, salesforce_school_id: user.school.salesforce_id)
        expect(captured[:groups]).to eq(school: user.school.id.to_s)
        expect(posthog_client).to have_received(:group_identify)
      end
    end

    context 'session id' do
      it 'passes a $session_id from extra_props through to the event' do
        described_class.log(user, 'signed_up', '$session_id': 'abc')

        expect(posthog_client).to have_received(:capture).with(
          hash_including(properties: hash_including('$session_id': 'abc'))
        )
      end

      it 'sends none when the caller has no browser request' do
        described_class.log(user, 'signed_up')

        expect(posthog_client).to have_received(:capture) do |attrs|
          expect(attrs[:properties]).not_to have_key(:'$session_id')
        end
      end
    end

    context 'guard clauses' do
      it 'returns early for nil user' do
        described_class.log(nil, 'signed_up')

        expect(posthog_client).not_to have_received(:capture)
      end

      it 'returns early for anonymous user' do
        anon = AnonymousUser.instance
        described_class.log(anon, 'signed_up')

        expect(posthog_client).not_to have_received(:capture)
      end
    end

    context 'error handling' do
      it 'captures exceptions with Sentry when capture raises' do
        error = RuntimeError.new('PostHog connection failed')
        allow(posthog_client).to receive(:capture).and_raise(error)

        expect(Sentry).to receive(:capture_exception).with(error)

        described_class.log(user, 'signed_up')
      end
    end
  end

  describe '.log_anonymous' do
    it 'captures the event against the given distinct_id without person processing' do
      described_class.log_anonymous('anon-123', 'user_login_failed')

      expect(posthog_client).to have_received(:capture).with(
        distinct_id: 'anon-123',
        event: 'user_login_failed',
        properties: { '$process_person_profile': false, '$geoip_disable': true }
      )
    end

    it 'merges extra_props into the event properties' do
      described_class.log_anonymous('anon-123', 'user_login_failed', reason: 'cannot_find_user')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(
          properties: hash_including(reason: 'cannot_find_user', '$process_person_profile': false)
        )
      )
    end

    it 'passes a $session_id from extra_props through to the event' do
      described_class.log_anonymous('anon-123', 'user_login_failed', '$session_id': 'abc')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(properties: hash_including('$session_id': 'abc', '$process_person_profile': false))
      )
    end

    it 'does not send $set or $set_once (there is no person to resolve)' do
      described_class.log_anonymous('anon-123', 'user_login_failed')

      expect(posthog_client).to have_received(:capture) do |attrs|
        expect(attrs[:properties]).not_to have_key(:'$set')
        expect(attrs[:properties]).not_to have_key(:'$set_once')
      end
    end

    context 'guard clauses' do
      it 'returns early for a blank distinct_id' do
        described_class.log_anonymous(nil, 'user_login_failed')
        described_class.log_anonymous('', 'user_login_failed')

        expect(posthog_client).not_to have_received(:capture)
      end
    end

    context 'error handling' do
      it 'captures exceptions with Sentry when capture raises' do
        error = RuntimeError.new('PostHog connection failed')
        allow(posthog_client).to receive(:capture).and_raise(error)

        expect(Sentry).to receive(:capture_exception).with(error)

        described_class.log_anonymous('anon-123', 'user_login_failed')
      end
    end
  end

  describe '.log_anonymous $release_id' do
    it 'is sent when a release version is set' do
      allow(Rails.application.secrets).to receive(:release_version).and_return('2026.12.1')
      described_class.log_anonymous('anon-123', 'ev')

      expect(posthog_client).to have_received(:capture).with(
        hash_including(properties: hash_including('$release_id': '2026.12.1'))
      )
    end

    it 'is left out when no release version is set' do
      allow(Rails.application.secrets).to receive(:release_version).and_return(nil)
      described_class.log_anonymous('anon-123', 'ev')

      expect(posthog_client).to have_received(:capture) do |attrs|
        expect(attrs[:properties]).not_to have_key(:'$release_id')
      end
    end
  end

  describe '.shutdown' do
    after { described_class.instance_variable_set(:@posthog, nil) }

    it 'flushes the client this process created, waiting at most 3 seconds' do
      described_class.instance_variable_set(:@posthog, posthog_client)
      allow(posthog_client).to receive(:shutdown).and_return(true)

      expect(described_class.shutdown).to be true
      expect(posthog_client).to have_received(:shutdown).with(timeout: 3)
    end

    it 'does not create a client just to shut it down' do
      described_class.instance_variable_set(:@posthog, nil)
      expect(PostHog::Client).not_to receive(:new)

      expect(described_class.shutdown).to be_nil
    end

    it 'does not raise when the shutdown fails' do
      described_class.instance_variable_set(:@posthog, posthog_client)
      allow(posthog_client).to receive(:shutdown).and_raise(RuntimeError, 'boom')

      expect(described_class.shutdown).to be false
    end
  end

  describe '.identify_school' do
    it 'sends the group_identify once for unchanged properties' do
      2.times { described_class.identify_school(school) }

      expect(posthog_client).to have_received(:group_identify).once
    end

    it 'sends again after 24 hours' do
      described_class.identify_school(school)
      travel_to(25.hours.from_now) { described_class.identify_school(school) }

      expect(posthog_client).to have_received(:group_identify).twice
    end

    it 'does not send again within 24 hours' do
      described_class.identify_school(school)
      travel_to(23.hours.from_now) { described_class.identify_school(school) }

      expect(posthog_client).to have_received(:group_identify).once
    end

    it 'sends again when a property changed' do
      described_class.identify_school(school)
      school.update!(name: 'Renamed University')
      described_class.identify_school(school)

      expect(posthog_client).to have_received(:group_identify).twice
    end

    it 'sends again if the first send failed' do
      allow(posthog_client).to receive(:group_identify).and_raise(RuntimeError, 'boom').once
      allow(Sentry).to receive(:capture_exception)
      described_class.identify_school(school)
      allow(posthog_client).to receive(:group_identify)
      described_class.identify_school(school)

      expect(posthog_client).to have_received(:group_identify).twice
    end

    it 'clears the cache once it passes the size cap' do
      stub_const('OXPosthog::SCHOOL_IDENTIFY_CACHE_LIMIT', 1)
      other = FactoryBot.create(:school)
      third = FactoryBot.create(:school)
      [school, other, third].each { |sc| described_class.identify_school(sc) }

      expect(described_class::IDENTIFIED_SCHOOLS.size).to be <= 2
    end

    it 'sends all school properties via group_identify' do
      described_class.identify_school(school)

      expect(posthog_client).to have_received(:group_identify).with(
        group_type: 'school',
        group_key: school.id.to_s,
        properties: {
          name: 'Test University',
          salesforce_id: school.salesforce_id,
          city: 'Houston',
          state: 'TX',
          country: 'United States',
          type: 'College/University (4)',
          location: 'Domestic',
          has_assignable_contacts: true,
          assignable_integrated: true,
          assignable_integration_possible: false,
        }
      )
    end

    it 'returns early for nil school' do
      described_class.identify_school(nil)

      expect(posthog_client).not_to have_received(:group_identify)
    end

    it 'captures exceptions with Sentry when group_identify raises' do
      error = RuntimeError.new('PostHog group_identify failed')
      allow(posthog_client).to receive(:group_identify).and_raise(error)

      expect(Sentry).to receive(:capture_exception).with(error)

      described_class.identify_school(school)
    end
  end

  describe 'with the real PostHog client' do
    let(:session_id) { '0190a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b' }
    let(:errors) { [] }
    let(:real_client) do
      PostHog::Client.new(
        api_key: 'phc_test_key',
        host: 'https://us.i.posthog.com',
        sync_mode: true,
        on_error: proc { |status, msg| errors << [status, msg] },
      )
    end
    let(:sent_events) { [] }

    before do
      allow(described_class).to receive(:posthog).and_return(real_client)
      allow_any_instance_of(PostHog::Transport).to receive(:send_request) do |_transport, _api_key, batch|
        sent_events.concat(JSON.parse(JSON.generate(batch: batch))['batch'])
        [200, '{}']
      end
    end

    after { real_client.shutdown }

    it 'delivers a user event with $session_id, groups and $set' do
      described_class.log(user, 'signed_up', '$session_id': session_id)

      event = sent_events.find { |e| e['event'] == 'signed_up' }
      expect(errors).to be_empty
      expect(event['distinct_id']).to eq(user.uuid)
      expect(event['properties']).to include('$session_id' => session_id, '$geoip_disable' => true, '$groups' => { 'school' => school.id.to_s })
      expect(event['properties']['$set']).to include('role' => 'instructor')
      expect(sent_events.map { |e| e['event'] }).to include('$groupidentify')
    end

    it 'delivers an anonymous event with $session_id and no person processing' do
      described_class.log_anonymous('anon-123', 'user_login_failed', '$session_id': session_id)

      event = sent_events.find { |e| e['event'] == 'user_login_failed' }
      expect(errors).to be_empty
      expect(event['distinct_id']).to eq('anon-123')
      expect(event['properties']).to include('$session_id' => session_id, '$process_person_profile' => false)
    end

    it 'builds the memoized client with the options the app passes' do
      allow(described_class).to receive(:posthog).and_call_original
      allow(Rails.env).to receive(:test?).and_return(true)
      described_class.instance_variable_set(:@posthog, nil)

      client = described_class.posthog
      expect(client.capture(distinct_id: 'x', event: 'e', properties: { '$session_id': session_id })).to be(true)
      expect(client.queued_messages).to eq(1)
    ensure
      described_class.instance_variable_set(:@posthog, nil)
    end
  end
end
