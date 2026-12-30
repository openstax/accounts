# Records the school a user says they attend or teach at, from the profile page
# or the admin console.
#
# The School association is rewritten on every save, not just when one is
# picked: `User#most_accurate_school_name` prefers `school.name` over
# `self_reported_school`, so a stale link would outrank the new answer
# everywhere downstream.
#
# An educator linked to a Salesforce Contact is the exception: their answer is
# kept as a request, and `school` stays put until the Contact itself changes.
class UpdateSelfReportedSchool

  lev_routine express_output: :user

  # Placeholder Salesforce Account for schools we couldn't match; it is not a
  # name the user gave us. Same exclusion `User#most_accurate_school_name` makes.
  FALLBACK_SCHOOL_NAME = 'Find Me A Home'.freeze

  protected

  def exec(user:, school_name:, school_id: nil)
    user.lock!
    explicit_school = School.find_by(id: school_id) if school_id.present?
    reported_school = explicit_school || free_text_school(school_id, school_name)
    name = reported_name(explicit_school, school_name)
    previous_answer = answer_from(user)

    if user.school_managed_in_salesforce?
      request_school_change(user, reported_school, name)
    else
      user.school = reported_school
      user.clear_school_change_request
    end
    user.self_reported_school = name

    user.save
    transfer_errors_from(user, { type: :verbatim }, true)

    # transfer_errors_from throws :fatal_errors_encountered (caught by Lev::Routine#call)
    # as soon as it sees an error, so exec never reaches here with a failed save.
    PushUserSchoolToSalesforce.perform_later(user: user) if push_needed?(user, previous_answer)

    outputs.user = user
  end

  private

  # A new request is sent even when the answer is the one already on file.
  def push_needed?(user, previous_answer)
    answer_from(user) != previous_answer ||
      (user.saved_change_to_school_change_requested_at? && user.school_change_pending?)
  end

  def answer_from(user)
    [user.self_reported_school, user.self_reported_school_record&.id]
  end

  # Emptying the field, or naming the school already on file, asks for nothing.
  def request_school_change(user, reported_school, name)
    if name.blank? || (reported_school.present? && reported_school == user.school)
      return user.clear_school_change_request
    end

    requested = (reported_school unless reported_school&.placeholder?)
    return if repeated_request?(user, requested, name)

    user.requested_school = requested
    # Truncated to the column's precision: the push matches on this value.
    user.school_change_requested_at = Time.current.floor(6)
    user.school_change_pushed_at = nil
  end

  # No push follows an unchanged answer, so restamping it would leave it unsent.
  def repeated_request?(user, requested, name)
    user.school_change_pending? && user.requested_school == requested &&
      user.self_reported_school == name&.strip
  end

  # A fuzzy match links a School but never overwrites what the user typed --
  # it's our guess, not their answer.
  def free_text_school(school_id, school_name)
    return nil if school_id.present? || school_name.blank?

    School.fuzzy_search(school_name)
  end

  def reported_name(explicit_school, school_name)
    return school_name.presence if explicit_school.nil? ||
                                   explicit_school.name == FALLBACK_SCHOOL_NAME

    explicit_school.name
  end
end
