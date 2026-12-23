# Sends a user's "Report an adoption" submissions to Salesforce through sfapi
# (POST /adoptions). sfapi writes them to the user's Contact, or their Lead while they are
# pending verification, and Salesforce turns them into an Adoption__c a few minutes later.
# Confirmed adoptions are read back from sfapi (Sfapi::UserAdoptions).
#
# Call with a specific user to push just their reports (e.g. right after they
# save one), or with no user to sweep every user who has unpushed reports
# (e.g. from the daily cron, so a failed push gets retried).
class PushAdoptionReports

  lev_routine transaction: :no_transaction, active_job_enqueue_options: { queue: :salesforce }

  DEFAULT_SURFACE = 'books'.freeze

  private_constant(:DEFAULT_SURFACE)

  def self.call_for_all_unpushed
    call(user: nil)
  end

  protected #################

  def exec(user: nil)
    status.set_job_name(self.class.name)
    status.set_job_args(user: user&.to_global_id.to_s)

    unless Settings::Salesforce.push_adoption_reports_enabled
      log(:info, 'disabled (push_adoption_reports_enabled); skipping')
      outputs.pushed_user_count = 0
      return
    end

    users = user ? [user] : users_with_unpushed_reports
    outputs.pushed_user_count = users.count { |a_user| push_for_user(a_user) }
  end

  private #################

  def users_with_unpushed_reports
    User.where(id: AdoptionReport.pushable.select(:user_id).distinct)
  end

  # One request per user, holding all of that user's unpushed reports. Any
  # failure is reported and swallowed so it can't stop a sweep; the reports
  # stay unpushed for the next run.
  def push_for_user(user)
    reports = user.adoption_reports.pushable.order(:id).to_a
    return false if reports.empty?

    response = send_reports(user, reports)
    return false unless response

    AdoptionReport.where(id: reports.map(&:id)).update_all(salesforce_pushed_at: Time.zone.now)
    SecurityLog.create!(user: user, event_type: :adoption_reports_pushed_to_salesforce,
                        event_data: { target: response['record_type'].to_s.capitalize, report_count: reports.size })
    remember_contact(user, response)
    true
  rescue Sfapi::Conflict
    log(:info, "skipping user_id=#{user.id}: previous report still processing in Salesforce")
    false
  rescue Sfapi::Invalid
    Sentry.capture_message('PushAdoptionReports: sfapi rejected the reports', level: :warning,
                           extra: { user_id: user.id, report_count: reports&.size })
    false
  rescue Sfapi::Unavailable => e
    log(:warn, "sfapi unavailable pushing user_id=#{user.id}: #{e.message}")
    report_unavailable(e)
    false
  rescue StandardError => e
    log(:warn, "error pushing adoption reports for user_id=#{user.id}: #{e.class}")
    Sentry.capture_exception(e, extra: { user_id: user.id })
    false
  end

  # A user sfapi can't find gets one lead (when leads are enabled) and one more try.
  def send_reports(user, reports)
    post_reports(user, reports)
  rescue Sfapi::NotFound
    return skip_without_record(user) unless create_lead(user)

    begin
      post_reports(user, reports)
    rescue Sfapi::NotFound
      skip_without_record(user)
    end
  end

  def post_reports(user, reports)
    Sfapi::Client.new.post('/adoptions', request_body(user, reports),
                           read_timeout: Sfapi::Client::WRITE_READ_TIMEOUT)
  end

  def request_body(user, reports)
    {
      accounts_uuid: user.uuid,
      contact_id: user.salesforce_contact_id.presence,
      lead_id: user.salesforce_lead_id.presence,
      tracking_parameters: tracking_parameters_for(reports),
      books: reports.map { |report| book_for(report) }
    }
  end

  # name is the CMS salesforce_abbreviation, " [Spanish]" suffix included; sfapi splits the language out.
  def book_for(report)
    {
      name: report.salesforce_book_name,
      base_year: report.school_year_start,
      students: report.students,
      how_using: report.how_using || AdoptionReport::HOW_USING_OPTIONS.first
    }
  end

  def create_lead(user)
    return false unless Settings::Salesforce.push_leads_enabled

    Newflow::CreateOrUpdateSalesforceLead.call(user: user)
    user.reload
    user.salesforce_lead_id.present?
  end

  # The lead routine reports its own failures and skips roles it never pushes
  # (students, self_learner), so this is logged rather than sent to Sentry nightly.
  def skip_without_record(user)
    log(:info, "skipping user_id=#{user.id}: no Salesforce record")
    nil
  end

  def remember_contact(user, response)
    record_id = response['record_id']
    return unless response['record_type'] == 'contact' && record_id.present?
    return if user.salesforce_contact_id == record_id

    user.update_column(:salesforce_contact_id, record_id)
  rescue StandardError => e
    log(:warn, "could not store the Contact id for user_id=#{user.id}: #{e.class}")
  end

  # Names the page of the most recent report in the request; Salesforce copies it onto the new Adoption__c.
  def tracking_parameters_for(reports)
    surface = reports.max_by(&:updated_at).surface.presence || DEFAULT_SURFACE
    "#{Rails.application.secrets.openstax_url}/accounts/i/account/#{surface}?related=MyOpenStax"
  end

  def report_unavailable(error)
    return if @unavailable_reported

    @unavailable_reported = true
    Sentry.capture_message("PushAdoptionReports: sfapi unavailable (#{error.class.name})", level: :warning)
  end

  def log(level, message)
    Rails.logger.public_send(level, "[PushAdoptionReports] #{message}")
  end

end
