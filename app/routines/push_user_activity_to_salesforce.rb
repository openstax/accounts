# Nightly sync of students' picked schools and both students' and
# instructors' login/last-seen activity and external ids to
# Salesforce. Pseudonymous by design: no name or email is ever sent.
#
# Six bounded passes. Passes 1-5 are backed by partial indexes on users;
# pass 6 starts from external_ids (indexed on user_id):
#   1. link/create -- runs once per student. Resolves or creates the
#      Student__c (Name = accounts UUID, School__c = school's Salesforce
#      Account id, Last_Account_Login_Date__c = most recent login), stamps its
#      Salesforce id onto the user, and records the first known login date.
#   2. student login refresh -- recurring. Updates only
#      Last_Account_Login_Date__c on students already linked, straight from the
#      stored Salesforce id, with no SOQL lookup. Never creates a Student__c:
#      a student who never finishes pass 1 must not gain a record whose only
#      content is a login date.
#   3. instructor login refresh -- recurring. Same as pass 2 but for
#      instructors' Contact records, keyed by the salesforce_contact_id
#      already linked elsewhere (lead conversion, profile sync). Never
#      creates or otherwise touches a Contact -- Last_Account_Login_Date__c is
#      the only field this pass writes there.
#   4. last-seen refresh -- recurring, both populations under one flag.
#      Writes Last_Website_Visit__c, creating nothing, like passes 2 and 3.
#      Its halves stamp separate columns because one user can hold both
#      links: an educator who switches to the student role keeps the Contact
#      their lead converted into, and a shared column would let the student
#      half suppress the Contact half.
#   5. student signup date -- once per linked student, after the link steps so
#      new links get theirs the same night. Writes Signup_Date__c (the user's
#      created_at, UTC date), creating nothing. Capped per run, newest signups
#      first, so the first nights drain the backlog without starving the
#      passes that follow.
#   6. external id refresh -- recurring, both populations under one flag.
#      Writes the user's most recently added external id to External_ID__c,
#      creating nothing. Each half records the id it sent, separately for the
#      same reason as pass 4.
#
# Between passes 1 and 2, a link-only step attaches Student__c records that
# something else created (the Assignable loader, Name = accounts UUID) to
# their users, so those students get dates in the same run. It scans records
# created since the students_linked_through watermark and only fills a NULL
# salesforce_student_id: duplicate Student__c records exist per UUID, and a
# user already linked must never be re-pointed.
#
# A 404 / missing-record answer on passes 2-6 (the Contact or Student__c was
# merged or deleted) unlinks the user -- id and stamps cleared -- so the next
# link/sync can re-resolve the record. Any other failure is reported once per
# pass, not once per user.
class PushUserActivityToSalesforce
  BATCH_SIZE = 250
  LOOKUP_CHUNK_SIZE = 200
  MISSING_RECORD_ERROR_CODES = %w[INVALID_CROSS_REFERENCE_KEY ENTITY_IS_DELETED NOT_FOUND].freeze
  MAX_REPORTED_FAILURES = 20
  LINK_PAGE_SIZE = 2000
  LINK_WATERMARK_OVERLAP = 15.minutes
  LINK_LOOKBACK = 30.days
  SIGNUP_DATE_MAX_PER_RUN = 50_000
  UUID_REGEX = ReconcileSalesforceStudentIds::UUID_REGEX

  STUDENT_REFRESH_STAMPS = %i[
    salesforce_student_last_seen_pushed_at salesforce_student_pushed_external_id salesforce_student_signup_pushed_at
  ].freeze
  STUDENT_UNLINK_COLUMNS = [
    :salesforce_student_id, :salesforce_student_pushed_at, *STUDENT_REFRESH_STAMPS
  ].freeze
  CONTACT_UNLINK_COLUMNS = [:salesforce_contact_id, *User::SALESFORCE_CONTACT_PUSH_STAMPS].freeze

  # Same order as User#latest_external_id.
  LATEST_EXTERNAL_ID = <<~SQL.squish.freeze
    (SELECT external_ids.external_id FROM external_ids WHERE external_ids.user_id = users.id
     ORDER BY external_ids.created_at DESC, external_ids.id DESC LIMIT 1)
  SQL

  PASSES = {
    student_login: {
      object: 'Student__c', id_column: :salesforce_student_id, unlink_columns: STUDENT_UNLINK_COLUMNS,
      stamp_column: :salesforce_student_pushed_at, stamp_value: :last_signed_in_at
    },
    contact_login: {
      object: 'Contact', id_column: :salesforce_contact_id, unlink_columns: CONTACT_UNLINK_COLUMNS,
      stamp_column: :salesforce_contact_login_pushed_at, stamp_value: :last_signed_in_at
    },
    student_last_seen: {
      object: 'Student__c', id_column: :salesforce_student_id, unlink_columns: STUDENT_UNLINK_COLUMNS,
      stamp_column: :salesforce_student_last_seen_pushed_at, stamp_value: :last_seen_at
    },
    student_signup: {
      object: 'Student__c', id_column: :salesforce_student_id, unlink_columns: STUDENT_UNLINK_COLUMNS,
      stamp_column: :salesforce_student_signup_pushed_at, stamp_value: :created_at
    },
    contact_last_seen: {
      object: 'Contact', id_column: :salesforce_contact_id, unlink_columns: CONTACT_UNLINK_COLUMNS,
      stamp_column: :salesforce_contact_last_seen_pushed_at, stamp_value: :last_seen_at
    },
    student_external_id: {
      object: 'Student__c', id_column: :salesforce_student_id, unlink_columns: STUDENT_UNLINK_COLUMNS,
      stamp_column: :salesforce_student_pushed_external_id,
      stamp_value: ->(user) { user.latest_external_id.external_id }
    },
    contact_external_id: {
      object: 'Contact', id_column: :salesforce_contact_id, unlink_columns: CONTACT_UNLINK_COLUMNS,
      stamp_column: :salesforce_contact_pushed_external_id,
      stamp_value: ->(user) { user.latest_external_id.external_id }
    }
  }.freeze

  # Keeps a running count but only the first MAX_REPORTED_FAILURES responses:
  # a widespread Salesforce error would otherwise retain one Restforce::Mash
  # per affected user for the length of the pass.
  class FailureTally
    attr_reader :count, :samples

    def initialize
      @count = 0
      @samples = []
    end

    def add(user_id, result)
      @count += 1
      @samples << { user_id: user_id, result: result } if @samples.size < MAX_REPORTED_FAILURES
    end

    def empty?
      @count.zero?
    end
  end

  def self.call
    new.call
  end

  def call
    if Settings::Salesforce.push_students_enabled
      link_and_create_students
      link_new_salesforce_students
      sync_student_login_dates
      sync_student_signup_dates
    end

    sync_contact_login_dates if Settings::Salesforce.push_contact_logins_enabled

    if Settings::Salesforce.push_last_seen_enabled
      # push_students_enabled stays the single kill switch for all Student__c
      # writes, as it is for passes 1 and 2.
      sync_student_last_seen_dates if Settings::Salesforce.push_students_enabled
      sync_contact_last_seen_dates
    end

    if Settings::Salesforce.push_external_ids_enabled
      sync_student_external_ids if Settings::Salesforce.push_students_enabled
      sync_contact_external_ids
    end
  end

  private

  # School.not_placeholder is applied via the schools join rather than on
  # users, so the users-only partial index still drives the scan; a
  # placeholder-school student is left unstamped, same as a school with no
  # salesforce_id, so they're picked up once they get a real school.
  def link_and_create_students
    User.student
        .where.not(school_id: nil)
        .where(salesforce_student_pushed_at: nil)
        .joins(:school).merge(School.not_placeholder)
        .preload(:school)
        .find_in_batches(batch_size: BATCH_SIZE) do |users|
      linkable_users = users.select { |user| user.school&.salesforce_id.present? }

      begin
        students_by_uuid = fetch_students_by_uuid(linkable_users.map(&:uuid))
      rescue StandardError => e
        # The lookup covers the whole chunk, so a failure here can't be
        # pinned to one student -- leave the chunk unstamped for a retry
        # rather than risk creating duplicates on an unresolved lookup.
        Sentry.capture_exception(e)
        next
      end

      linkable_users.each do |user|
        link_or_create(user, student_for(user, students_by_uuid[user.uuid]))
      end
    end
  end

  # One SOQL query per chunk of uuids instead of one per student. Every
  # record per uuid, lowest Id first: the Assignable loader creates several.
  def fetch_students_by_uuid(uuids)
    return {} if uuids.empty?

    uuids.each_slice(LOOKUP_CHUNK_SIZE).each_with_object({}) do |chunk, map|
      OpenStax::Salesforce::Remote::Student.where(name: chunk).order('Id').each do |student|
        (map[student.name] ||= []) << student
      end
    end
  end

  # Keeps a link the user already has while that record exists, and otherwise
  # takes the lowest Id, as link_new_salesforce_students does -- so a student
  # never moves between duplicates and splits their data across them.
  def student_for(user, students)
    return if students.blank?

    students.find { |student| student.id == user.salesforce_student_id } || students.first
  end

  def link_or_create(user, student)
    sf_school_id = user.school.salesforce_id
    login = login_date(user)

    if student.nil?
      student = OpenStax::Salesforce::Remote::Student.new(
        name: user.uuid,
        school_id: sf_school_id,
        initial_book_id: initial_book_resolver.book_id_for(user),
        last_account_login_date: login
      )
      student.save!
    else
      # Never overwrite values already set in Salesforce: an Assignable
      # LMS-derived school beats a signup-form pick, and an already-recorded
      # initial book beats a re-derived one. Only fill in blanks. The login
      # date isn't subject to that rule -- it always reflects our own record.
      changed = false

      if student.school_id.blank?
        student.school_id = sf_school_id
        changed = true
      end

      if student.initial_book_id.blank? && (book_id = initial_book_resolver.book_id_for(user)).present?
        student.initial_book_id = book_id
        changed = true
      end

      if login.present?
        student.last_account_login_date = login
        changed = true
      end

      student.save! if changed
    end

    user.update_columns(link_columns(user, student))
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # update_columns skips User's save hooks, so a student whose linked record
  # is gone drops its stamps here. The login date needs no reset:
  # link_or_create has just sent it to the new record.
  def link_columns(user, student)
    columns = { salesforce_student_id: student.id, salesforce_student_pushed_at: Time.current }
    return columns if user.salesforce_student_id.blank? || user.salesforce_student_id == student.id

    columns.merge(STUDENT_REFRESH_STAMPS.index_with(nil))
  end

  def link_new_salesforce_students
    run_started_at = Time.current
    watermark = Settings::Salesforce.students_linked_through
    since = watermark ? watermark - LINK_WATERMARK_OVERLAP : LINK_LOOKBACK.ago
    scanned = 0
    linked = 0
    after_id = nil

    loop do
      page = fetch_created_students(since: since, after_id: after_id)
      scanned += page.size
      linked += link_students_by_uuid(page)
      break if page.size < LINK_PAGE_SIZE

      after_id = page.last.id
    end

    Settings::Salesforce.students_linked_through = run_started_at
    Rails.logger.info(
      "[PushUserActivityToSalesforce] student link: scanned #{scanned} Student__c, linked #{linked} users"
    )
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  def fetch_created_students(since:, after_id:)
    student_created_batch_query(since: since, after_id: after_id).to_a
  end

  def student_created_batch_query(since:, after_id: nil)
    query = OpenStax::Salesforce::Remote::Student
            .select(:id, :name)
            .where("CreatedDate >= #{since.utc.iso8601}")
    query = query.where('Id > ?', after_id) if after_id.present?
    query.order('Id').limit(LINK_PAGE_SIZE)
  end

  # First (lowest Id) record per uuid wins, and the compare-and-set on a NULL
  # id means an existing link is never overwritten.
  def link_students_by_uuid(students)
    id_by_uuid = {}
    students.each do |student|
      next unless student.name.to_s.match?(UUID_REGEX)

      id_by_uuid[student.name.downcase] ||= student.id
    end

    return 0 if id_by_uuid.empty?

    connection = User.connection
    values = id_by_uuid.map do |uuid, salesforce_id|
      "(#{connection.quote(uuid)}, #{connection.quote(salesforce_id)})"
    end.join(', ')
    table = connection.quote_table_name(User.table_name)

    connection.update(<<~SQL.squish)
      UPDATE #{table}
      SET salesforce_student_id = links.salesforce_student_id
      FROM (VALUES #{values}) AS links(uuid, salesforce_student_id)
      WHERE #{table}.uuid = links.uuid::uuid
        AND #{table}.salesforce_student_id IS NULL
    SQL
  end

  # A NULL salesforce_student_pushed_at means the link came from
  # ReconcileSalesforceStudentIds rather than from pass 1, so it has to
  # count as "never sent" -- comparing against it would return NULL and
  # silently exclude every reconciled student forever.
  def sync_student_login_dates
    failures = FailureTally.new
    User.student
        .where.not(salesforce_student_id: nil)
        .where.not(last_signed_in_at: nil)
        .where(
          'salesforce_student_pushed_at IS NULL OR last_signed_in_at > salesforce_student_pushed_at'
        )
        .find_in_batches(batch_size: BATCH_SIZE) do |users|
      push_student_login_dates(users, failures)
    end
    report_failures('student login dates', failures)
  end

  # One composite/batch request per 25 students instead of one update per
  # student -- this pass only ever touches already-linked students, so there
  # is no lookup to batch, just the writes.
  # Stamps the last_signed_in_at that was sent, not Time.current: a login
  # landing mid-batch would otherwise sit under a newer watermark and never
  # be sent. Pass 1 keeps Time.current -- its login date can be nil, and a
  # nil stamp would re-select the user for linking forever.
  def push_student_login_dates(users, failures)
    results = OpenStax::Salesforce::Remote::Student.sfdc_client.batch do |batch|
      users.each do |user|
        batch.update(
          'Student__c',
          Id: user.salesforce_student_id,
          Last_Account_Login_Date__c: login_date(user)
        )
      end
    end

    record_results(users, results, failures, :student_login)
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Same NULL reasoning as sync_student_login_dates: salesforce_contact_id is
  # populated by lead conversion and profile-completion code paths that never
  # stamp salesforce_contact_login_pushed_at, so those instructors must count
  # as "never sent" too.
  def sync_contact_login_dates
    failures = FailureTally.new
    User.where.not(salesforce_contact_id: nil)
        .where.not(last_signed_in_at: nil)
        .where(
          'salesforce_contact_login_pushed_at IS NULL OR last_signed_in_at > salesforce_contact_login_pushed_at'
        )
        .find_in_batches(batch_size: BATCH_SIZE) do |users|
      push_contact_login_dates(users, failures)
    end
    report_failures('contact login dates', failures)
  end

  # Only Last_Account_Login_Date__c -- never FV_Status__c, Adoption_Status__c,
  # name or school, which belong to Customer Experience once a Contact
  # exists.
  # Watermark caveat as in push_student_login_dates.
  def push_contact_login_dates(users, failures)
    results = OpenStax::Salesforce::Remote::Contact.sfdc_client.batch do |batch|
      users.each do |user|
        batch.update(
          'Contact',
          Id: user.salesforce_contact_id,
          Last_Account_Login_Date__c: login_date(user)
        )
      end
    end

    record_results(users, results, failures, :contact_login)
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Same NULL reasoning as sync_student_login_dates.
  def sync_student_last_seen_dates
    failures = FailureTally.new
    User.student
        .where.not(salesforce_student_id: nil)
        .where.not(last_seen_at: nil)
        .where(
          'salesforce_student_last_seen_pushed_at IS NULL OR ' \
          'last_seen_at > salesforce_student_last_seen_pushed_at'
        )
        .find_in_batches(batch_size: BATCH_SIZE) do |users|
      push_student_last_seen_dates(users, failures)
    end
    report_failures('student last seen dates', failures)
  end

  # Stamps the last_seen_at that was sent, not Time.current: a visit landing
  # mid-batch would otherwise sit under a newer watermark and never be sent.
  def push_student_last_seen_dates(users, failures)
    results = OpenStax::Salesforce::Remote::Student.sfdc_client.batch do |batch|
      users.each do |user|
        batch.update(
          'Student__c',
          Id: user.salesforce_student_id,
          Last_Website_Visit__c: last_seen_date(user)
        )
      end
    end

    record_results(users, results, failures, :student_last_seen)
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Same population as pass 2 (User.student). Newest first, capped per run: a
  # cursor on id rather than find_in_batches, which ignores order and limit.
  # Rows that fail keep a NULL stamp but sit behind the cursor, so they are
  # retried next night, not in a loop.
  def sync_student_signup_dates
    failures = FailureTally.new
    remaining = SIGNUP_DATE_MAX_PER_RUN
    before_id = nil

    while remaining.positive?
      scope = User.student
                  .where.not(salesforce_student_id: nil)
                  .where(salesforce_student_signup_pushed_at: nil)
      scope = scope.where('id < ?', before_id) if before_id
      users = scope.order(id: :desc).limit([BATCH_SIZE, remaining].min).to_a
      break if users.empty?

      push_student_signup_dates(users, failures)
      remaining -= users.size
      before_id = users.last.id
    end
    report_failures('student signup dates', failures)
  end

  # Stamps the created_at that was sent, as in the other passes.
  def push_student_signup_dates(users, failures)
    results = OpenStax::Salesforce::Remote::Student.sfdc_client.batch do |batch|
      users.each do |user|
        batch.update(
          'Student__c',
          Id: user.salesforce_student_id,
          Signup_Date__c: signup_date(user)
        )
      end
    end

    record_results(users, results, failures, :student_signup)
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Same NULL reasoning as sync_contact_login_dates.
  def sync_contact_last_seen_dates
    failures = FailureTally.new
    User.where.not(salesforce_contact_id: nil)
        .where.not(last_seen_at: nil)
        .where(
          'salesforce_contact_last_seen_pushed_at IS NULL OR ' \
          'last_seen_at > salesforce_contact_last_seen_pushed_at'
        )
        .find_in_batches(batch_size: BATCH_SIZE) do |users|
      push_contact_last_seen_dates(users, failures)
    end
    report_failures('contact last seen dates', failures)
  end

  # Watermark caveat as in push_student_last_seen_dates.
  def push_contact_last_seen_dates(users, failures)
    results = OpenStax::Salesforce::Remote::Contact.sfdc_client.batch do |batch|
      users.each do |user|
        batch.update(
          'Contact',
          Id: user.salesforce_contact_id,
          Last_Website_Visit__c: last_seen_date(user)
        )
      end
    end

    record_results(users, results, failures, :contact_last_seen)
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Compares the id last sent with the current latest rather than dates, as
  # the other passes do: deleting the latest id makes an older one latest
  # again, which no date comparison would notice.
  def sync_student_external_ids
    failures = FailureTally.new
    User.student
        .where.not(salesforce_student_id: nil)
        .where(id: ExternalId.select(:user_id))
        .where(
          "salesforce_student_pushed_external_id IS DISTINCT FROM #{LATEST_EXTERNAL_ID}"
        )
        .preload(:external_ids)
        .find_in_batches(batch_size: BATCH_SIZE) do |users|
      push_student_external_ids(users, failures)
    end
    report_failures('student external ids', failures)
  end

  def push_student_external_ids(users, failures)
    results = OpenStax::Salesforce::Remote::Student.sfdc_client.batch do |batch|
      users.each do |user|
        batch.update(
          'Student__c',
          Id: user.salesforce_student_id,
          External_ID__c: user.latest_external_id.external_id
        )
      end
    end

    record_results(users, results, failures, :student_external_id)
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Same comparison as sync_student_external_ids.
  def sync_contact_external_ids
    failures = FailureTally.new
    User.where.not(salesforce_contact_id: nil)
        .where(id: ExternalId.select(:user_id))
        .where(
          "salesforce_contact_pushed_external_id IS DISTINCT FROM #{LATEST_EXTERNAL_ID}"
        )
        .preload(:external_ids)
        .find_in_batches(batch_size: BATCH_SIZE) do |users|
      push_contact_external_ids(users, failures)
    end
    report_failures('contact external ids', failures)
  end

  def push_contact_external_ids(users, failures)
    results = OpenStax::Salesforce::Remote::Contact.sfdc_client.batch do |batch|
      users.each do |user|
        batch.update(
          'Contact',
          Id: user.salesforce_contact_id,
          External_ID__c: user.latest_external_id.external_id
        )
      end
    end

    record_results(users, results, failures, :contact_external_id)
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  def record_results(users, results, failures, pass)
    config = PASSES.fetch(pass)
    users.zip(results).each do |user, result|
      if batch_update_succeeded?(result)
        stamp(user, config)
      elsif missing_record?(result)
        unlink(user, pass, config, result)
      else
        failures.add(user.id, result)
      end
    end
  end

  # Compare-and-set on the id that was sent, as in unlink: a re-link while
  # the batch was in flight cleared the stamps for the new record, and
  # stamping now would mark it as already sent.
  def stamp(user, config)
    User.where(id: user.id, config[:id_column] => user.public_send(config[:id_column]))
        .update_all(config[:stamp_column] => config[:stamp_value].to_proc.call(user))
  end

  # Clearing the stamps along with the id: a record re-linked later would
  # otherwise look already up to date and miss its dates until the next login.
  # Compare-and-set on the dead id: the Contact sync or a webhook can re-link
  # the user while the batch is in flight, and this stale instance must not
  # wipe that live id.
  def unlink(user, pass, config, result)
    dead_id = user.public_send(config[:id_column])
    unlinked = User.where(id: user.id, config[:id_column] => dead_id)
                   .update_all(config[:unlink_columns].index_with(nil))
    return if unlinked.zero?

    SecurityLog.create!(
      user: user,
      event_type: :salesforce_record_unlinked,
      event_data: { object: config[:object], salesforce_id: dead_id, pass: pass, error: result['result'] }
    )
  end

  def report_failures(pass_name, failures)
    return if failures.empty?

    Sentry.capture_message(
      "[PushUserActivityToSalesforce] #{pass_name} update failed for #{failures.count} users",
      level: :warning,
      extra: { failures: failures.samples }
    )
  end

  def batch_update_succeeded?(result)
    result.present? && result['statusCode'].to_i.between?(200, 299)
  end

  def missing_record?(result)
    return false if result.blank?

    result['statusCode'].to_i == 404 ||
      Array(result['result']).any? { |error| MISSING_RECORD_ERROR_CODES.include?(error['errorCode']) }
  end

  def login_date(user)
    return if user.last_signed_in_at.blank?

    # A fixed zone, not the server's local time, so the date doesn't drift
    # with where this runs.
    user.last_signed_in_at.utc.strftime('%Y-%m-%d')
  end

  def last_seen_date(user)
    return if user.last_seen_at.blank?

    user.last_seen_at.utc.strftime('%Y-%m-%d')
  end

  def signup_date(user)
    user.created_at.utc.strftime('%Y-%m-%d')
  end

  def initial_book_resolver
    @initial_book_resolver ||= InitialBookResolver.new
  end
end
