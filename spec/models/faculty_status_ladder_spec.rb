require 'rails_helper'

describe FacultyStatusLadder do
  # A literal copy of the design's rank table (spec §1), kept independent of
  # FacultyStatusLadder::RANK so this spec fails if the implementation drifts
  # from the design rather than just mirroring whatever the code happens to say.
  RANKS = {
    'no_faculty_info' => 0,
    'incomplete_signup' => 1,
    'pending_sheerid' => 2,
    'sheerid_expired' => 2,
    'sheerid_error' => 2,
    'rejected_by_sheerid' => 2,
    'pending_faculty' => 3,
    'confirmed_faculty' => 4,
    'rejected_faculty' => 4
  }.freeze

  SHEERID_RANK = 2
  TERMINAL_RANK = 4

  def self.expected_allowed(from, to, source)
    from_rank = RANKS.fetch(from)
    to_rank = RANKS.fetch(to)

    return true if from == to
    return true if to_rank > from_rank
    return false if to_rank < from_rank

    case to_rank
    when SHEERID_RANK then true
    when TERMINAL_RANK then source == :salesforce
    else false
    end
  end

  describe '.allowed?' do
    it 'refuses an unknown target status regardless of source' do
      expect(described_class.allowed?(from: 'incomplete_signup', to: 'not_a_real_status',
                                      source: :accounts)).to eq(false)
      expect(described_class.allowed?(from: 'incomplete_signup', to: 'not_a_real_status',
                                      source: :salesforce)).to eq(false)
    end

    it 'raises on an unrecognized source' do
      expect {
        described_class.allowed?(from: 'incomplete_signup', to: 'pending_sheerid', source: :webhook)
      }.to raise_error(ArgumentError)
    end

    %i[accounts salesforce].each do |source|
      context "source: #{source}" do
        RANKS.keys.each do |from|
          RANKS.keys.each do |to|
            expected = expected_allowed(from, to, source)

            it "#{from} -> #{to} is #{expected}" do
              expect(described_class.allowed?(from: from, to: to, source: source)).to eq(expected)
            end
          end
        end
      end
    end
  end
end

describe User, '#advance_faculty_status!' do
  let(:user) {
    FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE, faculty_status: User::INCOMPLETE_SIGNUP)
  }

  before { allow(OXPosthog).to receive(:log) }

  let(:event_args) do
    [user, 'educator_faculty_status_changed',
     { from: User::INCOMPLETE_SIGNUP, to: User::PENDING_SHEERID, source: 'salesforce' }]
  end

  it 'sends educator_faculty_status_changed once, after the status moves' do
    user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)

    expect(OXPosthog).to have_received(:log).once.with(*event_args)
  end

  it 'sends nothing for a later unrelated save of the same record' do
    user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)
    user.update!(first_name: 'Changed')

    expect(OXPosthog).to have_received(:log).once
  end

  it 'sends the event only when the outer transaction commits' do
    ActiveRecord::Base.transaction do
      user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)
      expect(OXPosthog).not_to have_received(:log)
    end

    expect(OXPosthog).to have_received(:log).once.with(*event_args)
  end

  it 'sends nothing when the surrounding transaction rolls back' do
    ActiveRecord::Base.transaction do
      user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)
      raise ActiveRecord::Rollback
    end
    user.update!(first_name: 'Changed')

    expect(OXPosthog).not_to have_received(:log)
  end

  it 'sends nothing when a savepoint transaction rolls back' do
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.transaction(requires_new: true) do
        user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)
        raise ActiveRecord::Rollback
      end
    end
    user.update!(first_name: 'Changed')

    expect(OXPosthog).not_to have_received(:log)
  end

  it 'still sends the change when a later savepoint on the same record rolls back' do
    ActiveRecord::Base.transaction do
      user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)
      ActiveRecord::Base.transaction(requires_new: true) do
        user.update!(first_name: 'Changed')
        raise ActiveRecord::Rollback
      end
    end

    expect(OXPosthog).to have_received(:log).once.with(*event_args)
  end

  it 'keeps the surviving change and its source when a later status change rolls back' do
    ActiveRecord::Base.transaction do
      user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)
      ActiveRecord::Base.transaction(requires_new: true) do
        user.faculty_status_source = 'admin'
        user.update!(faculty_status: User::PENDING_FACULTY)
        raise ActiveRecord::Rollback
      end
    end

    expect(OXPosthog).to have_received(:log).once.with(*event_args)
  end

  it 'sends nothing when the save raises RecordInvalid' do
    user.first_name = nil
    user.last_name = nil
    user.username = nil

    expect {
      user.advance_faculty_status!(User::PENDING_SHEERID, source: :salesforce)
    }.to raise_error(ActiveRecord::RecordInvalid)
    user.reload.update!(first_name: 'Changed')

    expect(OXPosthog).not_to have_received(:log)
  end

  it 'does not send educator_faculty_status_changed for a refused downgrade' do
    user.update_column(:faculty_status, User::CONFIRMED_FACULTY)

    user.advance_faculty_status!(User::INCOMPLETE_SIGNUP, source: :accounts)

    expect(OXPosthog).not_to have_received(:log).with(user, 'educator_faculty_status_changed', anything)
  end

  it 'does not send educator_faculty_status_changed when the status is unchanged' do
    user.advance_faculty_status!(User::INCOMPLETE_SIGNUP, source: :accounts)

    expect(OXPosthog).not_to have_received(:log).with(user, 'educator_faculty_status_changed', anything)
  end

  it 'applies an allowed move and logs faculty_status_advanced' do
    result = user.advance_faculty_status!(
      User::PENDING_SHEERID, source: :accounts, event_data: { verification_id: 'v1' }
    )

    expect(result).to eq(true)
    expect(user.reload.faculty_status).to eq(User::PENDING_SHEERID)

    log = SecurityLog.find_by!(event_type: :faculty_status_advanced, user: user)
    expect(log.event_data).to include(
      'from' => User::INCOMPLETE_SIGNUP, 'to' => User::PENDING_SHEERID,
      'source' => 'accounts', 'verification_id' => 'v1'
    )
  end

  it 'refuses a downgrade and logs faculty_status_downgrade_refused' do
    user.update!(faculty_status: User::CONFIRMED_FACULTY)

    result = user.advance_faculty_status!(User::INCOMPLETE_SIGNUP, source: :accounts)

    expect(result).to eq(false)
    expect(user.reload.faculty_status).to eq(User::CONFIRMED_FACULTY)

    log = SecurityLog.find_by!(event_type: :faculty_status_downgrade_refused, user: user)
    expect(log.event_data).to include(
      'from' => User::CONFIRMED_FACULTY, 'to' => User::INCOMPLETE_SIGNUP, 'source' => 'accounts'
    )
    expect(SecurityLog.where(event_type: :faculty_status_advanced, user: user)).to be_empty
  end

  it 'clears is_educator_pending_cs_verification when reaching a terminal status' do
    user.update!(faculty_status: User::PENDING_FACULTY, is_educator_pending_cs_verification: true)

    user.advance_faculty_status!(User::CONFIRMED_FACULTY, source: :salesforce)

    user.reload
    expect(user.faculty_status).to eq(User::CONFIRMED_FACULTY)
    expect(user.is_educator_pending_cs_verification).to eq(false)
  end

  it 'is a no-op that returns true and logs nothing when the status is unchanged' do
    user.update!(faculty_status: User::INCOMPLETE_SIGNUP)

    result = user.advance_faculty_status!(User::INCOMPLETE_SIGNUP, source: :accounts)

    expect(result).to eq(true)
    expect(SecurityLog.where(user: user,
                             event_type: [:faculty_status_advanced,
                                          :faculty_status_downgrade_refused])).to be_empty
  end
