require 'rails_helper'

module Newflow
  describe SwitchSignupRole, type: :handler do

    context 'educator switching to student' do
      let(:user) do
        FactoryBot.create(
          :user,
          role: User::INSTRUCTOR_ROLE,
          faculty_status: User::PENDING_FACULTY,
          sheerid_verification_id: 'SHEERID_123',
          sheerid_reported_school: 'Wayne State University',
          is_sheerid_unviable: true,
          is_educator_pending_cs_verification: true,
          requested_cs_verification_at: DateTime.now,
          is_profile_complete: true
        )
      end

      it 'sends educator_faculty_status_changed with source signup_role_switch' do
        allow(OXPosthog).to receive(:log)

        described_class.call(user: user)

        expect(OXPosthog).to have_received(:log).once.with(
          kind_of(User), 'educator_faculty_status_changed',
          from: User::PENDING_FACULTY, to: User::REJECTED_FACULTY, source: 'signup_role_switch'
        )
      end

      it 'makes them a student and clears every educator flag' do
        result = described_class.call(user: user)

        expect(result.errors).to be_empty
        expect(result.outputs.switched_to).to eq(:student)

        user.reload
        expect(user.role).to eq('student')
        expect(user.faculty_status).to eq(User::REJECTED_FACULTY)
        expect(user.sheerid_verification_id).to be_nil
        expect(user.sheerid_reported_school).to be_nil
        expect(user.is_sheerid_unviable).to eq(false)
        expect(user.is_educator_pending_cs_verification).to eq(false)
        expect(user.requested_cs_verification_at).to be_nil
        expect(user.is_profile_complete).to eq(false)
      end

      it 'removes the salesforce lead the educator signup created' do
        expect(RemoveSalesforceLeadAfterRoleSwitch).to receive(:perform_later).with(user: user)

        described_class.call(user: user)
      end

      # Delayed::Worker.delay_jobs is only true in production, so everywhere else the
      # lead sync runs inline inside this handler's transaction. Salesforce being down
      # must not undo the switch.
      #
      # perform_enqueued_jobs is required: ActiveJob::TestHelper swaps in the test
      # adapter, so perform_later only enqueues and the routine would never run.
      it 'still switches the role when salesforce is unreachable' do
        allow(Sentry).to receive(:capture_message)
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).and_raise(StandardError, 'timeout')
        allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_raise(StandardError, 'timeout')

        expect {
          perform_enqueued_jobs { described_class.call(user: user) }
        }.not_to raise_error

        expect(user.reload.role).to eq('student')
        expect(user.faculty_status).to eq(User::REJECTED_FACULTY)
      end

      it 'logs the switch' do
        described_class.call(user: user)

        log = SecurityLog.find_by(event_type: :user_switched_signup_role)
        expect(log.user_id).to eq(user.id)
        expect(log.event_data['role_was']).to eq('instructor')
        expect(log.event_data['role_now']).to eq('student')
      end
    end

    context 'educator switching to student with a school' do
      let(:user) do
        FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE, faculty_status: User::PENDING_FACULTY, school: school)
      end

      before { allow(RemoveSalesforceLeadAfterRoleSwitch).to receive(:perform_later) }

      [School::PLACEHOLDER_NAME, 'FIND ME a home'].each do |placeholder_name|
        context "on the placeholder school (#{placeholder_name})" do
          let(:school) { FactoryBot.create(:school, name: placeholder_name) }

          it 'clears the school' do
            described_class.call(user: user)

            expect(user.reload.school_id).to be_nil
          end
        end
      end

      context 'on a real school' do
        let(:school) { FactoryBot.create(:school, name: 'Rice University') }

        it 'keeps the school' do
          described_class.call(user: user)

          expect(user.reload.school_id).to eq(school.id)
        end
      end
    end

    context 'student switching to educator' do
      let(:user) { FactoryBot.create(:user, role: User::STUDENT_ROLE) }

      it 'sends educator_faculty_status_changed with source signup_role_switch' do
        allow(RemoveSalesforceLeadAfterRoleSwitch).to receive(:perform_later)
        allow(OXPosthog).to receive(:log)

        described_class.call(user: user)

        expect(OXPosthog).to have_received(:log).once.with(
          kind_of(User), 'educator_faculty_status_changed',
          from: User::NO_FACULTY_INFO, to: User::INCOMPLETE_SIGNUP, source: 'signup_role_switch'
        )
      end

      it 'makes them an instructor with an incomplete signup' do
        allow(RemoveSalesforceLeadAfterRoleSwitch).to receive(:perform_later)

        result = described_class.call(user: user)

        expect(result.errors).to be_empty
        expect(result.outputs.switched_to).to eq(:educator)
        expect(user.reload.role).to eq('instructor')
        expect(user.faculty_status).to eq(User::INCOMPLETE_SIGNUP)
        expect(RemoveSalesforceLeadAfterRoleSwitch).not_to have_received(:perform_later)
      end

      it 'leaves the school alone' do
        allow(RemoveSalesforceLeadAfterRoleSwitch).to receive(:perform_later)
        placeholder = FactoryBot.create(:school, name: School::PLACEHOLDER_NAME)
        user.update!(school: placeholder)

        described_class.call(user: user)

        expect(user.reload.school_id).to eq(placeholder.id)
      end
    end

    it 'refuses to undo a confirmed faculty verification' do
      user = FactoryBot.create(
        :user, role: User::INSTRUCTOR_ROLE, faculty_status: User::CONFIRMED_FACULTY
      )

      result = described_class.call(user: user)

      expect(result.errors.map(&:code)).to eq([:already_verified_faculty])
      expect(user.reload.role).to eq('instructor')
    end

    it 'refuses accounts created outside the signup funnel' do
      user = FactoryBot.create(:user, role: User::UNKNOWN_ROLE)

      result = described_class.call(user: user)

      expect(result.errors.map(&:code)).to eq([:role_not_switchable])
      expect(user.reload.role).to eq('unknown_role')
    end

    it 'switches an educator who picked a step 4 role other than instructor' do
      user = FactoryBot.create(
        :user, role: User::LIBRARIAN_ROLE, faculty_status: User::PENDING_FACULTY
      )
      allow(RemoveSalesforceLeadAfterRoleSwitch).to receive(:perform_later)

      result = described_class.call(user: user)

      expect(result.errors).to be_empty
      expect(user.reload.role).to eq('student')
    end

    it 'errors when there is no signup in progress' do
      result = described_class.call(user: nil)

      expect(result.errors.map(&:code)).to eq([:no_signup_in_progress])
    end
  end
end
