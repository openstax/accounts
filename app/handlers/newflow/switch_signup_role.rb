module Newflow
  class SwitchSignupRole

    lev_handler

    # Everything the educator flow wrote onto the user, so a switched account
    # can't be bounced back into the verification queue by a stale flag.
    #
    # rejected_faculty rather than no_faculty_info: student role + rejected_faculty is
    # the established marker for "came through the educator funnel, isn't faculty" --
    # `UpdateUserLeadInfo` skips those switched students, and UpdateUserContactInfo
    # won't downgrade it, so the marker survives both nightly syncs and stays
    # countable in Salesforce.
    EDUCATOR_ARTIFACTS = {
      faculty_status: User::REJECTED_FACULTY,
      sheerid_verification_id: nil,
      sheerid_reported_school: nil,
      is_sheerid_unviable: false,
      is_sheerid_verified: false,
      is_educator_pending_cs_verification: false,
      requested_cs_verification_at: nil,
      is_profile_complete: false
    }.freeze
    private_constant(:EDUCATOR_ARTIFACTS)

    protected #################

    def authorized?
      true
    end

    def handle
      user = options[:user]

      fatal_error(code: :no_signup_in_progress) if user.nil?

      update_salesforce_lead = false

      user.with_lock do
        # They already passed verification; a stray click shouldn't undo that.
        fatal_error(code: :already_verified_faculty) if user.confirmed_faculty?

        # Every other role in VALID_ROLES is an educator role that step 4 can assign,
        # so those are legitimately switchable. unknown_role is not: it belongs to
        # accounts created outside signup (API, LMS, OAuth), which have no funnel to
        # switch within.
        fatal_error(code: :role_not_switchable) if user.unknown_role?

        role_was = user.role
        outputs.switched_to = user.student? ? :educator : :student

        user.faculty_status_source = 'signup_role_switch'

        if outputs.switched_to == :educator
          user.update(role: User::INSTRUCTOR_ROLE, faculty_status: User::INCOMPLETE_SIGNUP)
        else
          attrs = EDUCATOR_ARTIFACTS.merge(role: User::STUDENT_ROLE)
          attrs[:school_id] = nil if user.school&.placeholder?
          user.update(attrs)
          update_salesforce_lead = true
        end

        transfer_errors_from(user, { type: :verbatim }, :fail_if_errors)

        SecurityLog.create!(
          user: user,
          event_type: :user_switched_signup_role,
          event_data: { role_was: role_was, role_now: user.role }
        )

        outputs.user = user
      end

      UpdateExistingSalesforceLead.perform_later(user: user) if update_salesforce_lead
    end
  end
end
