require 'rails_helper'

describe UpdateSchoolSalesforceInfo, type: :routine do
  let!(:school)                    { FactoryBot.build :school }
  let!(:deleted_school)            { FactoryBot.create :school }
  let!(:deleted_school_with_users) do
    FactoryBot.create(:user, school: FactoryBot.create(:school)).school
  end

  before do
    allow_any_instance_of(described_class).to(
      receive(:merge_winner_salesforce_id).and_return(nil)
    )
  end

  context 'new School' do
    it 'creates new School records to match the Salesforce data' do
      stub_schools school

      expect(School).to receive(:import).and_call_original

      described_class.call

      new_school = School.find_by(salesforce_id: school.salesforce_id)
      expect_school_attributes_match new_school, school
    end
  end

  context 'existing School' do
    before do school.save! end

    it "deletes schools that don't have users and are not present in Salesforce" do
      stub_schools school

      described_class.call

      expect { school.reload }.not_to raise_error
      expect { deleted_school.reload }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it 'updates existing Schools if the Salesforce data changed' do
      changed_school = FactoryBot.build :school, salesforce_id: school.salesforce_id

      stub_schools changed_school

      expect(School).to receive(:import).and_call_original

      described_class.call

      expect_school_attributes_match school.reload, changed_school
    end

    it 'caches the Assignable integration flags' do
      integrated_school = school.dup.tap { |s| s.assign_attributes(assignable_integrated: true) }
      stub_schools integrated_school

      described_class.call

      expect(school.reload).to have_attributes(
        assignable_integrated: true, assignable_integration_possible: false
      )

      possible_school = school.dup.tap do |s|
        s.assign_attributes(assignable_integrated: false, assignable_integration_possible: true)
      end
      stub_schools possible_school

      described_class.call

      expect(school.reload).to have_attributes(
        assignable_integrated: false, assignable_integration_possible: true
      )
    end

    it 'does not update existing Schools if the Salesforce data did not change' do
      unchanged_school = school.dup

      stub_schools unchanged_school

      expect(School).not_to receive(:import)

      described_class.call

      expect_school_attributes_match school.reload, unchanged_school
    end
  end

  context 'school with users that is missing from Salesforce' do
    let!(:stale_user) { User.find_by(school_id: deleted_school_with_users.id) }

    before do school.save! end

    it 'repoints requested schools to the merge winner' do
      requester = FactoryBot.create :user, requested_school: deleted_school_with_users
      stub_schools school
      allow_any_instance_of(described_class).to(
        receive(:merge_winner_salesforce_id).and_return(school.salesforce_id)
      )

      described_class.call

      expect(requester.reload.requested_school_id).to eq school.id
    end

    it 'repoints users to the merge winner and deletes the stale school' do
      stub_schools school
      allow_any_instance_of(described_class).to(
        receive(:merge_winner_salesforce_id).with(
          deleted_school_with_users.salesforce_id
        ).and_return(school.salesforce_id)
      )

      described_class.call

      expect(stale_user.reload.school_id).to eq school.id
      expect { deleted_school_with_users.reload }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it 'detaches users, deletes the school, and warns when no merge winner is found' do
      stub_schools school

      expect(Sentry).to receive(:capture_message).with(
        /no merge winner/, hash_including(level: :warning)
      )

      described_class.call

      expect(stale_user.reload.school_id).to be_nil
      expect { deleted_school_with_users.reload }.to raise_error(ActiveRecord::RecordNotFound)
    end

    context 'when only a pending request points at the missing school' do
      let(:requested_only) { FactoryBot.create :school }
      let!(:requester) do
        FactoryBot.create :user, requested_school: requested_only,
                                 school_change_requested_at: Time.current.floor(6)
      end

      before { stub_schools school }

      it 'moves the request to the merge winner and deletes the school' do
        allow_any_instance_of(described_class).to(
          receive(:merge_winner_salesforce_id).with(requested_only.salesforce_id)
            .and_return(school.salesforce_id)
        )

        described_class.call

        expect(requester.reload.requested_school_id).to eq school.id
        expect { requested_only.reload }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it 'clears the request, keeps the typed name, and deletes the school when there is no winner' do
        requester.update!(self_reported_school: 'Typed School')

        described_class.call

        expect(requester.reload.requested_school_id).to be_nil
        expect(requester.self_reported_school).to eq 'Typed School'
        expect { requested_only.reload }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context 'when only a student\'s instructor claim points at the missing school' do
      let(:claimed_school) { FactoryBot.create :school }
      let!(:claim) do
        FactoryBot.create :instructor_connection, school: claimed_school, school_name: 'Typed School'
      end

      before { stub_schools school }

      it 'moves the claim to the merge winner and deletes the school' do
        allow_any_instance_of(described_class).to(
          receive(:merge_winner_salesforce_id).with(claimed_school.salesforce_id)
            .and_return(school.salesforce_id)
        )

        described_class.call

        expect(claim.reload.school_id).to eq school.id
        expect(School.exists?(claimed_school.id)).to eq false
      end

      it 'clears the link, keeps the name, and deletes the school when there is no winner' do
        described_class.call

        expect(claim.reload).to have_attributes(school_id: nil, school_name: 'Typed School')
        expect(School.exists?(claimed_school.id)).to eq false
      end
    end

    it 'skips reconciliation when the school turns out to still exist in Salesforce' do
      stub_schools school
      allow_any_instance_of(described_class).to(
        receive(:merge_winner_salesforce_id).with(
          deleted_school_with_users.salesforce_id
        ).and_return(deleted_school_with_users.salesforce_id)
      )
      expect(Sentry).not_to receive(:capture_exception)

      described_class.call

      expect(stale_user.reload.school_id).to eq deleted_school_with_users.id
      expect { deleted_school_with_users.reload }.not_to raise_error
    end

    it 'leaves the school alone when the winner is not cached locally yet' do
      stub_schools school
      allow_any_instance_of(described_class).to(
        receive(:merge_winner_salesforce_id).with(
          deleted_school_with_users.salesforce_id
        ).and_return('0010v0NotCached')
      )

      described_class.call

      expect(stale_user.reload.school_id).to eq deleted_school_with_users.id
      expect { deleted_school_with_users.reload }.not_to raise_error
    end
  end

  describe 'Sentry cron check-in' do
    it 'sends :error to the check-in and still raises when a run fails' do
      allow(OpenStax::Salesforce::Remote::School).to(
        receive(:select).and_raise(StandardError, 'boom')
      )
      allow(Sentry).to receive(:capture_check_in).and_return('the-check-in-id')

      expect { described_class.call }.to raise_error(StandardError, 'boom')

      expect(Sentry).to have_received(:capture_check_in).with(
        UpdateSchoolSalesforceInfo::CHECK_IN_SLUG, :error, check_in_id: 'the-check-in-id'
      )
    end
  end

  describe '#merge_winner_salesforce_id' do
    let(:routine)     { described_class.new }
    let(:sfdc_client) { double('sfdc_client') }
    let(:loser_id)    { '0010v0LoserAcct' }
    let(:winner_id)   { '0010v0WinnerAcc' }

    before do
      allow_any_instance_of(described_class).to(
        receive(:merge_winner_salesforce_id).and_call_original
      )
      allow(ActiveForce).to receive(:sfdc_client).and_return(sfdc_client)
    end

    it 'follows the MasterRecordId chain to the surviving account' do
      allow(sfdc_client).to receive(:query_all).with(/#{loser_id}/).and_return(
        [{ 'IsDeleted' => true, 'MasterRecordId' => winner_id }]
      )
      allow(sfdc_client).to receive(:query_all).with(/#{winner_id}/).and_return(
        [{ 'IsDeleted' => false, 'MasterRecordId' => nil }]
      )

      expect(routine.send(:merge_winner_salesforce_id, loser_id)).to eq winner_id
    end

    it 'returns nil when the account is gone from Salesforce entirely' do
      allow(sfdc_client).to receive(:query_all).and_return([])

      expect(routine.send(:merge_winner_salesforce_id, loser_id)).to be_nil
    end

    it 'returns nil when the account was deleted without a merge' do
      allow(sfdc_client).to receive(:query_all).and_return(
        [{ 'IsDeleted' => true, 'MasterRecordId' => nil }]
      )

      expect(routine.send(:merge_winner_salesforce_id, loser_id)).to be_nil
    end

    it 'returns nil without querying for a malformed id' do
      expect(sfdc_client).not_to receive(:query_all)

      expect(routine.send(:merge_winner_salesforce_id, "bad' OR Id != '")).to be_nil
    end
  end

  def stub_schools(schools)
    sf_schools = [schools].flatten.map { |school|
      attrs = school.attributes
      attrs['id'] = attrs.delete('salesforce_id')
      attrs['school_location'] = attrs.delete('location')

      OpenStax::Salesforce::Remote::School.new attrs
    }

    # select(:id).where(id: ...) runs once for the user-less school sweep and
    # once for the schools-with-users reconciliation
    select_query = instance_double(ActiveForce::ActiveQuery)
    allow(OpenStax::Salesforce::Remote::School).to(
      receive(:select).with(:id).and_return(select_query)
    )
    allow(select_query).to receive(:where).with(id: kind_of(Array)).and_return(sf_schools)

    order_query = instance_double(ActiveForce::ActiveQuery)
    expect(OpenStax::Salesforce::Remote::School).to(
      receive(:order).with(:Id).and_return(order_query)
    )
    expect(order_query).to receive(:limit).with(described_class::BATCH_SIZE).and_return(sf_schools)
  end

  def expect_school_attributes_match(school_a, school_b)
    expect(school_a.attributes.except('id', 'created_at', 'updated_at')).to(
      eq school_b.attributes.except('id', 'created_at', 'updated_at')
    )
  end
end
