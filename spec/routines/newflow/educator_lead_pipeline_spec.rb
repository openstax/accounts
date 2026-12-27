require 'rails_helper'

# SheerID webhook -> lead job -> what goes over the wire to Salesforce. Only the
# SheerID and Salesforce clients are stubbed.
describe 'the educator verification to lead pipeline', type: :routine do
  include ActiveJob::TestHelper

  let(:verification_id) { SecureRandom.hex(12) }
  let(:sent) { [] }
  let(:client) { double('Restforce client') }
  let(:lead_class) { OpenStax::Salesforce::Remote::Lead }
  let!(:email) { FactoryBot.create(:email_address, :verified, user: user) }

  before do
    stub_sentry
    allow(Settings::Salesforce).to receive(:push_leads_enabled).and_return(true)
    allow(OpenStax::Salesforce::Remote::School).to receive(:find_by)
      .with(name: 'Find Me A Home').and_return(OpenStruct.new(id: 'SF_SCHOOL_HOME'))
    allow(lead_class).to receive(:sfdc_client).and_return(client)
    allow(client).to receive(:update!) { |_table, attributes| sent << attributes }
  end

  def receive_webhook(step, organization: nil, error_ids: [])
    person = organization && {
      'firstName' => user.first_name, 'lastName' => user.last_name, 'email' => email.value,
      'organization' => { 'name' => organization }
    }
    body = {
      'lastResponse' => {
        'currentStep' => step, 'errorIds' => error_ids, 'rejectionReasons' => [], 'segment' => 'teacher'
      },
      'personInfo' => person
    }
    allow(SheeridAPI).to receive(:get_verification_details).and_return(SheeridAPI::Response.new(body))

    perform_enqueued_jobs do
      Newflow::EducatorSignup::SheeridWebhook.call(params: { 'verificationId' => verification_id })
    end
    user.reload
  end

  def existing_lead(attributes)
    lead = lead_class.new({ id: '00Q000000000001', is_converted: false }.merge(attributes))
    lead.clear_changes_information
    allow(lead_class).to receive(:find).with(lead.id).and_return(lead)
  end

  context 'when CX rejected the educator before the verification expired' do
    let(:user) do
      FactoryBot.create(
        :user, role: :instructor, faculty_status: User::REJECTED_FACULTY, school: nil,
        salesforce_lead_id: '00Q000000000001', sheerid_verification_id: verification_id,
        sheerid_reported_school: 'Goshen Middle School (Goshen, IN)'
      )
    end

    it 'corrects the placeholder address and leaves the rejection alone' do
      existing_lead(country: 'United Arab Emirates', verification_status: 'rejected_faculty')

      receive_webhook('error', error_ids: ['expiredVerification'])

      expect(sent.length).to eq(1)
      expect(sent.first).to include('State' => 'Indiana', 'Country' => 'United States')
      expect(sent.first.keys).not_to include('FV_Status__c', 'StateCode')
      expect(user.faculty_status).to eq(User::REJECTED_FACULTY)
    end
  end

  context 'when SheerID confirms an educator whose lead is on the placeholder' do
    let(:user) do
      FactoryBot.create(
        :user, role: :instructor, faculty_status: User::PENDING_SHEERID, school: nil,
        salesforce_lead_id: '00Q000000000001', sheerid_verification_id: verification_id
      )
    end
    let!(:school) do
      FactoryBot.create(
        :school, salesforce_id: 'SF_SCHOOL_REAL', state: 'Texas', country: 'United States',
        sheerid_school_name: 'Rice University (Houston, TX)'
      )
    end

    before { existing_lead(country: 'United Arab Emirates', verification_status: 'pending_sheerid') }

    it 'sends the status and school that make Salesforce convert the lead' do
      receive_webhook('success', organization: school.sheerid_school_name)

      expect(sent.length).to eq(1)
      expect(sent.first).to include(
        'FV_Status__c' => 'confirmed_faculty', 'School__c' => 'SF_SCHOOL_REAL',
        'Account_ID__c' => 'SF_SCHOOL_REAL', 'Role__c' => 'Instructor',
        'State' => 'Texas', 'Country' => 'United States'
      )
      expect(user.faculty_status).to eq(User::CONFIRMED_FACULTY)
    end

    it 'still delivers the confirmation when Salesforce refuses the state' do
      attempts = 0
      allow(client).to receive(:update!) do |_table, attributes|
        sent << attributes
        attempts += 1
        if attempts == 1
          raise Restforce::ErrorCode::FieldIntegrityException.new(
            'FIELD_INTEGRITY_EXCEPTION: bad state' \
            "\nRESPONSE: [{\"errorCode\":\"FIELD_INTEGRITY_EXCEPTION\",\"fields\":[\"State\"]}]"
          )
        end
      end

      receive_webhook('success', organization: school.sheerid_school_name)

      expect(sent.length).to eq(2)
      expect(sent.last).to include(
        'FV_Status__c' => 'confirmed_faculty', 'School__c' => 'SF_SCHOOL_REAL', 'Country' => 'United States'
      )
      expect(sent.last['State']).to be_nil
      expect(user.salesforce_lead_id).to eq('00Q000000000001')
    end
  end
end
