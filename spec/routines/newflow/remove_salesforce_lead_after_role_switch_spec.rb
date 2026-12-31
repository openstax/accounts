require 'rails_helper'

module Newflow
  describe RemoveSalesforceLeadAfterRoleSwitch, type: :routine do
    let(:lead_id) { '00QPc00000ythJVMAY' }
    let(:user) do
      FactoryBot.create(
        :user, role: User::STUDENT_ROLE, salesforce_lead_id: lead_id, receive_newsletter: false
      )
    end
    let(:lead) { OpenStax::Salesforce::Remote::Lead.new(email: 'someone@example.com') }

    before do
      stub_sentry
      allow(lead).to receive(:id).and_return(lead_id)
    end

    def lead_saved_by_accounts(new_lead:, id: lead_id, owner: user)
      event_data = { lead_id: id }
      event_data[:new_lead] = new_lead unless new_lead.nil?
      SecurityLog.create!(user: owner, event_type: :created_salesforce_lead, event_data: event_data)
    end

    def expect_relabel
      expect(lead).not_to receive(:destroy)
      expect_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec) do |routine, **_|
        routine.send(:outputs).lead_saved = true
      end

      described_class.call(user: user)

      expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(1)
    end

    def stored_lead_found
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with(lead_id).and_return(lead)
    end

    context 'when Accounts created the lead' do
      before do
        stored_lead_found
        lead_saved_by_accounts(new_lead: true)
        lead_saved_by_accounts(new_lead: false)
      end

      it 'deletes it and unlinks the user' do
        expect(lead).to receive(:destroy)
        expect_any_instance_of(CreateOrUpdateSalesforceLead).not_to receive(:exec)

        described_class.call(user: user)

        expect(user.reload.salesforce_lead_id).to be_nil
        log = SecurityLog.find_by(event_type: :deleted_salesforce_lead_after_role_switch)
        expect(log.event_data['lead_id']).to eq(lead_id)
        expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(0)
      end

      it 'keeps the link and swallows the failure when the delete fails' do
        allow(lead).to receive(:destroy).and_raise(StandardError, 'boom')
        expect(Sentry).to receive(:capture_message).with(/lead delete failed/)

        expect { described_class.call(user: user) }.not_to raise_error

        expect(user.reload.salesforce_lead_id).to eq(lead_id)
        expect(SecurityLog.where(event_type: :deleted_salesforce_lead_after_role_switch).count).to eq(0)
      end

      it 'raises for retry when the delete fails in a delayed job' do
        allow(Delayed::Worker).to receive(:delay_jobs).and_return(true)
        allow(lead).to receive(:destroy).and_raise(StandardError, 'boom')
        expect(Sentry).to receive(:capture_message).with(/lead delete failed/)

        expect {
          described_class.call(user: user)
        }.to raise_error(StandardError, /Salesforce lead delete failed for user #{user.id}/)

        expect(user.reload.salesforce_lead_id).to eq(lead_id)
      end

      it 'does nothing when the user has switched back to educator since the job was queued' do
        queued_user = User.find(user.id)
        User.find(user.id).update!(role: User::INSTRUCTOR_ROLE)
        expect(lead).not_to receive(:destroy)
        expect_any_instance_of(CreateOrUpdateSalesforceLead).not_to receive(:exec)

        described_class.call(user: queued_user)

        expect(user.reload.salesforce_lead_id).to eq(lead_id)
      end

      it 'keeps and relabels the lead of a newsletter subscriber' do
        user.update!(receive_newsletter: true)

        expect_relabel
      end

      it 'still works for a job queued under the old class name' do
        expect(lead).to receive(:destroy)

        Lev::ActiveJob::Base.new.perform(
          'Newflow::UpdateExistingSalesforceLead', 'status-id', user: user
        )
      end
    end

    context 'without evidence that Accounts created the lead' do
      before { stored_lead_found }

      it 'relabels a lead logged before new_lead was recorded' do
        SecurityLog.create!(user: user, event_type: :creating_new_salesforce_lead)
        lead_saved_by_accounts(new_lead: nil)

        expect_relabel
      end

      it 'relabels an adopted lead even though a different lead was once created' do
        lead_saved_by_accounts(new_lead: true, id: '00QPc00000yuvu3MAA')
        lead_saved_by_accounts(new_lead: false)

        expect_relabel
      end

      it "ignores another user's record of creating the lead" do
        lead_saved_by_accounts(new_lead: true, owner: FactoryBot.create(:user))

        expect_relabel
      end
    end

    context 'when the lead has to be kept' do
      before { stored_lead_found }

      it 'relabels it Student instead of deleting it' do
        expect(lead).not_to receive(:destroy)
        expect_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec) do |routine, **kwargs|
          expect(kwargs[:user]).to eq(user)
          routine.send(:outputs).lead_saved = true
        end

        described_class.call(user: user)

        expect(user.reload.salesforce_lead_id).to eq(lead_id)
        expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(1)
      end

      it 'swallows a failure while pushing the lead' do
        allow_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec).and_raise(StandardError, 'boom')
        expect(Sentry).to receive(:capture_message).with(/lead update failed/)

        expect { described_class.call(user: user) }.not_to raise_error

        expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(0)
      end

      it 'raises for retry when lead update blows up in a delayed job' do
        allow(Delayed::Worker).to receive(:delay_jobs).and_return(true)
        allow_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec).and_raise(StandardError, 'boom')
        expect(Sentry).to receive(:capture_message).with(/lead update failed/)

        expect {
          described_class.call(user: user)
        }.to raise_error(StandardError, /Salesforce lead update failed for user #{user.id}/)

        expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(0)
      end

      it 'does not claim success when salesforce rejects the write' do
        allow_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec) { |r, **_| r.send(:outputs).lead_saved = false }

        described_class.call(user: user)

        expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(0)
      end

      it 'raises for retry when salesforce rejects the write in a delayed job' do
        allow(Delayed::Worker).to receive(:delay_jobs).and_return(true)
        allow_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec) { |r, **_| r.send(:outputs).lead_saved = false }

        expect {
          described_class.call(user: user)
        }.to raise_error(StandardError, /Salesforce lead update failed for user #{user.id}/)

        expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(0)
      end
    end

    it 'relabels a converted lead through its Contact without deleting anything' do
      stored_lead_found
      lead_saved_by_accounts(new_lead: true)
      allow(lead).to receive(:is_converted).and_return(true)
      expect(lead).not_to receive(:destroy)
      expect_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec) do |routine, **_|
        routine.send(:outputs).lead_saved = false
        routine.send(:outputs).contact_saved = true
      end

      described_class.call(user: user)

      expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(1)
    end

    it 'adopts a lead found by uuid when the stored id is stale' do
      uuid_lead_id = '00QPc00000yuvu3MAA'
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with(lead_id).and_raise(StandardError)
      allow(lead).to receive(:id).and_return(uuid_lead_id)
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).with(accounts_uuid: user.uuid).and_return(lead)
      allow_any_instance_of(CreateOrUpdateSalesforceLead).to receive(:exec) { |r, **_| r.send(:outputs).lead_saved = true }

      described_class.call(user: user)

      expect(user.reload.salesforce_lead_id).to eq(uuid_lead_id)
    end

    context 'running the real lead push for a student' do
      let(:school) { double('school', id: 'fallback-school-id') }

      before do
        stored_lead_found
        allow(OpenStax::Salesforce::Remote::School).to receive(:find_by).and_return(school)
      end

      it 'relabels an existing lead Student' do
        expect(lead).to receive(:save).and_return(true)

        described_class.call(user: user)

        expect(lead.role).to eq('Student')
        expect(SecurityLog.where(event_type: :updated_salesforce_lead_after_role_switch).count).to eq(1)
      end

      it 'follows a converted lead to its Contact' do
        contact = OpenStax::Salesforce::Remote::Contact.new
        allow(lead).to receive(:is_converted).and_return(true)
        allow(lead).to receive(:converted_contact_id).and_return('003Pc00000abcdeIAA')
        allow(OpenStax::Salesforce::Remote::Contact).to receive(:find).and_return(contact)
        expect(contact).to receive(:save).and_return(true)
        expect(lead).not_to receive(:destroy)
        expect(lead).not_to receive(:save)

        described_class.call(user: user)

        expect(user.reload.salesforce_contact_id).to eq('003Pc00000abcdeIAA')
        expect(contact.role).to eq('Student')
      end
    end

    # ActiveForce's `find` is a SOQL query, so genuine absence is a nil return, not
    # a raise. Simulating it with `and_raise` would be testing the outage path.
    it 'never creates a lead when the user has none' do
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with(lead_id).and_return(nil)
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
      expect_any_instance_of(CreateOrUpdateSalesforceLead).not_to receive(:exec)

      described_class.call(user: user)

      expect(user.reload.salesforce_lead_id).to be_nil
      expect(SecurityLog.where(event_type: :no_salesforce_lead_to_update).count).to eq(1)
    end

    it 'keeps a known lead id when the stored-id lookup fails and nothing else matches' do
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with(lead_id).and_raise(StandardError)
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_return(nil)
      expect_any_instance_of(CreateOrUpdateSalesforceLead).not_to receive(:exec)
      expect(Sentry).to receive(:capture_message).with(/lead lookup by stored id failed/)

      described_class.call(user: user)

      expect(user.reload.salesforce_lead_id).to eq(lead_id)
      expect(SecurityLog.where(event_type: :no_salesforce_lead_to_update).count).to eq(0)
    end

    it 'keeps a known lead id when salesforce cannot be reached' do
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with(lead_id).and_raise(StandardError)
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_raise(StandardError, 'timeout')
      expect_any_instance_of(CreateOrUpdateSalesforceLead).not_to receive(:exec)
      expect(Sentry).to receive(:capture_message).with(/lead lookup failed/)

      expect { described_class.call(user: user) }.not_to raise_error

      expect(user.reload.salesforce_lead_id).to eq(lead_id)
      expect(SecurityLog.where(event_type: :no_salesforce_lead_to_update).count).to eq(0)
    end

    it 'raises for retry when salesforce cannot be reached in a delayed job' do
      allow(Delayed::Worker).to receive(:delay_jobs).and_return(true)
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find).with(lead_id).and_raise(StandardError)
      allow(OpenStax::Salesforce::Remote::Lead).to receive(:find_by).and_raise(StandardError, 'timeout')
      expect_any_instance_of(CreateOrUpdateSalesforceLead).not_to receive(:exec)
      expect(Sentry).to receive(:capture_message).with(/lead lookup failed/)

      expect {
        described_class.call(user: user)
      }.to raise_error(StandardError, /Salesforce lead lookup failed for user #{user.id}/)

      expect(user.reload.salesforce_lead_id).to eq(lead_id)
    end
  end
end
