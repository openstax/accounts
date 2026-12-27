require 'rails_helper'

describe UpdateSelfReportedSchool, type: :routine do
  let(:school) { FactoryBot.create :school, name: 'Rice University' }
  let(:user)   { FactoryBot.create :user, self_reported_school: 'Old School' }

  it 'links the School and copies its name when one is picked' do
    described_class.call(user: user, school_name: 'Rice', school_id: school.id)

    expect(user.reload.school).to eq school
    expect(user.self_reported_school).to eq 'Rice University'
  end

  it 'keeps typed text with no link when no school is picked' do
    user.update!(school: school)

    described_class.call(user: user, school_name: 'Hogwarts Academy', school_id: '')

    expect(user.reload.school).to be_nil
    expect(user.self_reported_school).to eq 'Hogwarts Academy'
  end

  # CreateOrUpdateSalesforceLead links the Find Me A Home placeholder when a
  # user has no school, so it can arrive back as the form's prefilled school_id.
  it 'does not report the fallback placeholder as the user school name' do
    fallback = FactoryBot.create :school, name: 'Find Me A Home'
    user.update!(self_reported_school: 'Hogwarts Academy')

    described_class.call(user: user, school_name: 'Hogwarts Academy', school_id: fallback.id)

    expect(user.reload.self_reported_school).to eq 'Hogwarts Academy'
  end

  it 'clears the school when the name is blank' do
    user.update!(school: school)

    described_class.call(user: user, school_name: '', school_id: nil)

    expect(user.reload.school).to be_nil
    expect(user.self_reported_school).to be_nil
  end

  # A stale id can only come from a school deleted between the lookup and the
  # save; the typed name is still the user's answer, so keep it.
  it 'falls back to the typed name when the school id is unknown' do
    described_class.call(
      user: user, school_name: 'Somewhere', school_id: School.maximum(:id).to_i + 1
    )

    expect(user.reload.school).to be_nil
    expect(user.self_reported_school).to eq 'Somewhere'
  end

  describe 'free text with no autocomplete pick' do
    it 'links a School that fuzzy-matches, but keeps the typed text' do
      school

      described_class.call(user: user, school_name: 'Ricee University', school_id: nil)

      expect(user.reload.school).to eq school
      expect(user.self_reported_school).to eq 'Ricee University'
    end

    it 'leaves the school nil when nothing matches' do
      school

      described_class.call(user: user, school_name: 'Hogwarts School of Witchcraft', school_id: nil)

      expect(user.reload.school).to be_nil
      expect(user.self_reported_school).to eq 'Hogwarts School of Witchcraft'
    end
  end

  describe 'an educator linked to a Salesforce Contact' do
    let(:current_school) { FactoryBot.create :school, name: 'Houston City College' }
    let(:educator) do
      FactoryBot.create :user, role: :instructor, salesforce_contact_id: '003CONTACT',
                               school: current_school, self_reported_school: current_school.name
    end

    def report(name, id = nil)
      described_class.call(user: educator, school_name: name, school_id: id)
      educator.reload
    end

    it 'keeps the school on file and records the change as a request' do
      report('Rice', school.id)

      expect(educator).to be_school_change_pending
      expect(educator.school).to eq current_school
      expect(educator.requested_school).to eq school
      expect(educator.self_reported_school).to eq 'Rice University'
      expect(educator.most_accurate_school_name).to eq 'Houston City College'
    end

    it 'records a request for a school we do not know' do
      report('Hogwarts Academy')

      expect(educator).to be_school_change_pending
      expect(educator.requested_school).to be_nil
      expect(educator.self_reported_school).to eq 'Hogwarts Academy'
    end

    it 'never requests the placeholder school' do
      placeholder = FactoryBot.create :school, name: 'Find Me A Home'
      report('Hogwarts Academy', placeholder.id)

      expect(educator).to be_school_change_pending
      expect(educator.requested_school).to be_nil
    end

    it 'withdraws the request when they go back to the school on file' do
      report('Rice', school.id)
      report(current_school.name, current_school.id)

      expect(educator).not_to be_school_change_pending
      expect(educator.requested_school).to be_nil
    end

    it 'keeps the school on file, with no request, when the field is emptied' do
      report('')

      expect(educator).not_to be_school_change_pending
      expect(educator.school).to eq current_school
      expect(educator.self_reported_school).to be_nil
    end

    it 'does not push a request that is repeated' do
      report('Rice', school.id)
      expect(PushUserSchoolToSalesforce).not_to receive(:perform_later)

      expect { report('Rice', school.id) }.not_to change(educator, :school_change_requested_at)
    end

    it 'pushes a request for the unmatched answer already on file' do
      educator.update!(school: nil, self_reported_school: 'Hogwarts Academy')
      expect(PushUserSchoolToSalesforce).to receive(:perform_later).with(user: educator)

      report('Hogwarts Academy')

      expect(educator).to be_school_change_pending
    end

    it 'does not push that request a second time' do
      educator.update!(school: nil, self_reported_school: 'Hogwarts Academy')
      report('Hogwarts Academy')
      expect(PushUserSchoolToSalesforce).not_to receive(:perform_later)

      report('Hogwarts Academy')
    end

    it 'marks each new answer as not yet sent' do
      report('Rice', school.id)
      educator.update!(school_change_pushed_at: Time.current)

      report('Hogwarts Academy')

      expect(educator.school_change_pushed_at).to be_nil
    end

    # The sync puts the old School back under an unchanged self-reported name.
    it 'pushes when only the School behind the same name differs' do
      educator.update!(self_reported_school: school.name)
      expect(PushUserSchoolToSalesforce).to receive(:perform_later).with(user: educator)

      report(school.name, school.id)
    end
  end

  it 'applies a change at once for a student, even one with a Contact id' do
    user.update!(role: :student, salesforce_contact_id: '003CONTACT')

    described_class.call(user: user, school_name: 'Rice', school_id: school.id)

    expect(user.reload.school).to eq school
    expect(user).not_to be_school_change_pending
  end

  describe 'pushing the change to Salesforce' do
    it 'enqueues PushUserSchoolToSalesforce when the school actually changes' do
      expect(PushUserSchoolToSalesforce).to receive(:perform_later).with(user: user)

      described_class.call(user: user, school_name: 'Rice', school_id: school.id)
    end

    it 'does not enqueue anything on a no-op save' do
      user.update!(school: school, self_reported_school: school.name)
      expect(PushUserSchoolToSalesforce).not_to receive(:perform_later)

      described_class.call(user: user, school_name: school.name, school_id: school.id)
    end

    # `save` returning false with no errors on the record isn't a state
    # ActiveRecord can produce, so the save is stubbed to fail the way a real
    # validation failure would: populating `errors` before returning false.
    it 'does not enqueue anything when the save fails' do
      allow_any_instance_of(User).to receive(:save) do |record|
        record.errors.add(:base, 'stubbed failure')
        false
      end
      expect(PushUserSchoolToSalesforce).not_to receive(:perform_later)

      result = described_class.call(user: user, school_name: 'Rice', school_id: school.id)

      expect(result.errors).not_to be_empty
    end

    # perform_later only enqueues in specs (ActiveJob::TestHelper swaps in the
    # test adapter), so asserting the push actually runs needs
    # perform_enqueued_jobs -- otherwise this would pass vacuously.
    it 'actually runs the push once the enqueued job is performed' do
      expect_any_instance_of(PushUserSchoolToSalesforce).to receive(:exec).with(user: user)

      perform_enqueued_jobs do
        described_class.call(user: user, school_name: 'Rice', school_id: school.id)
      end
    end
  end
end
