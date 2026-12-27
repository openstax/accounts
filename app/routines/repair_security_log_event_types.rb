# One-time repair for security_logs rows written under older numberings of the positional
# SecurityLog.event_type enum. Releases inserted new events into the middle of the list, so
# every later event moved up, and rows already stored kept their old integers. Production
# rows from before 2022-02-23 14:35 UTC with event_type >= 44 display the wrong event name.
#
# Each era is renumbered by one UPDATE in its own transaction. Running the remap twice
# would shift rows twice (44 becomes 45, then 46), so the era's FINGERPRINT rows, which the
# same UPDATE renumbers, say whether it has run: a rerun skips a repaired era, and UNDO
# applies the inverse remap only to a repaired one.
# See lib/tasks/accounts/repair_security_log_event_types.rake.
class RepairSecurityLogEventTypes
  FIRST_SHIFTED = 44
  REPAIRED = 'already repaired'.freeze
  NOT_REPAIRED = 'not repaired'.freeze

  Era = Struct.new(:label, :starts_at, :ends_at, :names, keyword_init: true) do
    def last_shifted
      FIRST_SHIFTED + names.size - 1
    end

    def mapping
      names.each_with_index.to_h do |name, offset|
        [FIRST_SHIFTED + offset, SecurityLog.event_types.fetch(name.to_s)]
      end
    end
  end

  # Each era's names are the enum as it stood then, from position 44 on, under their current
  # names. Cut-overs are when each release went live in production, read from the rows: the
  # last old-shape row and the first new-shape row are minutes apart. They are not tag dates,
  # and they don't hold for staging or dev.
  ERAS = [
    Era.new(
      label: 'v3.0.0 to v9.3.0',
      starts_at: nil,
      ends_at: Time.utc(2021, 9, 7, 20, 55),
      names: %i[
        trusted_launch_removed student_signed_up student_sign_up_failed student_verified_email
        student_verify_email_failed reset_password_success reset_password_failed
        change_password_form_loaded change_password_form_not_loaded student_social_sign_up
        authenticated_with_social student_auth_with_social_failed
        student_social_auth_confirmation_success student_social_auth_confirmation_failed
        student_created_password student_create_password_failed email_already_in_use
        educator_signed_up educator_sign_up_failed educator_verified_email
        educator_verify_email_failed user_viewed_signup_form user_updated_using_sheerid_data
        educator_verified_using_sheerid educator_resumed_signup_flow created_salesforce_lead
        requested_manual_cs_verification user_became_activated
      ]
    ),
    Era.new(
      label: 'v9.3.1 to v9.3.2',
      starts_at: Time.utc(2021, 9, 7, 20, 55),
      ends_at: Time.utc(2021, 10, 22, 13, 20),
      names: %i[
        trusted_launch_removed student_signed_up student_sign_up_failed student_verified_email
        student_verify_email_failed reset_password_success reset_password_failed
        change_password_form_loaded change_password_form_not_loaded student_social_sign_up
        authenticated_with_social student_auth_with_social_failed
        student_social_auth_confirmation_success student_social_auth_confirmation_failed
        student_created_password student_create_password_failed email_already_in_use
        educator_signed_up educator_sign_up_failed educator_verified_email
        educator_verify_email_failed user_viewed_signup_form user_updated_using_sheerid_data
        educator_verified_using_sheerid educator_resumed_signup_flow created_salesforce_lead
        update_salesforce_lead requested_manual_cs_verification user_became_activated
      ]
    ),
    Era.new(
      label: 'v10.0.0 to v11.3.1',
      starts_at: Time.utc(2021, 10, 22, 13, 20),
      ends_at: Time.utc(2022, 2, 23, 14, 35, 30),
      names: %i[
        trusted_launch_removed student_signed_up student_sign_up_failed student_verified_email
        student_verify_email_failed reset_password_success reset_password_failed
        change_password_form_loaded change_password_form_not_loaded student_social_sign_up
        authenticated_with_social student_auth_with_social_failed
        student_social_auth_confirmation_success student_social_auth_confirmation_failed
        student_created_password student_create_password_failed email_already_in_use
        educator_signed_up educator_began_signup educator_sign_up_failed educator_verified_email
        educator_verify_email_failed user_viewed_signup_form user_viewed_sheerid_form
        user_updated_using_sheerid_data educator_verified_using_sheerid
        user_not_viable_for_sheerid user_viewed_profile_form educator_resumed_signup_flow
        created_salesforce_lead update_salesforce_lead requested_manual_cs_verification
        user_sent_to_cs_for_review user_became_activated user_profile_complete salesforce_error
        update_user_contact_info
      ]
    )
  ].freeze

  # Until v4.0.0 reached production, position 65 was user_viewed_sheer_id_form, logged on
  # the SheerID page with no form_name. v4.0.0 renamed it user_viewed_signup_form and added
  # a form_name, and v10.0.0 brought back a separate user_viewed_sheerid_form.
  SHEERID_FORM_VIEW_POSITION = 65
  SHEERID_FORM_VIEW_BEFORE = Time.utc(2020, 8, 6)

  # Production rows on either side of each cut-over, with their stored event_type. If these
  # don't match, the database isn't production's and the cut-overs above don't apply to it.
  # The repair renumbers them along with their era, which is how a rerun knows it is done.
  FINGERPRINT = {
    633_670_276 => 71, 633_670_293 => 72,
    634_442_702 => 65, 634_442_709 => 73,
    635_712_599 => 54, 635_712_603 => 79
  }.freeze

  class WrongDatabase < StandardError; end

  def self.call(dry_run: false, undo: false)
    new.call(dry_run: dry_run, undo: undo)
  end

  def call(dry_run:, undo:)
    check_fingerprint!
    ERAS.to_h { |era| [era.label, run(era, dry_run: dry_run, undo: undo)] }
  end

  private

  def connection
    ActiveRecord::Base.connection
  end

  def run(era, dry_run:, undo:)
    connection.transaction do
      repaired = repaired?(era, lock: !dry_run)
      next(repaired ? REPAIRED : NOT_REPAIRED) unless repaired == undo

      check_numbered_within!(era) unless undo
      types, case_sql = undo ? backward(era) : forward(era)
      dry_run ? preview(era, types, case_sql) : renumber(era, types, case_sql)
    end
  end

  def check_fingerprint!
    found = fingerprint_rows
    FINGERPRINT.each do |id, stored|
      type, created_at = found[id]
      era = created_at && era_for(created_at)
      next if [stored, era ? era.mapping.fetch(stored) : stored].include?(type)

      raise WrongDatabase, "security_logs #{id} is #{type.inspect}, expected #{stored}. " \
                           'The cut-over times only fit the production database.'
    end
  end

  def fingerprint_rows(lock: false)
    connection.select_rows(
      'SELECT id, event_type, created_at FROM security_logs ' \
      "WHERE id IN (#{FINGERPRINT.keys.join(',')})#{' FOR UPDATE' if lock}"
    ).to_h { |id, type, created_at| [id, [type, created_at]] }
  end

  def repaired?(era, lock:)
    markers = fingerprint_rows(lock: lock).select { |_id, (_type, at)| era_for(at) == era }
    states = markers.map { |id, (type, _at)| type != FINGERPRINT.fetch(id) }.uniq
    if states.many?
      raise WrongDatabase, "#{era.label} is partly repaired: rows #{markers.keys.join(', ')}"
    end

    states.first
  end

  def era_for(time)
    time = ActiveSupport::TimeZone['UTC'].parse(time.to_s) unless time.respond_to?(:utc)
    ERAS.find { |era| (era.starts_at.nil? || time >= era.starts_at) && time < era.ends_at }
  end

  # Undo assumes every row in the era at 44 or above came from the remap.
  def check_numbered_within!(era)
    count = connection.select_value(
      "SELECT count(*) FROM security_logs WHERE #{window_sql(era)} " \
      "AND event_type > #{era.last_shifted}"
    )
    return if count.zero?

    raise WrongDatabase, "#{era.label} has #{count} rows above #{era.last_shifted}, " \
                         'which its numbering never had.'
  end

  def forward(era)
    whens = era.mapping.map { |old, new| "WHEN event_type = #{old} THEN #{new}" }
    if era.starts_at.nil?
      whens.unshift(
        "WHEN event_type = #{SHEERID_FORM_VIEW_POSITION} " \
        "AND created_at < #{quote(SHEERID_FORM_VIEW_BEFORE)} " \
        "AND event_data NOT LIKE '%form_name%' THEN #{sheerid_form_view}"
      )
    end
    [era.mapping.keys, "CASE #{whens.join(' ')} END"]
  end

  def backward(era)
    pairs = era.mapping.invert
    pairs[sheerid_form_view] = SHEERID_FORM_VIEW_POSITION if era.starts_at.nil?
    whens = pairs.map { |new, old| "WHEN event_type = #{new} THEN #{old}" }
    [pairs.keys, "CASE #{whens.join(' ')} END"]
  end

  def sheerid_form_view
    SecurityLog.event_types.fetch('user_viewed_sheerid_form')
  end

  def window_sql(era)
    conditions = ["created_at < #{quote(era.ends_at)}"]
    conditions.unshift("created_at >= #{quote(era.starts_at)}") if era.starts_at
    conditions.join(' AND ')
  end

  def preview(era, types, case_sql)
    connection.select_rows(<<~SQL).to_h { |old, new, count| ["#{old} -> #{new}", count] }
      SELECT event_type, #{case_sql}, count(*) FROM security_logs
      WHERE #{window_sql(era)} AND event_type IN (#{types.join(',')})
      GROUP BY 1, 2 ORDER BY 1, 2
    SQL
  end

  def renumber(era, types, case_sql)
    connection.execute('SET LOCAL statement_timeout = 0')
    connection.update(
      "UPDATE security_logs SET event_type = #{case_sql} " \
      "WHERE #{window_sql(era)} AND event_type IN (#{types.join(',')})"
    )
  end

  def quote(time)
    connection.quote(time.utc)
  end
end
