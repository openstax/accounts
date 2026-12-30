require 'rails_helper'

module Newflow
  describe CreateOrUpdateSalesforceLead, type: :routine do
    let!(:school) { FactoryBot.create :school, name: 'Find Me A Home', salesforce_id: 'SF_SCHOOL_HOME' }

    let(:user) do
      User.create do |u|
        u.first_name = "Max"
        u.last_name = "Liebermann"
        u.state = "activated"
        u.faculty_status = "pending_faculty"
        u.self_reported_school = "Test University"
        u.role = "instructor"
        u.school_type = "unknown_school_type"
        u.using_openstax = false
        u.receive_newsletter = false
        u.is_newflow = true
        u.phone_number = "+17133484799"
        u.school_location = "unknown_school_location"
        u.opt_out_of_cookies = false
        u.how_many_students = "35"
        u.which_books = "AP Macro Econ"
        u.who_chooses_books = "instructor"
        u.using_openstax_how = "as_primary"
        u.is_profile_complete = true
      end
    end

    before do
      stub_sentry
      # Stub the school lookup
      allow(OpenStax::Salesforce::Remote::School).to receive(:find_by).with(name: 'Find Me A Home')
        .and_return(OpenStruct.new(id: 'SF_SCHOOL_HOME'))
    end

    describe 'creating a new lead' do
      it 'creates a new lead when none exists' do
        # Stub all the search methods to return nil (no existing lead)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(accounts_uuid: user.uuid).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(email: user.best_email_address_for_salesforce).and_return(nil)

        # Create a mock lead that will be "saved"
        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_123')

        described_class.call(user: user)

        expect(user.salesforce_lead_id).to eq('SF_LEAD_123')
        expect(SecurityLog.where(event_type: :creating_new_salesforce_lead).count).to eq(1)
      end
    end

    describe 'an educator with no school' do
      it 'puts the Find Me A Home account on the lead without saving it onto the user' do
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_NO_SCHOOL')

        described_class.call(user: user)

        expect(mock_lead.school_id).to eq('SF_SCHOOL_HOME')
        expect(mock_lead.account_id).to eq('SF_SCHOOL_HOME')
        expect(user.reload.school_id).to be_nil
      end
    end

    describe 'a student' do
      def push_lead_for(user)
        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_STUDENT')

        described_class.call(user: user)
        mock_lead
      end

      # An incomplete profile means "educator who hasn't finished signup", which a
      # student never is. Recomputing would erase the marker set by SwitchSignupRole.
      it 'keeps the rejected_faculty marker left by a role switch' do
        switched = FactoryBot.create(
          :user, role: User::STUDENT_ROLE, faculty_status: User::REJECTED_FACULTY,
          is_profile_complete: false
        )

        lead = push_lead_for(switched)

        expect(switched.reload.faculty_status).to eq(User::REJECTED_FACULTY)
        expect(lead.role).to eq('Student')
        expect(lead.verification_status).to eq(User::REJECTED_FACULTY)
      end

      it 'is never stamped with a faculty status it did not have' do
        student = FactoryBot.create(
          :user, role: User::STUDENT_ROLE, faculty_status: User::NO_FACULTY_INFO,
          is_profile_complete: false
        )

        lead = push_lead_for(student)

        expect(student.reload.faculty_status).to eq(User::NO_FACULTY_INFO)
        expect(lead.verification_status).to be_nil
      end
    end

    describe 'finding existing leads' do
      let(:existing_lead) do
        lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(lead).to receive(:id).and_return('SF_LEAD_EXISTING')
        allow(lead).to receive(:save).and_return(true)
        lead
      end

      it 'finds and updates existing lead by UUID' do
        # Stub to return existing lead when searched by UUID
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(accounts_uuid: user.uuid).and_return(existing_lead)

        described_class.call(user: user)

        expect(user.salesforce_lead_id).to eq('SF_LEAD_EXISTING')
        expect(SecurityLog.where(event_type: :salesforce_lead_found_by_uuid).count).to eq(1)
        expect(SecurityLog.where(event_type: :creating_new_salesforce_lead).count).to eq(0)
      end

      it 'finds and updates existing lead by email when UUID search fails' do
        # Stub UUID search to return nil, email search to return existing lead
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(accounts_uuid: user.uuid).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(email: user.best_email_address_for_salesforce).and_return(existing_lead)

        described_class.call(user: user)

        expect(user.salesforce_lead_id).to eq('SF_LEAD_EXISTING')
        expect(SecurityLog.where(event_type: :salesforce_lead_found_by_email).count).to eq(1)
        expect(SecurityLog.where(event_type: :creating_new_salesforce_lead).count).to eq(0)
      end

      it 'uses stored lead ID if available' do
        user.salesforce_lead_id = 'SF_LEAD_STORED'
        user.save!

        # Stub to return existing lead when searched by ID
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with('SF_LEAD_STORED').and_return(existing_lead)
        allow(existing_lead).to receive(:id).and_return('SF_LEAD_STORED')

        described_class.call(user: user)

        expect(user.salesforce_lead_id).to eq('SF_LEAD_STORED')
        # Should not search by UUID or email since it found by ID
        expect(SecurityLog.where(event_type: :salesforce_lead_found_by_uuid).count).to eq(0)
        expect(SecurityLog.where(event_type: :salesforce_lead_found_by_email).count).to eq(0)
      end
    end

    describe 'when lead save fails' do
      it 'logs to SecurityLog and Sentry' do
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(accounts_uuid: user.uuid).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(email: user.best_email_address_for_salesforce).and_return(nil)

        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(false)
        allow(mock_lead).to receive(:errors).and_return(double(full_messages: ['Some SF error']))

        described_class.call(user: user)

        expect(SecurityLog.where(event_type: :salesforce_lead_save_failed).count).to eq(1)
        expect(Sentry).to have_received(:capture_message).with(/Salesforce lead save failed for user #{user.id}/)
      end
    end

    describe 'when the school salesforce_id is stale (cross-reference error)' do
      let!(:stale_school) { FactoryBot.create :school, salesforce_id: '0010v0StaleAcct' }
      let(:mock_lead) { OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce) }
      let(:cross_reference_error) do
        double(full_messages: [
          'INSUFFICIENT_ACCESS_ON_CROSS_REFERENCE_ENTITY: ' \
          'insufficient access rights on cross-reference id: 0010v0StaleAcct'
        ])
      end

      before do
        user.update!(school: stale_school)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_RETRY')
        allow(mock_lead).to receive(:errors).and_return(cross_reference_error)
      end

      it 'retries the save with the fallback school so the lead is not lost' do
        save_results = [false, true]
        allow(mock_lead).to receive(:save) { save_results.shift }

        described_class.call(user: user)

        expect(mock_lead.account_id).to eq('SF_SCHOOL_HOME')
        expect(mock_lead.school_id).to eq('SF_SCHOOL_HOME')
        expect(user.reload.salesforce_lead_id).to eq('SF_LEAD_RETRY')
        expect(SecurityLog.where(event_type: :salesforce_lead_save_failed).count).to eq(0)
        expect(Sentry).to have_received(:capture_message).with(
          /Invalid school \(0010v0StaleAcct\) for user \(#{user.id}\); retrying/,
          level: :warning
        )
      end

      it 'still logs the failure when the retry also fails' do
        allow(mock_lead).to receive(:save).and_return(false)

        described_class.call(user: user)

        expect(SecurityLog.where(event_type: :salesforce_lead_save_failed).count).to eq(1)
        expect(Sentry).to have_received(:capture_message).with(
          /Salesforce lead save failed for user #{user.id}/
        )
      end
    end

    describe 'when Salesforce rejects the state' do
      let(:mock_lead) { OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce) }
      let(:state_error) do
        double(full_messages: [
          "FIELD_INTEGRITY_EXCEPTION: There's a problem with this state" \
          "\nRESPONSE: [{\"errorCode\":\"FIELD_INTEGRITY_EXCEPTION\",\"fields\":[\"State\"]}]"
        ])
      end

      before do
        user.update!(school: FactoryBot.create(:school, state: 'TX', country: 'United States'))
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_STATE')
        allow(mock_lead).to receive(:errors).and_return(state_error)
      end

      it 'saves the rest of the lead without it' do
        states = []
        allow(mock_lead).to receive(:save) { states << mock_lead.state; states.length > 1 }

        described_class.call(user: user)

        expect(states).to eq(['Texas', nil])
        expect(mock_lead.country).to eq('United States')
        expect(user.reload.salesforce_lead_id).to eq('SF_LEAD_STATE')
        expect(Sentry).to have_received(:capture_message).once.with(/rejected state "Texas"/, level: :warning)
      end

      it 'reports a failure when the second save fails too' do
        allow(mock_lead).to receive(:save).and_return(false)

        described_class.call(user: user)

        expect(mock_lead).to have_received(:save).twice
        expect(Sentry).to have_received(:capture_message).with(/Salesforce lead save failed/)
      end
    end

    describe 'when user already has a contact' do
      let(:existing_contact) do
        contact = OpenStax::Salesforce::Remote::Contact.new(email: user.best_email_address_for_salesforce)
        allow(contact).to receive(:id).and_return('SF_CONTACT_123')
        allow(contact).to receive(:save).and_return(true)
        contact
      end

      before do
        user.update!(salesforce_contact_id: 'SF_CONTACT_123', expected_start_semester: 'next_semester')
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Contact).to receive(:find).with('SF_CONTACT_123').and_return(existing_contact)
      end

      it 'writes the signup profile to the contact instead of creating a lead' do
        result = described_class.call(user: user)

        expect(result.outputs.lead).to be_nil
        expect(result.outputs.lead_saved).to eq(false)
        expect(result.outputs.contact).to eq(existing_contact)
        expect(existing_contact).to have_received(:save)
        expect(existing_contact.role).to eq('Instructor')
        expect(existing_contact.position).to eq('instructor')
        expect(existing_contact.who_chooses_books).to eq('instructor')
        expect(existing_contact.subject_interest).to eq('AP Macro Econ')
        expect(existing_contact.num_students).to eq('35')
        expect(existing_contact.expected_start_semester).to eq('Next semester')
        expect(existing_contact.adoption_json).to be_nil
        expect(existing_contact.os_accounts_id).to eq(user.id)
        expect(existing_contact.accounts_uuid).to eq(user.uuid)
        expect(existing_contact.newsletter_opt_in).to eq(false)
        expect(SecurityLog.where(event_type: :user_already_has_contact_not_creating_lead).count).to eq(1)
        expect(SecurityLog.where(event_type: :updated_salesforce_contact).count).to eq(1)
        expect(SecurityLog.where(event_type: :creating_new_salesforce_lead).count).to eq(0)
      end

      it 'leaves the CX-owned contact fields alone' do
        described_class.call(user: user)

        expect(existing_contact.faculty_verified).to be_nil
        expect(existing_contact.adoption_status).to be_nil
        expect(existing_contact.first_name).to be_nil
        expect(existing_contact.school_id).to be_nil
      end

      it 'logs when the contact save fails' do
        allow(existing_contact).to receive(:save).and_return(false)
        allow(existing_contact).to receive(:errors).and_return(double(full_messages: ['INVALID_FIELD']))

        described_class.call(user: user)

        expect(SecurityLog.where(event_type: :salesforce_contact_save_failed).count).to eq(1)
        expect(Sentry).to have_received(:capture_message).with(/Salesforce contact save failed for user #{user.id}/)
      end

      it 'raises and creates no lead when the contact lookup fails' do
        allow(OpenStax::Salesforce::Remote::Contact).to receive(:find).and_raise(
          Restforce::ErrorCode::InvalidField.new("INVALID_FIELD: No such column 'External_ID__c'")
        )
        expect(OpenStax::Salesforce::Remote::Lead).not_to receive(:new)

        expect { described_class.call(user: user) }.to raise_error(Restforce::ErrorCode::InvalidField)
        expect(user.reload.salesforce_lead_id).to be_nil
      end

      it 'creates a lead when the contact no longer exists' do
        new_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(new_lead).to receive(:id).and_return('SF_LEAD_NEW')
        allow(new_lead).to receive(:save).and_return(true)
        allow(OpenStax::Salesforce::Remote::Contact).to receive(:find).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(new_lead)

        described_class.call(user: user)

        expect(user.reload.salesforce_lead_id).to eq('SF_LEAD_NEW')
      end
    end

    describe 'when the lead was converted into a contact' do
      let(:converted_lead) do
        lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(lead).to receive(:id).and_return('SF_LEAD_CONVERTED')
        lead.is_converted = true
        lead.converted_contact_id = 'SF_CONTACT_FROM_LEAD'
        lead
      end
      let(:contact) do
        contact = OpenStax::Salesforce::Remote::Contact.new(email: user.best_email_address_for_salesforce)
        allow(contact).to receive(:id).and_return('SF_CONTACT_FROM_LEAD')
        allow(contact).to receive(:save).and_return(true)
        contact
      end

      before do
        user.update!(salesforce_lead_id: 'SF_LEAD_CONVERTED')
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with('SF_LEAD_CONVERTED').and_return(converted_lead)
        allow(OpenStax::Salesforce::Remote::Contact).to receive(:find).with('SF_CONTACT_FROM_LEAD').and_return(contact)
      end

      it 'follows the conversion and writes the contact, not the lead' do
        expect(converted_lead).not_to receive(:save)

        result = described_class.call(user: user)

        expect(user.reload.salesforce_contact_id).to eq('SF_CONTACT_FROM_LEAD')
        expect(user.salesforce_lead_id).to eq('SF_LEAD_CONVERTED')
        expect(result.outputs.contact).to eq(contact)
        expect(contact).to have_received(:save)
        expect(SecurityLog.where(event_type: :salesforce_lead_already_converted).count).to eq(1)
        expect(SecurityLog.where(event_type: :updated_salesforce_contact).count).to eq(1)
        expect(SecurityLog.where(event_type: :creating_new_salesforce_lead).count).to eq(0)
      end
    end

    describe 'faculty status is written as stored, never recomputed' do
      def push_lead_for(user)
        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_STATUS')

        described_class.call(user: user)
        mock_lead
      end

      it 'keeps confirmed_faculty on a user whose profile is not yet complete' do
        user.update!(faculty_status: User::CONFIRMED_FACULTY, is_profile_complete: false)

        lead = push_lead_for(user)

        expect(user.reload.faculty_status).to eq(User::CONFIRMED_FACULTY)
        expect(lead.verification_status).to eq(User::CONFIRMED_FACULTY)
      end

      it 'writes incomplete_signup unchanged' do
        user.update!(faculty_status: User::INCOMPLETE_SIGNUP, is_profile_complete: false)

        lead = push_lead_for(user)

        expect(user.reload.faculty_status).to eq(User::INCOMPLETE_SIGNUP)
        expect(lead.verification_status).to eq(User::INCOMPLETE_SIGNUP)
      end
    end

    describe 'last account login date' do
      it 'is populated on the lead from the moment it is created' do
        user.update!(last_signed_in_at: Time.zone.parse('2026-09-25 20:22:12 UTC'))
        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_LOGIN')

        described_class.call(user: user)

        expect(mock_lead.last_account_login_date).to eq(Date.new(2026, 9, 25))
      end

      it 'stays blank for a user who has never signed in' do
        user.update!(last_signed_in_at: nil)
        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_LOGIN')

        described_class.call(user: user)

        expect(mock_lead.last_account_login_date).to be_nil
      end
    end

    describe 'names longer than Salesforce allows' do
      it 'cuts them to 40 and 80 characters on the lead' do
        user.update!(first_name: 'a' * 64, last_name: 'b' * 90)
        mock_lead = OpenStax::Salesforce::Remote::Lead.new
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_NAMES')

        described_class.call(user: user)

        expect(mock_lead.first_name).to eq('a' * 40)
        expect(mock_lead.last_name).to eq('b' * 80)
        expect(user.reload.first_name.length).to eq(64)
      end
    end

    describe 'title truncation' do
      it 'truncates other_role_name to 128 characters on the lead' do
        user.update!(role: 'other', other_role_name: 'x' * 200)
        mock_lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:save).and_return(true)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_TITLE')

        described_class.call(user: user)

        expect(mock_lead.title.length).to eq(128)
      end

      it 'truncates other_role_name to 128 characters on the contact' do
        user.update!(
          role: 'other', other_role_name: 'y' * 200,
          salesforce_contact_id: 'SF_CONTACT_TITLE'
        )
        contact = OpenStax::Salesforce::Remote::Contact.new(email: user.best_email_address_for_salesforce)
        allow(contact).to receive(:id).and_return('SF_CONTACT_TITLE')
        allow(contact).to receive(:save).and_return(true)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Contact).to receive(:find).with('SF_CONTACT_TITLE').and_return(contact)

        described_class.call(user: user)

        expect(contact.title.length).to eq(128)
      end
    end

    describe 'picklist rejection resilience' do
      let(:mock_lead) { OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce) }

      before do
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
        allow(mock_lead).to receive(:id).and_return('SF_LEAD_PICKLIST')
      end

      it 'drops an allowlisted field and retries once' do
        picklist_error = double(full_messages: [
          'INVALID_OR_NULL_FOR_RESTRICTED_PICKLIST: bad value for restricted picklist field: Business Law' \
          "\nRESPONSE: [{\"message\":\"bad value\",\"errorCode\":\"INVALID_OR_NULL_FOR_RESTRICTED_PICKLIST\",\"fields\":[\"Subject_Interest__c\"]}]"
        ])
        allow(mock_lead).to receive(:errors).and_return(picklist_error)
        save_results = [false, true]
        allow(mock_lead).to receive(:save) { save_results.shift }

        described_class.call(user: user)

        expect(mock_lead.subject_interest).to be_nil
        expect(user.reload.salesforce_lead_id).to eq('SF_LEAD_PICKLIST')
        log = SecurityLog.find_by!(event_type: :salesforce_lead_save_failed, user: user)
        expect(log.event_data).to include('retrying_without' => ['subject_interest'])
        expect(Sentry).to have_received(:capture_message).with(
          /rejected .*subject_interest.*as an invalid picklist value/, level: :warning
        )
      end

      it 'does not retry when the rejected field is not in the allowlist' do
        non_allowlisted_error = double(full_messages: [
          'INVALID_OR_NULL_FOR_RESTRICTED_PICKLIST: bad value' \
          "\nRESPONSE: [{\"fields\":[\"Role__c\"]}]"
        ])
        allow(mock_lead).to receive(:errors).and_return(non_allowlisted_error)
        allow(mock_lead).to receive(:save).and_return(false)

        described_class.call(user: user)

        expect(mock_lead).to have_received(:save).once
        expect(SecurityLog.where(event_type: :salesforce_lead_save_failed).count).to eq(1)
      end
    end

    describe 'expected_start_semester assignment' do
      let(:mock_lead) do
        lead = OpenStax::Salesforce::Remote::Lead.new(email: user.best_email_address_for_salesforce)
        allow(lead).to receive(:save).and_return(true)
        allow(lead).to receive(:id).and_return('SF_LEAD_999')
        lead
      end

      before do
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:new).and_return(mock_lead)
      end

      [
        ['this_semester',      'This semester'],
        ['next_semester',      'Next semester'],
        ['next_academic_year', 'Next academic year'],
        ['just_exploring',     'Just exploring']
      ].each do |db_value, expected_label|
        it "maps #{db_value.inspect} to #{expected_label.inspect}" do
          user.update_column(:expected_start_semester, db_value)
          described_class.call(user: user)
          expect(mock_lead.expected_start_semester).to eq(expected_label)
        end
      end

      it 'assigns nil when user.expected_start_semester is nil' do
        user.update_column(:expected_start_semester, nil)

        described_class.call(user: user)

        expect(mock_lead.expected_start_semester).to be_nil
      end

      it 'assigns nil when user.expected_start_semester is an unrecognized value' do
        user.update_column(:expected_start_semester, 'garbage')

        described_class.call(user: user)

        expect(mock_lead.expected_start_semester).to be_nil
      end
    end

    describe 'self-learners' do
      let(:self_learner) do
        User.create!(
          state: User::UNVERIFIED,
          role: User::SELF_LEARNER_ROLE,
          is_newflow: true
        )
      end

      it 'never creates or updates a Salesforce lead' do
        expect(OpenStax::Salesforce::Remote::Lead).not_to receive(:new)
        expect(OpenStax::Salesforce::Remote::Lead).not_to receive(:find)
        expect(OpenStax::Salesforce::Remote::Lead).not_to receive(:find_by)

        described_class.call(user: self_learner)

        expect(self_learner.salesforce_lead_id).to be_nil
      end

      it 'does not even log the start of lead creation' do
        described_class.call(user: self_learner)

        expect(SecurityLog.where(user: self_learner, event_type: :starting_salesforce_lead_creation)).to be_empty
      end
    end
  end
end
