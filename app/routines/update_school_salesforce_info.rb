# Copies sfapi's schools into the local table, which signup needs for name matching and autocomplete.
class UpdateSchoolSalesforceInfo
  CHECK_IN_SLUG = 'update-school-salesforce'
  READ_TIMEOUT = 30

  SFAPI_TO_DB_COLUMNS_MAP = {
    'name' => :name,
    'city' => :city,
    'state' => :state,
    'country' => :country,
    'type' => :type,
    'school_location' => :location,
    'is_kip' => :is_kip,
    'is_child_of_kip' => :is_child_of_kip,
    'sheer_id_school_name' => :sheerid_school_name,
    'has_assignable_contacts' => :has_assignable_contacts,
    'assignable_integrated' => :assignable_integrated,
    'assignable_integration_possible' => :assignable_integration_possible
  }

  # sfapi sends null for a school it has not read since it learned about the field.
  # That means unknown, so it must not overwrite what we have.
  KEEP_WHEN_NULL = %w[
    country school_location is_kip is_child_of_kip assignable_integrated assignable_integration_possible
  ].freeze

  # More schools than this going missing at once means sfapi's copy is incomplete, not that they closed.
  MAX_MISSING_SHARE = 0.02
  MAX_MISSING_FLOOR = 10

  def self.call
    new.call
  end

  def call
    check_in_id = Sentry.capture_check_in(CHECK_IN_SLUG, :in_progress)
    succeeded = false
    log('Starting UpdateSchoolSalesforceInfo')

    @live_ids = Set.new
    @merged_into = {}
    each_page do |rows|
      deleted, live = rows.partition { |row| row['is_deleted'] }
      deleted.each { |row| @merged_into[row['id']] = row['merged_into_id'] }
      @live_ids.merge(live.map { |row| row['id'] })
      upsert(live)
    end
    raise 'sfapi returned no schools' if @live_ids.empty?

    remove_missing_schools

    log("Finished updating schools (#{@live_ids.size} in Salesforce)")
    succeeded = true
  ensure
    Sentry.capture_check_in(CHECK_IN_SLUG, succeeded ? :ok : :error, check_in_id: check_in_id)
  end

  private

  def each_page
    client = Sfapi::Client.new
    after_id = nil
    loop do
      page = client.get('/schools/export', { after_id: after_id }.compact, read_timeout: READ_TIMEOUT)
      yield page.fetch('schools')
      after_id = page['next_after_id']
      break if after_id.nil?
    end
  end

  def upsert(rows)
    existing = School.where(salesforce_id: rows.map { |row| row['id'] }).index_by(&:salesforce_id)

    changed = rows.filter_map do |row|
      school = existing[row['id']] || School.new(salesforce_id: row['id'], is_kip: false, is_child_of_kip: false)
      SFAPI_TO_DB_COLUMNS_MAP.each do |key, column|
        next if row[key].nil? && KEEP_WHEN_NULL.include?(key)

        school.public_send("#{column}=", row[key])
      end
      school if school.changed?
    end
    return if changed.empty?

    School.import(
      changed, validate: false, on_duplicate_key_update: {
        conflict_target: [ :salesforce_id ], columns: SFAPI_TO_DB_COLUMNS_MAP.values
      }
    )
  end

  # A user left on a school that was merged or deleted in Salesforce fails every
  # lead save, so move them to the merge winner, or detach them so the
  # 'Find Me A Home' fallback applies.
  def remove_missing_schools
    missing_ids = School.pluck(:salesforce_id).reject { |id| @live_ids.include?(id) }
    if missing_ids.size > [ School.count * MAX_MISSING_SHARE, MAX_MISSING_FLOOR ].max
      Sentry.capture_message(
        '[UpdateSchoolSalesforceInfo] too many schools are missing from sfapi; not removing any',
        level: :warning, extra: { missing: missing_ids.size }
      )
      return
    end

    School.where(salesforce_id: missing_ids).find_each { |school| remove_school(school) }
  end

  def remove_school(school)
    winner_id = merge_winner_id(school.salesforce_id)
    winner = School.find_by(salesforce_id: winner_id) if winner_id

    if winner
      users_moved = User.where(school_id: school.id).update_all(school_id: winner.id)
      log("Moved #{users_moved} users from merged school #{school.salesforce_id} to #{winner.salesforce_id}")
    else
      users_detached = User.where(school_id: school.id).update_all(school_id: nil)
      report_detached(school, users_detached) if users_detached.positive?
    end
    school.delete
  end

  # The winner can itself have been merged later. nil when the chain doesn't end at a live school.
  def merge_winner_id(salesforce_id)
    seen = Set.new
    current = @merged_into[salesforce_id]
    current = @merged_into[current] while current && !@live_ids.include?(current) && seen.add?(current)
    current if current && @live_ids.include?(current)
  end

  def report_detached(school, users_detached)
    Sentry.capture_message(
      '[UpdateSchoolSalesforceInfo] school missing from Salesforce with no merge winner; detached its users',
      level: :warning,
      extra: {
        school_id: school.id,
        salesforce_id: school.salesforce_id,
        school_name: school.name,
        users_detached: users_detached
      }
    )
  end

  def log(message, level = :info)
    Rails.logger.tagged(self.class.name) { Rails.logger.public_send level, message }
  end
end
