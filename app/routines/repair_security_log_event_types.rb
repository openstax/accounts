# One-time repair for security_logs rows written under older numberings of the positional
# SecurityLog.event_type enum. Releases inserted new events into the middle of the list, so
# every later event moved up, and rows already stored kept their old integers. Production
# rows from before 2022-02-23 14:35 UTC with event_type >= 44 display the wrong event name.
#
# Each row is written to security_log_event_type_repairs before it changes, so a rerun
# skips repaired rows and UNDO can put the old integers back.
# See lib/tasks/accounts/repair_security_log_event_types.rake.
class RepairSecurityLogEventTypes
  FIRST_SHIFTED = 44
  BATCH_SIZE = 10_000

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
  FINGERPRINT = {
    633_670_276 => 71, 633_670_293 => 72,
    634_442_702 => 65, 634_442_709 => 73,
    635_712_599 => 54, 635_712_603 => 79
  }.freeze

  REPAIRS_COUNT_SQL = 'SELECT count(*) FROM security_log_event_type_repairs'.freeze

  UNDO_BATCH_SQL = <<~SQL.freeze
    WITH batch AS (
      SELECT security_log_id, old_event_type, new_event_type
      FROM security_log_event_type_repairs ORDER BY security_log_id LIMIT #{BATCH_SIZE}
    ), reverted AS (
      UPDATE security_logs SET event_type = batch.old_event_type
      FROM batch
      WHERE security_logs.id = batch.security_log_id
        AND security_logs.event_type = batch.new_event_type
    )
    DELETE FROM security_log_event_type_repairs r USING batch
    WHERE r.security_log_id = batch.security_log_id
    RETURNING r.security_log_id
  SQL

  class WrongDatabase < StandardError; end

  def self.call(dry_run: false, undo: false)
    new.call(dry_run: dry_run, undo: undo)
  end

  def call(dry_run:, undo:)
    check_fingerprint!
    return undo_all(dry_run) if undo

    ERAS.to_h { |era| [era.label, dry_run ? preview(era) : repair(era)] }
  end

  private

  def connection
    ActiveRecord::Base.connection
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

  def fingerprint_rows
    connection.select_rows(
      'SELECT id, event_type, created_at FROM security_logs ' \
      "WHERE id IN (#{FINGERPRINT.keys.join(',')})"
    ).to_h { |id, type, created_at| [id, [type, created_at]] }
  end

  def era_for(time)
    time = ActiveSupport::TimeZone['UTC'].parse(time.to_s) unless time.respond_to?(:utc)
    ERAS.find { |era| (era.starts_at.nil? || time >= era.starts_at) && time < era.ends_at }
  end

  def era_scope_sql(era)
    conditions = ["security_logs.event_type BETWEEN #{FIRST_SHIFTED} AND #{era.last_shifted}"]
    conditions << "security_logs.created_at >= #{quote(era.starts_at)}" if era.starts_at
    conditions << "security_logs.created_at < #{quote(era.ends_at)}"
    conditions << 'NOT EXISTS (SELECT 1 FROM security_log_event_type_repairs r ' \
                  'WHERE r.security_log_id = security_logs.id)'
    conditions.join(' AND ')
  end

  def new_event_type_sql(era)
    whens = era.mapping.map { |old, new| "WHEN event_type = #{old} THEN #{new}" }
    if era.starts_at.nil?
      whens.unshift(
        "WHEN event_type = #{SHEERID_FORM_VIEW_POSITION} " \
        "AND created_at < #{quote(SHEERID_FORM_VIEW_BEFORE)} " \
        "AND event_data NOT LIKE '%form_name%' " \
        "THEN #{SecurityLog.event_types.fetch('user_viewed_sheerid_form')}"
      )
    end
    "CASE #{whens.join(' ')} END"
  end

  def preview(era)
    connection.select_rows(<<~SQL).to_h { |old, new, count| ["#{old} -> #{new}", count] }
      SELECT event_type, #{new_event_type_sql(era)} AS new_event_type, count(*)
      FROM security_logs WHERE #{era_scope_sql(era)}
      GROUP BY 1, 2 ORDER BY 1, 2
    SQL
  end

  def repair(era)
    after_id = first_id_in(era) - 1
    total = 0

    loop do
      ids = connection.select_values(repair_batch_sql(era, after_id))
      break if ids.empty?

      total += ids.size
      after_id = ids.max
      Rails.logger.info("[RepairSecurityLogEventTypes] #{era.label}: #{total} repaired")
    end

    total
  end

  def repair_batch_sql(era, after_id)
    <<~SQL
      WITH batch AS (
        SELECT id, event_type, created_at, event_data FROM security_logs
        WHERE id > #{after_id} AND #{era_scope_sql(era)}
        ORDER BY id LIMIT #{BATCH_SIZE}
      ), logged AS (
        INSERT INTO security_log_event_type_repairs
          (security_log_id, old_event_type, new_event_type, created_at)
        SELECT id, event_type, #{new_event_type_sql(era)}, now() FROM batch
        RETURNING security_log_id, old_event_type, new_event_type
      )
      UPDATE security_logs SET event_type = logged.new_event_type
      FROM logged
      WHERE security_logs.id = logged.security_log_id
        AND security_logs.event_type = logged.old_event_type
      RETURNING security_logs.id
    SQL
  end

  def first_id_in(era)
    sql = 'SELECT min(id) FROM security_logs'
    sql += " WHERE created_at >= #{quote(era.starts_at)}" if era.starts_at
    connection.select_value(sql) || 0
  end

  def undo_all(dry_run)
    return { 'undo' => connection.select_value(REPAIRS_COUNT_SQL) } if dry_run

    total = 0
    loop do
      ids = connection.select_values(UNDO_BATCH_SQL)
      break if ids.empty?

      total += ids.size
    end
    { 'undo' => total }
  end

  def quote(time)
    connection.quote(time.utc)
  end
end