end

describe User, 'educator_faculty_status_changed for every committed change' do
  let(:user) { FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE, faculty_status: User::INCOMPLETE_SIGNUP) }

  before { allow(OXPosthog).to receive(:log) }

  it 'sends nothing when a user is created' do
    FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE, faculty_status: User::PENDING_FACULTY)

    expect(OXPosthog).not_to have_received(:log).with(anything, 'educator_faculty_status_changed', anything)
  end

  it 'sends a plain change with a nil source' do
    user.update!(faculty_status: User::PENDING_FACULTY)

    expect(OXPosthog).to have_received(:log).once.with(
      user, 'educator_faculty_status_changed',
      from: User::INCOMPLETE_SIGNUP, to: User::PENDING_FACULTY, source: nil
    )
  end

  it 'sends nothing when other columns change but faculty_status does not' do
    user.update!(first_name: 'Changed')

    expect(OXPosthog).not_to have_received(:log)
  end

  it 'sends one event with the first from and the final to for two changes in a transaction' do
    ActiveRecord::Base.transaction do
      user.update!(faculty_status: User::PENDING_SHEERID)
      user.update!(faculty_status: User::PENDING_FACULTY)
    end

    expect(OXPosthog).to have_received(:log).once.with(
      user, 'educator_faculty_status_changed',
      from: User::INCOMPLETE_SIGNUP, to: User::PENDING_FACULTY, source: nil
    )
  end

  it 'sends nothing when the status changes and changes back in one transaction' do
    ActiveRecord::Base.transaction do
      user.update!(faculty_status: User::PENDING_FACULTY)
      user.update!(faculty_status: User::INCOMPLETE_SIGNUP)
    end

    expect(OXPosthog).not_to have_received(:log)
  end

  it 'does not carry a source over to a later change' do
    user.faculty_status_source = 'admin'
    user.update!(faculty_status: User::PENDING_FACULTY)
    user.update!(faculty_status: User::REJECTED_FACULTY)

    expect(OXPosthog).to have_received(:log).with(user, 'educator_faculty_status_changed', hash_including(source: 'admin')).once
    expect(OXPosthog).to have_received(:log).with(user, 'educator_faculty_status_changed', hash_including(source: nil)).once
  end
end

