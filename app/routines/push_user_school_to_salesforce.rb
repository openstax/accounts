# Propagates a school change made through UpdateSelfReportedSchool to whichever
# Salesforce record the user is already linked to. A user linked to none of the
# three gets no write -- same rule as PushUserActivityToSalesforce passes 2 and
# 3, which refuse to create a record whose only content is one synced field.
#
# Outside production `perform_later` runs inline inside UpdateSelfReportedSchool's
# transaction, so a Salesforce failure has to be swallowed there or it would roll
# back the user's school change. In a real delayed job it must raise instead, so
# the worker retries.
class PushUserSchoolToSalesforce

  lev_routine active_job_enqueue_options: { queue: :salesforce }

  FALLBACK_SCHOOL_NAME = 'Find Me A Home'.freeze

  protected #################

  def exec(user:)
    return unless user

    status.set_job_name(self.class.name)
    status.set_job_args(user: user.to_global_id.to_s)

    if user.student? && user.salesforce_student_id.present?
      push_student_school(user)
    elsif !user.student? && user.salesforce_contact_id.present?
      push_contact_school(user)
    elsif !user.student? && user.salesforce_lead_id.present?
      push_lead_school(user)
    end
  end

  private ###################

  def push_student_school(user)
    return unless Settings::Salesforce.push_students_enabled

    succeeded = set_student_school(user)
    return if succeeded || !retry_on_failure?

    raise_retryable_failure!('student school update failed', user)
  end

  # Fill-in-blanks, mirroring PushUserActivityToSalesforce#link_or_create: an
  # Assignable LMS-derived school beats a signup-form pick.
  def set_student_school(user)
    student = OpenStax::Salesforce::Remote::Student.find(user.salesforce_student_id)
    return true if student.nil? || student.school_id.present?

    sf_school_id = user.school&.salesforce_id || fallback_school_id(user)
    return true if sf_school_id.nil?

    student.school_id = sf_school_id
    student.save!
  rescue StandardError => e
    report(user, 'student school update failed', e)
    false
  end

  def push_contact_school(user)
    return unless Settings::Salesforce.push_leads_enabled

    succeeded = set_contact_school(user)
    return if succeeded || !retry_on_failure?

    raise_retryable_failure!('contact school update failed', user)
  end

  # Whether the person is verified at the school they now claim is Customer
  # Experience's call, so their answer is recorded for review rather than
  # applied to the Contact's AccountId.
  def set_contact_school(user, contact_id = user.salesforce_contact_id)
    User.transaction do
      write_contact_school(User.lock.find(user.id), contact_id)
    end
  rescue StandardError => e
    report(user, 'contact school update failed', e)
    false
  end

  # Workers can run two jobs for one user at once. Reading the answer under the
  # row lock makes the second job send what the first one just wrote and
  # stamped, instead of overwriting the Contact with an older copy. The id is
  # passed in because a converted Lead's Contact id may not have saved.
  def write_contact_school(user, contact_id)
    contact = OpenStax::Salesforce::Remote::Contact.find(contact_id)
    return true if contact.nil?

    contact.self_reported_school = reported_school_with_account_id(user)
    return false unless contact.save!

    record_push(user)
    true
  end

  # Matching on the request time keeps a profile edit made outside the lock
  # from being marked as sent.
  def record_push(user)
    return if user.school_change_requested_at.blank?

    User.where(id: user.id, school_change_requested_at: user.school_change_requested_at)
        .update_all(school_change_pushed_at: Time.current)
  end

  # The trailing id is what makes a drift report possible: its absence marks a
  # name Accounts could not resolve to an Account. Signup links the placeholder
  # School to users it couldn't match, so its id has to read as no match too.
  def reported_school_with_account_id(user)
    school = user.self_reported_school_record
    sf_school_id = school.salesforce_id if school && school.name != FALLBACK_SCHOOL_NAME
    return user.self_reported_school if sf_school_id.blank? || user.self_reported_school.blank?

    "#{user.self_reported_school} (#{sf_school_id})"
  end

  # Memoized through `defined?` so a nil result is cached too. A missing
  # fallback Account is a data problem, not a transient failure, so it skips
  # the write rather than raising into a user's profile save.
  def fallback_school_id(user)
    return @fallback_school_id if defined?(@fallback_school_id)

    @fallback_school_id =
      OpenStax::Salesforce::Remote::School.find_by(name: FALLBACK_SCHOOL_NAME)&.id

    if @fallback_school_id.nil?
      Sentry.capture_message(
        "Salesforce '#{FALLBACK_SCHOOL_NAME}' school not found; " \
        "skipping school push for user #{user.id}"
      )
    end

    @fallback_school_id
  end

  def push_lead_school(user)
    return unless Settings::Salesforce.push_leads_enabled

    succeeded = set_lead_school(user)
    return if succeeded || !retry_on_failure?

    raise_retryable_failure!('lead school update failed', user)
  end

  # Looked up by the stored id only: this branch is already gated on it being
  # present, and reconciling a stale or missing id belongs to
  # RemoveSalesforceLeadAfterRoleSwitch, not here -- a nil result is nothing to do.
  def set_lead_school(user)
    lead = OpenStax::Salesforce::Remote::Lead.find(user.salesforce_lead_id)
    return true if lead.nil?

    return set_converted_lead_contact_school(user, lead) if lead.is_converted

    sf_school_id = user.school&.salesforce_id || fallback_school_id(user)
    return true if sf_school_id.nil?

    lead.school = user.most_accurate_school_name
    lead.city = user.most_accurate_school_city
    lead.self_reported_school = user.self_reported_school
    lead.account_id = sf_school_id
    lead.school_id = sf_school_id
    SalesforceLeadState.assign(
      lead, state: user.most_accurate_school_state, country: user.most_accurate_school_country
    )
    save_lead!(lead, user)
  rescue StandardError => e
    report(user, 'lead school update failed', e)
    false
  end

  # A state Salesforce won't take would fail every retry of the job.
  def save_lead!(lead, user)
    lead.save!
  rescue Restforce::ErrorCode::FieldIntegrityException => e
    raise unless SalesforceLeadState.rejected?(e.message)

    Sentry.capture_message(
      "Salesforce rejected the state on the lead for user #{user.id}; retrying school update without it",
      level: :warning
    )
    lead.state = nil
    lead.save!
  end

  # Writing a converted Lead lands on a dead record, so the conversion is
  # followed to the Contact. set_contact_school reads the id off the user, so
  # it has to be stored first.
  def set_converted_lead_contact_school(user, lead)
    contact_id = lead.converted_contact_id.presence
    if contact_id.present? && user.salesforce_contact_id != contact_id && !user.update(salesforce_contact_id: contact_id)
      Sentry.capture_message("User #{user.id} could not store contact #{contact_id}: #{user.errors.full_messages.join(', ')}")
    end

    return true if user.salesforce_contact_id.blank?

    set_contact_school(user)
  end

  def retry_on_failure?
    Delayed::Worker.delay_jobs
  end

  def raise_retryable_failure!(what, user)
    raise StandardError, "Salesforce #{what} for user #{user.id}"
  end

  def report(user, what, error)
    Sentry.capture_message(
      "Salesforce #{what} for user #{user.id}: #{error.class.name}: #{error.message}"
    )
  end
end
