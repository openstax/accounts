require 'rails_helper'

describe UpdateUserContactInfo, type: :routine do
  include ActiveSupport::Testing::TimeHelpers

  let!(:school) { FactoryBot.create :school, salesforce_id: 'SF_SCHOOL_001' }

  describe 'a school change waiting for review' do
    let(:requested) { FactoryBot.create :school, salesforce_id: 'SF_SCHOOL_002', name: 'Rice University' }
    let!(:user) do
      FactoryBot.create :user, role: :instructor, uuid: 'test-uuid-school', school: school,
                               self_reported_school: requested.name, requested_school: requested,
                               school_change_requested_at: 1.hour.ago,
                               school_change_pushed_at: 30.minutes.ago
    end

    before { stub_sentry }

    def sync_contact(flag, school_id: 'SF_SCHOOL_001', school_name: 'Houston City College')
      stub_salesforce_contacts(
        [create_sf_contact(uuid: user.uuid, faculty_verified: nil, school_id: school_id,
                           school_name: school_name, school_change_requested: flag)]
      )
      described_class.call
      user.reload
    end

    it 'keeps waiting while Salesforce holds the request' do
      sync_contact('Rice University (001A000000AbCdEFGH)')

      expect(user).to be_school_change_pending
      expect(user.school).to eq school
      expect(user.self_reported_school).to eq 'Rice University'
    end

    it 'puts the profile back on the school on file when the change is declined' do
      sync_contact(nil)

      expect(user).not_to be_school_change_pending
      expect(user.requested_school).to be_nil
      expect(user.school_change_pushed_at).to be_nil
      expect(user.self_reported_school).to eq 'Houston City College'
    end

    it 'keeps what the user typed when the Contact is on the placeholder school' do
      sync_contact(nil, school_name: School::PLACEHOLDER_NAME)

      expect(user).not_to be_school_change_pending
      expect(user.self_reported_school).to eq 'Rice University'
    end

    it 'waits for a request the push has not delivered' do
      user.update!(school_change_pushed_at: nil)
      sync_contact(nil)

      expect(user).to be_school_change_pending
      expect(user.self_reported_school).to eq 'Rice University'
    end

    it 'ignores a Contact read before the push landed' do
      user.update!(school_change_pushed_at: 1.minute.from_now)
      sync_contact(nil)

      expect(user).to be_school_change_pending
    end

    it 'is finished when the Contact moves to the requested school' do
      sync_contact(nil, school_id: 'SF_SCHOOL_002', school_name: 'Rice University')

      expect(user).not_to be_school_change_pending
      expect(user.school).to eq requested
      expect(user.self_reported_school).to eq 'Rice University'
    end

    it 'is finished when staff move the Contact to some other school' do
      other = FactoryBot.create :school, salesforce_id: 'SF_SCHOOL_003'
      sync_contact('Rice University', school_id: 'SF_SCHOOL_003', school_name: other.name)

      expect(user).not_to be_school_change_pending
      expect(user.school).to eq other
      expect(user.self_reported_school).to eq other.name
    end

    it 'is finished when the user was already linked to the requested school' do
      user.update!(school: requested)
      sync_contact('Rice University', school_id: 'SF_SCHOOL_002', school_name: 'Rice University')

      expect(user).not_to be_school_change_pending
    end

    it 'keeps a newer request that replaced the one the sync loaded' do
      stale = User.find(user.id)
      User.find(user.id).update!(self_reported_school: 'Typed second answer', requested_school: nil,
                                 school_change_requested_at: Time.current.floor(6),
                                 school_change_pushed_at: nil)
      routine = described_class.new
      routine.instance_variable_set(:@fetched_at, Time.current)
      contact = create_sf_contact(uuid: user.uuid, faculty_verified: nil, school_change_requested: nil)

      routine.send(:process_user, stale, contact, { 'SF_SCHOOL_001' => school }, Hash.new(0))
      user.reload

      expect(user).to be_school_change_pending
      expect(user.self_reported_school).to eq 'Typed second answer'
    end

    it 'leaves the answer of someone who never asked' do
      user.update!(self_reported_school: 'My own words', requested_school: nil,
                   school_change_requested_at: nil, school_change_pushed_at: nil)
      sync_contact(nil)

      expect(user.self_reported_school).to eq 'My own words'
      expect(user).not_to be_school_change_pending
    end
  end

  # The ladder (FacultyStatusLadder, via User#advance_faculty_status!) is the
  # single source of truth for what this routine is allowed to apply: any
  # rank increase, and -- because this routine always passes source:
  # :salesforce -- a flip between the two terminal states (confirmed_faculty
  # <-> rejected_faculty). Every rank decrease is refused, even ones the old
  # NO_DOWNGRADE_STATUSES table used to allow (e.g. confirmed_faculty ->
  # rejected_by_sheerid): a lower value arriving from Salesforce is read as a
  # stale Lead/Contact, not a real outcome.
  describe 'faculty status transitions via the ladder' do
    before { stub_sentry }

    context 'when user has confirmed_faculty status' do
      let!(:user) { FactoryBot.create :user, faculty_status: :confirmed_faculty, uuid: 'test-uuid-001' }

      it 'refuses a downgrade to pending_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'pending_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'refuses a downgrade to incomplete_signup' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'incomplete_signup')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'refuses a downgrade to no_faculty_info' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'no_faculty_info')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'refuses a downgrade when faculty_verified is nil' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: nil)
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'refuses a downgrade to rejected_by_sheerid, a lower-ranked SheerID state' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'rejected_by_sheerid')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'allows the CX flip to rejected_faculty (same terminal rank, from Salesforce)' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'rejected_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('rejected_faculty')
      end

      it 'preserves confirmed_faculty when already confirmed in Salesforce' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end
    end

    context 'when user has pending_faculty status' do
      let!(:user) { FactoryBot.create :user, faculty_status: :pending_faculty, uuid: 'test-uuid-002' }

      it 'refuses a downgrade to incomplete_signup' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'incomplete_signup')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('pending_faculty')
      end

      it 'refuses a downgrade to no_faculty_info' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'no_faculty_info')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('pending_faculty')
      end

      it 'refuses a downgrade when faculty_verified is nil' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: nil)
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('pending_faculty')
      end

      it 'allows an upgrade to confirmed_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'allows an upgrade to rejected_faculty (higher rank)' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'rejected_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('rejected_faculty')
      end

      it 'refuses a downgrade to rejected_by_sheerid (lower rank)' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'rejected_by_sheerid')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('pending_faculty')
      end
    end

    context 'when user has rejected_faculty status' do
      let!(:user) { FactoryBot.create :user, faculty_status: :rejected_faculty, uuid: 'test-uuid-003' }

      it 'allows the CX flip to confirmed_faculty (same terminal rank, from Salesforce)' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'refuses a downgrade to pending_faculty (lower rank than a terminal status)' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'pending_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('rejected_faculty')
      end

      it 'refuses a downgrade to incomplete_signup' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'incomplete_signup')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('rejected_faculty')
      end

      it 'refuses a downgrade to no_faculty_info' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'no_faculty_info')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('rejected_faculty')
      end

      it 'refuses a downgrade when faculty_verified is nil' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: nil)
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('rejected_faculty')
      end
    end

    context 'when user has rejected_by_sheerid status' do
      let!(:user) { FactoryBot.create :user, faculty_status: :rejected_by_sheerid, uuid: 'test-uuid-004' }

      it 'allows an upgrade to confirmed_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'allows an upgrade to pending_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'pending_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('pending_faculty')
      end
    end

    context 'when user has incomplete_signup status' do
      let!(:user) { FactoryBot.create :user, faculty_status: :incomplete_signup, uuid: 'test-uuid-005' }

      it 'allows an upgrade to confirmed_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'allows an upgrade to pending_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'pending_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('pending_faculty')
      end

      it 'refuses a downgrade to no_faculty_info (lower rank)' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'no_faculty_info')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('incomplete_signup')
      end
    end

    context 'when user has no_faculty_info status' do
      let!(:user) { FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'test-uuid-006' }

      it 'allows an upgrade to confirmed_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('confirmed_faculty')
      end

      it 'allows an upgrade to pending_faculty' do
        sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'pending_faculty')
        stub_salesforce_contacts([sf_contact])

        described_class.call

        expect(user.reload.faculty_status).to eq('pending_faculty')
      end
    end
  end

  describe 'SecurityLog creation for faculty status changes' do
    before { stub_sentry }
    let!(:user) { FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'test-uuid-007', salesforce_contact_id: 'SF_CONTACT_001' }

    it 'creates the ladder log and the sync-specific log when faculty status changes' do
      sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
      stub_salesforce_contacts([sf_contact])

      expect {
        described_class.call
      }.to change { SecurityLog.count }.by(2)

      advanced_log = SecurityLog.find_by(event_type: 'faculty_status_advanced')
      expect(advanced_log.event_data['from']).to eq('no_faculty_info')
      expect(advanced_log.event_data['to']).to eq('confirmed_faculty')
      expect(advanced_log.event_data['source']).to eq('salesforce')

      synced_log = SecurityLog.find_by(event_type: 'salesforce_updated_faculty_status')
      expect(synced_log.event_data['old_status']).to eq('no_faculty_info')
      expect(synced_log.event_data['new_status']).to eq('confirmed_faculty')
    end

    it 'creates only the ladder refusal log when a downgrade is refused' do
      user.update!(faculty_status: :confirmed_faculty)
      sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'pending_faculty')
      stub_salesforce_contacts([sf_contact])

      expect {
        described_class.call
      }.to change { SecurityLog.count }.by(1)

      log = SecurityLog.last
      expect(log.event_type).to eq('faculty_status_downgrade_refused')
      expect(log.event_data['from']).to eq('confirmed_faculty')
      expect(log.event_data['to']).to eq('pending_faculty')

      expect(user.reload.faculty_status).to eq('confirmed_faculty')
    end

    it 'creates no SecurityLog when faculty status is already correct (no-op)' do
      user.update!(faculty_status: :confirmed_faculty)
      sf_contact = create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')
      stub_salesforce_contacts([sf_contact])

      expect {
        described_class.call
      }.not_to change { SecurityLog.count }
    end
  end

  describe 'a school the half-hourly sync has not cached yet' do
    before { stub_sentry }
    let!(:user) { FactoryBot.create :user, uuid: 'test-uuid-new-school', school: school }

    def sync_onto_new_school
      stub_salesforce_contacts(
        [create_sf_contact(uuid: user.uuid, faculty_verified: nil,
                           school_id: 'SF_SCHOOL_NEW', school_name: 'New Generation Academy')]
      )
      described_class.call
      user.reload
    end

    it 'caches it from the Contact and links the user in the same run' do
      sync_onto_new_school

      expect(user.school).to have_attributes(
        salesforce_id: 'SF_SCHOOL_NEW', name: 'New Generation Academy', location: 'Domestic'
      )
      expect(Sentry).not_to have_received(:capture_message)
    end

    it 'keeps the run going and the old school linked when caching fails' do
      allow(UpdateSchoolSalesforceInfo).to receive(:cache_schools) do
        School.connection.execute('SELECT 1 / 0')
      end

      sync_onto_new_school

      expect(user.school).to eq(school)
      expect(Sentry).to have_received(:capture_exception)
      expect(Sentry).to have_received(:capture_message).with(/not cached yet SF_SCHOOL_NEW/)
    end
  end

  describe 'the faculty status PostHog event' do
    before { stub_sentry }
    let!(:user) { FactoryBot.create :user, faculty_status: :pending_faculty, uuid: 'test-uuid-posthog' }

    it 'sees every attribute of the school the sync linked' do
      school_names = []
      allow(OXPosthog).to receive(:log) do |logged_user, event, *|
        school_names << logged_user.school.name if event == 'educator_faculty_status_changed'
      end
      stub_salesforce_contacts([create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty')])

      described_class.call

      expect(school_names).to eq([school.name])
    end
  end

  describe 'unknown faculty_verified value handling' do
    before { stub_sentry }
    let!(:user) { FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'test-uuid-008' }
    let!(:other_user) do
      FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'test-uuid-009'
    end

    it 'skips the bad contact, reports it, and keeps updating the rest of the batch' do
      bad_contact = create_sf_contact(
        uuid: user.uuid, faculty_verified: 'unknown_status', contact_id: 'SF_CONTACT_BAD'
      )
      good_contact = create_sf_contact(
        uuid: other_user.uuid, faculty_verified: 'confirmed_faculty', contact_id: 'SF_CONTACT_GOOD'
      )
      stub_salesforce_contacts([bad_contact, good_contact])

      expect(Sentry).to receive(:capture_exception).with(
        instance_of(UpdateUserContactInfo::UnknownFacultyVerifiedError),
        extra: { user_id: user.id, salesforce_contact_id: 'SF_CONTACT_BAD' }
      )

      expect { described_class.call }.not_to raise_error

      expect(user.reload.faculty_status).to eq('no_faculty_info')
      expect(other_user.reload.faculty_status).to eq('confirmed_faculty')
    end
  end

  describe 'per-record error isolation' do
    before { stub_sentry }
    let!(:bad_user) { FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'test-uuid-010' }
    let!(:good_user) do
      FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'test-uuid-011'
    end

    it "doesn't let a RecordInvalid on one user stop the rest of the batch" do
      bad_contact = create_sf_contact(
        uuid: bad_user.uuid, faculty_verified: 'confirmed_faculty', contact_id: 'SF_CONTACT_INVALID'
      )
      good_contact = create_sf_contact(
        uuid: good_user.uuid, faculty_verified: 'confirmed_faculty', contact_id: 'SF_CONTACT_VALID'
      )
      stub_salesforce_contacts([bad_contact, good_contact])

      original_save = User.instance_method(:save!)
      allow_any_instance_of(User).to receive(:save!) do |instance|
        raise ActiveRecord::RecordInvalid, instance if instance.uuid == bad_user.uuid

        original_save.bind(instance).call
      end

      expect(Sentry).to receive(:capture_exception).with(
        instance_of(ActiveRecord::RecordInvalid),
        extra: { user_id: bad_user.id, salesforce_contact_id: 'SF_CONTACT_INVALID' }
      )

      expect { described_class.call }.not_to raise_error

      expect(bad_user.reload.faculty_status).to eq('no_faculty_info')
      expect(good_user.reload.faculty_status).to eq('confirmed_faculty')
      expect(SecurityLog.where(user: bad_user)).to be_empty
      expect(SecurityLog.where(user: good_user)).not_to be_empty
    end
  end

  describe '#window_start' do
    it 'falls back to midnight UTC, number_of_days_contacts_modified days ago, when there is no watermark' do
      Settings::Db.store.number_of_days_contacts_modified = 3
      Settings::Salesforce.contacts_synced_through = nil

      travel_to(Time.utc(2026, 9, 25, 15, 30, 0)) do
        expect(described_class.new.window_start).to eq(Time.utc(2026, 9, 22, 0, 0, 0))
      end
    end

    it 'uses the watermark minus the 15 minute overlap when a watermark is set' do
      watermark = Time.utc(2026, 9, 20, 12, 0, 0)
      Settings::Salesforce.contacts_synced_through = watermark

      expect(described_class.new.window_start).to eq(watermark - 15.minutes)
    end
  end

  describe '#contact_batch_query' do
    it 'builds the LastModifiedDate filter, ordering and limit, without an Id cursor' do
      since = Time.utc(2026, 9, 24, 0, 0, 0)

      soql = described_class.new.contact_batch_query(since: since).to_s

      expect(soql).to include('LastModifiedDate >= 2026-09-24T00:00:00Z')
      expect(soql).to include('ORDER BY Id')
      expect(soql).to include('LIMIT 2000')
      expect(soql).not_to include('Id >')
    end

    it 'adds an Id cursor when after_id is given' do
      since = Time.utc(2026, 9, 24, 0, 0, 0)

      soql = described_class.new.contact_batch_query(since: since, after_id: 'CONTACT123').to_s

      expect(soql).to include("Id > 'CONTACT123'")
    end
  end

  describe 'watermark on a successful run' do
    before { stub_sentry }

    it 'sets contacts_synced_through to the run start time, not the run end time' do
      run_started_at = nil

      allow_any_instance_of(described_class).to receive(:salesforce_contact_batch) do
        run_started_at ||= Time.current
        travel 5.minutes
        []
      end

      described_class.call

      expect(Settings::Salesforce.contacts_synced_through).to be_within(1.second).of(run_started_at)
    end
  end

  describe 'a failed run' do
    it 'propagates the error, leaves the watermark unchanged, and reports :error to the check-in' do
      original_watermark = Time.utc(2026, 9, 20, 0, 0, 0)
      Settings::Salesforce.contacts_synced_through = original_watermark

      allow(Sentry).to receive(:capture_check_in).and_return('the-check-in-id')
      allow(Sentry).to receive(:capture_message)
      allow_any_instance_of(described_class).to(
        receive(:salesforce_contact_batch).and_raise(StandardError, 'salesforce is down')
      )

      expect { described_class.call }.to raise_error(StandardError, 'salesforce is down')

      expect(Sentry).to have_received(:capture_check_in).with(
        UpdateUserContactInfo::CHECK_IN_SLUG, :error, check_in_id: 'the-check-in-id'
      )
      expect(Settings::Salesforce.contacts_synced_through).to eq(original_watermark)
    end
  end

  describe 'the Sentry cron monitor schedule' do
    it 'sends a monitor_config matching the cron:5-minutes schedule on in_progress' do
      allow(Sentry).to receive(:capture_check_in).and_return('check_in_id')
      allow(Sentry).to receive(:capture_message)
      stub_salesforce_contacts([])

      described_class.call

      expect(Sentry).to have_received(:capture_check_in).with(
        UpdateUserContactInfo::CHECK_IN_SLUG,
        :in_progress,
        monitor_config: an_object_having_attributes(
          schedule: an_object_having_attributes(value: '*/5 * * * *')
        )
      )
    end
  end

  describe 'pagination' do
    before { stub_sentry }
    let!(:page_user_one) do
      FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'page-uuid-1'
    end
    let!(:page_user_two) do
      FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'page-uuid-2'
    end
    let!(:page_user_three) do
      FactoryBot.create :user, faculty_status: :no_faculty_info, uuid: 'page-uuid-3'
    end

    it 'requests the next page using the last id as the cursor, then stops on a short page' do
      stub_const('UpdateUserContactInfo::BATCH_SIZE', 2)

      contact1 = create_sf_contact(
        uuid: page_user_one.uuid, faculty_verified: 'confirmed_faculty', contact_id: 'C001'
      )
      contact2 = create_sf_contact(
        uuid: page_user_two.uuid, faculty_verified: 'confirmed_faculty', contact_id: 'C002'
      )
      contact3 = create_sf_contact(
        uuid: page_user_three.uuid, faculty_verified: 'confirmed_faculty', contact_id: 'C003'
      )

      after_ids = []
      allow_any_instance_of(described_class).to(
        receive(:salesforce_contact_batch) { |_instance, **kwargs|
          after_id = kwargs[:after_id]
          after_ids << after_id
          after_id.nil? ? [contact1, contact2] : [contact3]
        }
      )

      described_class.call

      expect(after_ids).to eq([nil, 'C002'])
      expect(page_user_one.reload.faculty_status).to eq('confirmed_faculty')
      expect(page_user_two.reload.faculty_status).to eq('confirmed_faculty')
      expect(page_user_three.reload.faculty_status).to eq('confirmed_faculty')
    end
  end

  describe 'book interest (Subject_Interest__c)' do
    before { stub_sentry }

    def contact_with_interest(user, value)
      create_sf_contact(uuid: user.uuid, faculty_verified: 'confirmed_faculty').tap do |contact|
        contact.subject_interest = value
      end
    end

    it 'stores the normalized value in which_books' do
      user = FactoryBot.create :user, uuid: 'books-001', which_books: nil
      stub_salesforce_contacts([contact_with_interest(user, ' Biology;;College Physics;Biology ')])

      described_class.call

      expect(user.reload.which_books).to eq('Biology;College Physics')
    end

    it 'replaces the old value, since Salesforce is the source' do
      user = FactoryBot.create :user, uuid: 'books-002', which_books: 'Biology;Astronomy'
      stub_salesforce_contacts([contact_with_interest(user, 'Astronomy')])

      described_class.call

      expect(user.reload.which_books).to eq('Astronomy')
    end

    it 'keeps which_books when the Contact has none, so signup answers and the profile nudge survive' do
      user = FactoryBot.create :user, uuid: 'books-003', which_books: 'Biology'
      stub_salesforce_contacts([contact_with_interest(user, nil)])

      described_class.call

      expect(user.reload.which_books).to eq('Biology')
    end

    it 'asks Salesforce for the field' do
      query = described_class.new.contact_batch_query(since: 1.day.ago)

      expect(query.to_s).to include('Subject_Interest__c')
    end
  end
end
