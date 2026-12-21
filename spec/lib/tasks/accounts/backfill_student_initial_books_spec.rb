require 'rails_helper'
require 'rake'

describe 'accounts:backfill_student_initial_books' do
  include_context 'rake'

  let(:student_remote) { OpenStax::Salesforce::Remote::Student }
  let(:sfdc_client) { double('sfdc client') }
  let(:psychology_url) { 'https://openstax.org/books/psychology-2e/pages/1-introduction' }

  let!(:linked) { FactoryBot.create :user, role: :student, salesforce_student_id: 'a0C000000000001AAA' }
  let!(:already_set) { FactoryBot.create :user, role: :student, salesforce_student_id: 'a0C000000000002AAA' }
  let!(:unresolvable) { FactoryBot.create :user, role: :student, salesforce_student_id: 'a0C000000000003AAA' }
  let!(:no_log) { FactoryBot.create :user, role: :student, salesforce_student_id: 'a0C000000000004AAA' }
  let!(:unlinked) { FactoryBot.create :user, role: :student, salesforce_student_id: nil }

  before do
    [[linked, psychology_url], [already_set, psychology_url],
     [unresolvable, 'https://openstax.org/books/nope/pages/1'], [unlinked, psychology_url]].each do |user, redirect|
      FactoryBot.create :security_log, user: user, event_type: :student_signed_up, event_data: { 'redirect' => redirect }
    end
    FactoryBot.create :security_log, user: linked, event_type: :student_signed_up,
      event_data: { 'redirect' => 'https://openstax.org/books/nope/pages/1' }, created_at: 1.hour.from_now

    book = double(id: 'a0B000000000001', name: 'Psychology', osc_url: nil)
    allow(OpenStax::Salesforce::Remote::Book).to receive(:all)
      .and_return(instance_double(ActiveForce::ActiveQuery, to_a: [book]))
    allow_any_instance_of(FetchBookData).to receive(:abbreviations_by_slug)
      .and_return('psychology-2e' => 'Psychology')
    allow(student_remote).to receive(:sfdc_client).and_return(sfdc_client)
    allow(sfdc_client).to receive(:limits).and_return(limits(remaining: 200_000))
    allow(sfdc_client).to receive(:query) do |soql|
      expect(soql).to include('Initial_Book__c = null')
      [{ 'Id' => 'a0C000000000001AAA' }]
    end
  end

  def limits(remaining:)
    { 'DailyApiRequests' => { 'Max' => 275_000, 'Remaining' => remaining } }
  end

  around do |example|
    originals = %w[DRY_RUN MAX_UPDATES API_FLOOR].to_h { |key| [key, ENV[key]] }
    example.run
    originals.each { |key, value| ENV[key] = value }
  end

  it 'writes Initial_Book__c only where it is empty in Salesforce' do
    batch = double('batch')
    expect(batch).to receive(:update).with('Student__c', Id: 'a0C000000000001AAA', Initial_Book__c: 'a0B000000000001')
    expect(batch).not_to receive(:update).with('Student__c', hash_including(Id: 'a0C000000000002AAA'))
    allow(sfdc_client).to receive(:batch).and_yield(batch).and_return([{ 'statusCode' => 204 }])

    stats = nil
    expect { stats = BackfillStudentInitialBooks.call }.not_to raise_error
    expect(stats.to_h).to include(candidates: 3, resolvable: 2, already_set_or_missing: 1, updated: 1, failures: 0)
  end

  it 'writes nothing on a dry run and reports per-book counts' do
    ENV['DRY_RUN'] = 'true'
    expect(sfdc_client).not_to receive(:batch)

    expect { subject.invoke }.to output(/DRY RUN.*updated:\s+0.*Psychology: 1/m).to_stdout
  end

  it 'counts failures and reports them to Sentry once' do
    batch = double('batch', update: nil)
    allow(sfdc_client).to receive(:batch).and_yield(batch).and_return([{ 'statusCode' => 400, 'result' => [] }])
    expect(Sentry).to receive(:capture_message).once

    stats = BackfillStudentInitialBooks.call
    expect(stats.to_h).to include(updated: 0, failures: 1)
  end

  it 'counts a failed Salesforce lookup as failures without raising' do
    allow(sfdc_client).to receive(:query).and_raise(StandardError, 'boom')
    allow(Sentry).to receive(:capture_exception)

    expect(BackfillStudentInitialBooks.call.failures).to eq 2
  end

  it 'prints the API headroom and whether the run fits on a dry run' do
    ENV['DRY_RUN'] = 'true'
    allow(sfdc_client).to receive(:limits).and_return(limits(remaining: 110_000))

    output = capture_stdout { subject.invoke }
    expect(output).to include('API requests spent by this run:                  2')
    expect(output).to include('110000 remaining of 275000; floor 100000; headroom 10000.')
    expect(output).to include('Would write 1 (about 3 requests with lookups); cap 50000.')
    expect(output).to include('Fits under headroom: yes. Fits under cap: yes.')
  end

  it 'says a dry run does not fit when the headroom is smaller than the writes' do
    ENV['DRY_RUN'] = 'true'
    allow(sfdc_client).to receive(:limits).and_return(limits(remaining: 100_000))

    expect { subject.invoke }.to output(/Fits under headroom: NO/).to_stdout
  end

  it 'aborts before doing anything when MAX_UPDATES or API_FLOOR is not an integer' do
    %w[MAX_UPDATES API_FLOOR].each do |name|
      ENV[name] = '5k'
      expect(BackfillStudentInitialBooks).not_to receive(:call)
      expect { subject.invoke }.to raise_error(SystemExit).and output(/#{name} must be a non-negative integer/).to_stderr
      ENV[name] = nil
      subject.reenable
    end
  end

  it 'reports why a real run stopped and that a rerun continues' do
    batch = double('batch', update: nil)
    allow(sfdc_client).to receive(:batch).and_yield(batch).and_return([{ 'statusCode' => 204 }])

    expect { subject.invoke }.to output(/Stopped because: finished.*picks up where this run left off/m).to_stdout
  end

  describe BackfillStudentInitialBooks do
    before do
      (5..7).each do |n|
        user = FactoryBot.create :user, role: :student, salesforce_student_id: "a0C00000000000#{n}AAA"
        FactoryBot.create :security_log, user: user, event_type: :student_signed_up, event_data: { 'redirect' => psychology_url }
      end
      allow(sfdc_client).to receive(:query) do |soql|
        soql.scan(/'(a0C\w+)'/).flatten.map { |id| { 'Id' => id } }
      end
      allow(sfdc_client).to receive(:batch) do |&block|
        updates = []
        recorder = double('batch')
        allow(recorder).to receive(:update) { |*args| updates << args }
        block.call(recorder)
        updates.map { { 'statusCode' => 204 } }
      end
    end

    it 'stops at MAX_UPDATES and says so' do
      stats = described_class.call(max_updates: 2, api_floor: 0)

      expect(stats.stop_reason).to eq :max_updates
      expect(stats.updated).to eq 2
    end

    it 'does not write at all when the floor is already reached' do
      allow(sfdc_client).to receive(:limits).and_return(limits(remaining: 100_000))
      expect(sfdc_client).not_to receive(:batch)

      stats = described_class.call(api_floor: 100_000)

      expect(stats.stop_reason).to eq :api_floor
      expect(stats.updated).to eq 0
    end

    it 'stops mid-run when a fresh limits read is under the floor' do
      stub_const('BackfillStudentInitialBooks::LIMITS_CHECK_INTERVAL', 2)
      stub_const('BackfillStudentInitialBooks::WRITE_BATCH_SIZE', 1)
      reads = [limits(remaining: 100_010), limits(remaining: 100_000)]
      allow(sfdc_client).to receive(:limits) { reads.size > 1 ? reads.shift : reads.first }

      stats = described_class.call(api_floor: 100_000)

      expect(stats.stop_reason).to eq :api_floor
      expect(stats.updated).to be < 5
    end

    it 'fails closed when the limits read fails' do
      allow(sfdc_client).to receive(:limits).and_raise(StandardError, 'boom')
      expect(sfdc_client).not_to receive(:query)
      expect(sfdc_client).not_to receive(:batch)

      expect(described_class.call.stop_reason).to eq :limits_unreadable
    end

    it 'fails closed when a mid-run limits read fails' do
      stub_const('BackfillStudentInitialBooks::LIMITS_CHECK_INTERVAL', 2)
      stub_const('BackfillStudentInitialBooks::WRITE_BATCH_SIZE', 1)
      calls = 0
      allow(sfdc_client).to receive(:limits) do
        calls += 1
        raise StandardError, 'boom' if calls > 1

        limits(remaining: 250_000)
      end

      stats = described_class.call
      expect(stats.stop_reason).to eq :limits_unreadable
      expect(stats.updated).to be < 5
    end
  end

  def capture_stdout
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end
end
