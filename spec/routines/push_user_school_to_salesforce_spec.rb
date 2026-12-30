require 'rails_helper'

describe PushUserSchoolToSalesforce, type: :routine do
  let(:student_remote) { OpenStax::Salesforce::Remote::Student }
  let(:contact_remote) { OpenStax::Salesforce::Remote::Contact }
  let(:lead_remote) { OpenStax::Salesforce::Remote::Lead }

  before { stub_sentry }

  describe 'a student linked to Student__c' do
    let(:school) { FactoryBot.create :school, salesforce_id: '001SCHOOL0001' }
    let(:student_user) do
      FactoryBot.create :user, role: :student, school: school, salesforce_student_id: 'a0STUDENT001'
    end

    before { allow(Settings::Salesforce).to receive(:push_students_enabled) { true } }

    it 'fills in School__c when it is blank' do
      remote_student = double('Student__c', school_id: nil)
      allow(student_remote).to receive(:find).with('a0STUDENT001').and_return(remote_student)
      expect(remote_student).to receive(:school_id=).with('001SCHOOL0001')
      expect(remote_student).to receive(:save!).and_return(true)

      described_class.call(user: student_user)
    end

    it 'leaves an existing School__c untouched' do
      remote_student = double('Student__c', school_id: '001OTHER0001')
      allow(student_remote).to receive(:find).with('a0STUDENT001').and_return(remote_student)
      expect(remote_student).not_to receive(:school_id=)
      expect(remote_student).not_to receive(:save!)

      described_class.call(user: student_user)
    end

    it 'fills in School__c with the Find Me A Home fallback when nothing resolved' do
      student_user.update!(school: nil, self_reported_school: 'Hogwarts Academy')
      allow(OpenStax::Salesforce::Remote::School).to receive(:find_by).with(name: 'Find Me A Home')
        .and_return(OpenStruct.new(id: 'SF_SCHOOL_HOME'))
      remote_student = double('Student__c', school_id: nil)
      allow(student_remote).to receive(:find).with('a0STUDENT001').and_return(remote_student)
      expect(remote_student).to receive(:school_id=).with('SF_SCHOOL_HOME')
      expect(remote_student).to receive(:save!).and_return(true)

      described_class.call(user: student_user)
    end

    it 'leaves a populated School__c alone even when nothing resolved' do
      student_user.update!(school: nil, self_reported_school: 'Hogwarts Academy')
      remote_student = double('Student__c', school_id: '001OTHER0001')
      allow(student_remote).to receive(:find).with('a0STUDENT001').and_return(remote_student)
      expect(OpenStax::Salesforce::Remote::School).not_to receive(:find_by)
      expect(remote_student).not_to receive(:school_id=)
      expect(remote_student).not_to receive(:save!)

      described_class.call(user: student_user)
    end

    it 'reports and skips, rather than raising, when the fallback Account is missing' do
      student_user.update!(school: nil, self_reported_school: 'Hogwarts Academy')
      allow(OpenStax::Salesforce::Remote::School).to receive(:find_by).with(name: 'Find Me A Home')
        .and_return(nil)
      remote_student = double('Student__c', school_id: nil)
      allow(student_remote).to receive(:find).with('a0STUDENT001').and_return(remote_student)
      expect(remote_student).not_to receive(:school_id=)
      expect(Sentry).to receive(:capture_message).with(/Find Me A Home.*not found/)

      expect { described_class.call(user: student_user) }.not_to raise_error
    end

    it 'does nothing when push_students_enabled is off' do
      allow(Settings::Salesforce).to receive(:push_students_enabled) { false }
      expect(student_remote).not_to receive(:find)

      described_class.call(user: student_user)
    end

    it 'swallows a Salesforce failure when running inline' do
      remote_student = double('Student__c', school_id: nil)
      allow(student_remote).to receive(:find).with('a0STUDENT001').and_return(remote_student)
      allow(remote_student).to receive(:school_id=)
      allow(remote_student).to receive(:save!).and_raise(StandardError, 'boom')
      expect(Sentry).to receive(:capture_message).with(/student school update failed/)

      expect { described_class.call(user: student_user) }.not_to raise_error
    end

    it 'raises for retry when the same failure happens in a delayed job' do
      allow(Delayed::Worker).to receive(:delay_jobs).and_return(true)
      remote_student = double('Student__c', school_id: nil)
      allow(student_remote).to receive(:find).with('a0STUDENT001').and_return(remote_student)
      allow(remote_student).to receive(:school_id=)
      allow(remote_student).to receive(:save!).and_raise(StandardError, 'boom')
      expect(Sentry).to receive(:capture_message).with(/student school update failed/)

      expect { described_class.call(user: student_user) }.to raise_error(
        StandardError, /Salesforce student school update failed for user #{student_user.id}/
      )
    end
  end

  describe 'an instructor linked to a converted Contact' do
    let(:school) { FactoryBot.create :school, salesforce_id: '001SCHOOL0002' }
    let(:instructor) do
      FactoryBot.create :user, role: :instructor, school: school,
                                self_reported_school: 'Rice University',
                                salesforce_contact_id: 'a0CONTACT001'
    end

    before { allow(Settings::Salesforce).to receive(:push_leads_enabled) { true } }

    it 'records the reported school with the resolved Account id appended' do
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=)
        .with('Rice University (001SCHOOL0002)')
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)
    end

    it 'records the name alone when nothing resolved' do
      instructor.update!(school: nil, self_reported_school: 'Some Community College')
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=).with('Some Community College')
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)
    end

    it 'records the name alone when signup linked the placeholder School' do
      fallback = FactoryBot.create :school, name: 'Find Me A Home',
                                            salesforce_id: 'SF_SCHOOL_HOME'
      instructor.update!(school: fallback, self_reported_school: 'Some Community College')
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=).with('Some Community College')
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)
    end

    it 'sends the requested school, not the one on file, while a change is pending' do
      requested = FactoryBot.create :school, salesforce_id: '001REQUESTED1'
      instructor.update!(requested_school: requested, school_change_requested_at: Time.current)
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=)
        .with('Rice University (001REQUESTED1)')
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)
    end

    describe 'recording that Salesforce has a request' do
      let(:remote_contact) { double('Contact') }

      before do
        instructor.update!(requested_school: instructor.school,
                           school_change_requested_at: Time.current.floor(6))
        allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
        allow(remote_contact).to receive(:self_reported_school=)
        allow(remote_contact).to receive(:save!).and_return(true)
      end

      it 'stamps the request once written' do
        described_class.call(user: instructor)

        expect(instructor.reload.school_change_pushed_at).to be_present
      end

      it 'leaves it unsent when the write fails' do
        allow(remote_contact).to receive(:save!).and_return(false)

        described_class.call(user: instructor)

        expect(instructor.reload.school_change_pushed_at).to be_nil
      end

      it 'sends and stamps the current request when the job holds an older copy' do
        stale = User.find(instructor.id)
        newer = FactoryBot.create :school, salesforce_id: '001NEWER00001'
        newer_at = 1.minute.from_now.floor(6)
        instructor.update!(requested_school: newer, school_change_requested_at: newer_at)

        expect(remote_contact).to receive(:self_reported_school=).with('Rice University (001NEWER00001)')

        described_class.call(user: stale)

        expect(instructor.reload.school_change_pushed_at).to be_present
      end

      it 'does not mark a request made after the lock was released as sent' do
        instructor.update!(school_change_requested_at: 1.minute.from_now.floor(6))
        allow(remote_contact).to receive(:save!) do
          User.where(id: instructor.id).update_all(school_change_requested_at: 2.minutes.from_now.floor(6))
          true
        end

        described_class.call(user: instructor)

        expect(instructor.reload.school_change_pushed_at).to be_nil
      end
    end

    it 'sends nothing but a blank when the field was emptied and a school is still on file' do
      instructor.update!(self_reported_school: nil)
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=).with(nil)
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)
    end

    it 'never touches the Contact AccountId' do
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      allow(remote_contact).to receive(:self_reported_school=)
      expect(remote_contact).not_to receive(:school_id=)
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)
    end

    it 'clears the recorded school when the user empties the field' do
      instructor.update!(school: nil, self_reported_school: nil)
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=).with(nil)
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)
    end

    it 'does nothing when push_leads_enabled is off' do
      allow(Settings::Salesforce).to receive(:push_leads_enabled) { false }
      expect(contact_remote).not_to receive(:find)

      described_class.call(user: instructor)
    end

    it 'swallows a Salesforce failure when running inline' do
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      allow(remote_contact).to receive(:self_reported_school=)
      allow(remote_contact).to receive(:save!).and_raise(StandardError, 'boom')
      expect(Sentry).to receive(:capture_message).with(/contact school update failed/)

      expect { described_class.call(user: instructor) }.not_to raise_error
    end

    it 'raises for retry when the same failure happens in a delayed job' do
      allow(Delayed::Worker).to receive(:delay_jobs).and_return(true)
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('a0CONTACT001').and_return(remote_contact)
      allow(remote_contact).to receive(:self_reported_school=)
      allow(remote_contact).to receive(:save!).and_raise(StandardError, 'boom')
      expect(Sentry).to receive(:capture_message).with(/contact school update failed/)

      expect { described_class.call(user: instructor) }.to raise_error(
        StandardError, /Salesforce contact school update failed for user #{instructor.id}/
      )
    end
  end

  describe 'an instructor linked to an unconverted Lead' do
    let(:school) { FactoryBot.create :school, salesforce_id: '001SCHOOL0003' }
    let(:instructor) do
      FactoryBot.create :user, role: :instructor, school: school, salesforce_contact_id: nil,
                                salesforce_lead_id: 'SF_LEAD_001',
                                faculty_status: User::CONFIRMED_FACULTY
    end

    before { allow(Settings::Salesforce).to receive(:push_leads_enabled) { true } }

    it 'writes only the school-describing fields, leaving verification_status, name, role and faculty_status untouched' do
      lead = double('Lead', is_converted: false, persisted?: true)
      allow(lead_remote).to receive(:find).with('SF_LEAD_001').and_return(lead)

      expect(lead).to receive(:school=).with(instructor.most_accurate_school_name)
      expect(lead).to receive(:city=).with(instructor.most_accurate_school_city)
      expect(lead).to receive(:country=).with(instructor.most_accurate_school_country)
      expect(lead).to receive(:self_reported_school=).with(instructor.self_reported_school)
      expect(lead).to receive(:account_id=).with('001SCHOOL0003')
      expect(lead).to receive(:school_id=).with('001SCHOOL0003')
      allow(lead).to receive(:state=)
      allow(lead).to receive(:country)
      expect(lead).to receive(:save!).and_return(true)

      expect { described_class.call(user: instructor) }
        .not_to change { instructor.reload.faculty_status }
      expect(instructor.reload.school).to eq(school)
    end

    it 'falls back to the Find Me A Home Account id without assigning user.school' do
      instructor.update!(school: nil, self_reported_school: 'Some Community College')
      allow(OpenStax::Salesforce::Remote::School).to receive(:find_by).with(name: 'Find Me A Home')
        .and_return(OpenStruct.new(id: 'SF_SCHOOL_HOME'))
      lead = double('Lead', is_converted: false, persisted?: true)
      allow(lead_remote).to receive(:find).with('SF_LEAD_001').and_return(lead)

      expect(lead).to receive(:school=)
      expect(lead).to receive(:city=)
      expect(lead).to receive(:country=)
      expect(lead).to receive(:self_reported_school=)
      expect(lead).to receive(:account_id=).with('SF_SCHOOL_HOME')
      expect(lead).to receive(:school_id=).with('SF_SCHOOL_HOME')
      allow(lead).to receive(:state=)
      allow(lead).to receive(:country)
      expect(lead).to receive(:save!).and_return(true)

      described_class.call(user: instructor)

      expect(instructor.reload.school).to be_nil
    end

    it 'does nothing when the stored lead id no longer resolves, and leaves salesforce_lead_id alone' do
      allow(lead_remote).to receive(:find).with('SF_LEAD_001').and_return(nil)

      expect { described_class.call(user: instructor) }
        .not_to change { instructor.reload.salesforce_lead_id }
    end

    it 'does nothing when push_leads_enabled is off' do
      allow(Settings::Salesforce).to receive(:push_leads_enabled) { false }
      expect(lead_remote).not_to receive(:find)

      described_class.call(user: instructor)
    end

    it 'swallows a Salesforce failure when running inline' do
      lead = double('Lead', is_converted: false, persisted?: true)
      allow(lead_remote).to receive(:find).with('SF_LEAD_001').and_return(lead)
      allow(lead).to receive(:school=)
      allow(lead).to receive(:city=)
      allow(lead).to receive(:country=)
      allow(lead).to receive(:self_reported_school=)
      allow(lead).to receive(:account_id=)
      allow(lead).to receive(:school_id=)
      allow(lead).to receive(:state=)
      allow(lead).to receive(:country)
      allow(lead).to receive(:save!).and_raise(StandardError, 'boom')
      expect(Sentry).to receive(:capture_message).with(/lead school update failed/)

      expect { described_class.call(user: instructor) }.not_to raise_error
    end

    it 'saves the school without the state when Salesforce rejects the state' do
      instructor.school.update!(state: 'TX', country: 'United States')
      lead = OpenStax::Salesforce::Remote::Lead.new
      allow(lead_remote).to receive(:find).with('SF_LEAD_001').and_return(lead)
      states = []
      allow(lead).to receive(:save!) do
        states << lead.state
        if states.one?
          raise Restforce::ErrorCode::FieldIntegrityException.new(
            'FIELD_INTEGRITY_EXCEPTION: bad state' \
            "\nRESPONSE: [{\"errorCode\":\"FIELD_INTEGRITY_EXCEPTION\",\"fields\":[\"State\"]}]"
          )
        end
        true
      end
      expect(Sentry).to receive(:capture_message).once.with(/rejected the state/, level: :warning)

      described_class.call(user: instructor)

      expect(states).to eq(['Texas', nil])
      expect(lead.school_id).to eq('001SCHOOL0003')
    end

    it 'raises for retry when the same failure happens in a delayed job' do
      allow(Delayed::Worker).to receive(:delay_jobs).and_return(true)
      lead = double('Lead', is_converted: false, persisted?: true)
      allow(lead_remote).to receive(:find).with('SF_LEAD_001').and_return(lead)
      allow(lead).to receive(:school=)
      allow(lead).to receive(:city=)
      allow(lead).to receive(:country=)
      allow(lead).to receive(:self_reported_school=)
      allow(lead).to receive(:account_id=)
      allow(lead).to receive(:school_id=)
      allow(lead).to receive(:state=)
      allow(lead).to receive(:country)
      allow(lead).to receive(:save!).and_raise(StandardError, 'boom')
      expect(Sentry).to receive(:capture_message).with(/lead school update failed/)

      expect { described_class.call(user: instructor) }.to raise_error(
        StandardError, /Salesforce lead school update failed for user #{instructor.id}/
      )
    end
  end

  describe 'an instructor linked to a converted Lead' do
    let(:school) { FactoryBot.create :school, salesforce_id: '001SCHOOL0004' }
    let(:instructor) do
      FactoryBot.create :user, role: :instructor, school: school, salesforce_contact_id: nil,
                                self_reported_school: 'Rice University',
                                salesforce_lead_id: 'SF_LEAD_002'
    end

    before { allow(Settings::Salesforce).to receive(:push_leads_enabled) { true } }

    it 'stores the converted contact id and records the school on the Contact' do
      lead = double('Lead', is_converted: true, converted_contact_id: 'SF_CONTACT_999')
      allow(lead_remote).to receive(:find).with('SF_LEAD_002').and_return(lead)
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('SF_CONTACT_999').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=)
        .with('Rice University (001SCHOOL0004)')
      expect(remote_contact).to receive(:save!).and_return(true)

      described_class.call(user: instructor)

      expect(instructor.reload.salesforce_contact_id).to eq('SF_CONTACT_999')
    end

    it 'never writes the Lead itself' do
      lead = double('Lead', is_converted: true, converted_contact_id: 'SF_CONTACT_999')
      allow(lead_remote).to receive(:find).with('SF_LEAD_002').and_return(lead)
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('SF_CONTACT_999').and_return(remote_contact)
      allow(remote_contact).to receive(:self_reported_school=)
      allow(remote_contact).to receive(:save!).and_return(true)
      expect(lead).not_to receive(:save!)

      described_class.call(user: instructor)
    end

    # A failed `update` still assigns in memory, which is what lets the Contact
    # write go ahead on an id the user row never kept.
    it 'reports to Sentry, but still records the school, when storing the id fails' do
      lead = double('Lead', is_converted: true, converted_contact_id: 'SF_CONTACT_999')
      allow(lead_remote).to receive(:find).with('SF_LEAD_002').and_return(lead)
      allow_any_instance_of(User).to receive(:update) do |user_instance, attrs|
        user_instance.assign_attributes(attrs)
        false
      end
      remote_contact = double('Contact')
      allow(contact_remote).to receive(:find).with('SF_CONTACT_999').and_return(remote_contact)
      expect(remote_contact).to receive(:self_reported_school=)
        .with('Rice University (001SCHOOL0004)')
      expect(remote_contact).to receive(:save!).and_return(true)
      expect(Sentry).to receive(:capture_message).with(/could not store contact SF_CONTACT_999/)

      described_class.call(user: instructor)
    end
  end

  describe 'a user with no linked Salesforce record at all' do
    let(:user) do
      FactoryBot.create :user, role: :instructor, salesforce_contact_id: nil,
                                salesforce_lead_id: nil
    end

    before do
      allow(Settings::Salesforce).to receive(:push_students_enabled) { true }
      allow(Settings::Salesforce).to receive(:push_leads_enabled) { true }
    end

    it 'does nothing and never creates a record' do
      expect(student_remote).not_to receive(:find)
      expect(contact_remote).not_to receive(:find)
      expect(lead_remote).not_to receive(:find)

      expect { described_class.call(user: user) }.not_to raise_error
    end
  end
end
