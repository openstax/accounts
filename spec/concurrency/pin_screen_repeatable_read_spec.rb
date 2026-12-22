require 'rails_helper'

# Production Postgres defaults to repeatable read; the dev and test databases do
# not. Under repeatable read a statement that waited on another transaction's row
# lock raises a serialization failure when that transaction commits, and only
# ActiveRecord::Base.transaction retries it. These specs reproduce the double
# submit with real connections, so they cannot run inside transactional fixtures.
#
# The hooks and state below need before(:all) and instance variables because the
# group has to step out of spec_helper's group-wide DatabaseCleaner transaction.
# rubocop:disable RSpec/BeforeAfterAll, RSpec/InstanceVariable, RSpec/DescribeClass
RSpec.describe 'PIN screen writes under repeatable read' do
  self.use_transactional_tests = false

  let(:holder) { ActiveRecord::Base.connection }
  let(:created) { [] }
  let(:isolation_sql) do
    'SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL'
  end
  let(:lock_wait_sql) do
    "SELECT 1 FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND wait_event_type = 'Lock' " \
      'AND datname = current_database()'
  end

  # Rows created inside spec_helper's DatabaseCleaner transaction are invisible
  # to a second connection, so step out for this group and hand the transaction
  # back for the global cleanup hook.
  before(:all) do
    DatabaseCleaner.clean
  end

  after(:all) do
    DatabaseCleaner.start
  end

  before do
    holder.execute("#{isolation_sql} REPEATABLE READ")
  end

  after do
    holder.execute('ROLLBACK') if @holding
    holder.execute('RESET default_transaction_isolation')
    @observer&.close
    created.reverse_each(&:delete)
  end

  # pg_stat_activity is frozen for the length of a transaction, so the holder
  # connection cannot be the one that watches for the lock wait.
  def lock_waiting?
    @observer ||= PG.connect(observer_config)
    @observer.exec(lock_wait_sql).ntuples.positive?
  end

  def observer_config
    ActiveRecord::Base.connection_db_config.configuration_hash
                      .slice(:host, :port, :user, :password).merge(dbname: holder.current_database)
  end

  def create_failure(length)
    reference = "race-#{SecureRandom.hex(4)}"
    SequentialFailure.confirm_by_pin.create!(reference: reference, length: length).tap do |row|
      created << row
    end
  end

  def hold_lock(sql)
    holder.execute('BEGIN')
    @holding = true
    holder.execute(sql)
  end

  def release_lock
    holder.execute('COMMIT')
    @holding = false
  end

  def start_blocked_worker(&block)
    Thread.new do
      Thread.current.report_on_exception = false
      ActiveRecord::Base.connection_pool.with_connection do |conn|
        conn.execute("#{isolation_sql} REPEATABLE READ")
        begin
          block.call
        ensure
          conn.execute('RESET default_transaction_isolation')
        end
      end
    end
  end

  def wait_for_lock_wait(worker)
    deadline = Time.now + 10
    sleep 0.05 until lock_waiting? || !worker.alive? || Time.now > deadline
    worker.value unless worker.alive?
    raise 'worker never blocked on the row lock' unless lock_waiting?
  end

  def run_blocked(&block)
    worker = start_blocked_worker(&block)
    wait_for_lock_wait(worker)
    release_lock
    worker.value
  end

  it 'counts an attempt that lost the row lock to another request' do
    failure = create_failure(0)
    hold_lock("UPDATE sequential_failures SET length = length + 1 WHERE id = #{failure.id}")

    mine = SequentialFailure.confirm_by_pin.find_or_initialize_by(reference: failure.reference)
    run_blocked do
      mine.increment!
    end

    expect([mine.length, failure.reload.length]).to eq [2, 2]
  end

  it 'resets the counter when it lost the row lock to another request' do
    failure = create_failure(5)
    hold_lock("UPDATE sequential_failures SET length = length + 1 WHERE id = #{failure.id}")

    mine = SequentialFailure.find(failure.id)
    run_blocked do
      mine.reset!
    end

    expect(failure.reload.length).to eq 0
  end

  it 'reports a duplicate resend as too soon instead of raising' do
    user = FactoryBot.create(:user, state: 'unverified')
    email = FactoryBot.create(:email_address, user: user, verified: false)
    created << user.school << user << email
    email.update_column(:confirmation_sent_at, nil)
    hold_lock(
      "UPDATE #{EmailAddress.table_name} SET confirmation_sent_at = NOW() WHERE id = #{email.id}"
    )

    claimed = run_blocked { Newflow::ResendSignupEmail.new.send(:claim_send, email) }

    expect(claimed).to be(false)
  end
end
# rubocop:enable RSpec/BeforeAfterAll, RSpec/InstanceVariable, RSpec/DescribeClass
