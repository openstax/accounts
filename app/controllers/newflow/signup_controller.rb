module Newflow
  class SignupController < BaseController
    include LoginSignupHelper
    include RecaptchaController

    # Allowlisted reason codes for the PIN failure events. Never the PIN, the
    # address or the error message.
    PIN_FAILURE_REASONS = {
      invalid_confirmation_pin: 'pin_not_correct',
      no_pin_confirmation_attempts_remaining: 'attempts_exhausted',
      blank: 'pin_blank'
    }.freeze

    RESEND_FAILURE_MESSAGES = {
      resent_too_soon: :signup_email_resent_too_soon,
      resend_limit_reached: :signup_email_resend_limit_reached,
      already_verified: :signup_email_already_confirmed
    }.freeze

    fine_print_skip :general_terms_of_use, :privacy_policy

    before_action(:exit_newflow_signup_if_logged_in, only: :welcome)
    before_action(:newflow_authenticate_user!, only: :signup_done)
    before_action(:skip_signup_done_for_tutor_users, only: :signup_done)

    def welcome
    end

    def switch_role
      handle_with(
        SwitchSignupRole,
        user: signup_in_progress_user,
        success: lambda {
          user = @handler_result.outputs.user
          switched_to = @handler_result.outputs.switched_to
          log_posthog(user, 'user_switched_signup_role', { switched_to: switched_to, role: user.role })
          flash[:notice] = I18n.t(:"login_signup_form.switched_role_notice.#{switched_to}")
          redirect_to(next_step_after_role_switch(user))
        },
        failure: lambda {
          redirect_to(newflow_signup_path)
        }
      )
    end

    def verify_email_by_code
      handle_with(
        VerifyEmailByCode,
        success: lambda {
          clear_signup_state
          user = @handler_result.outputs.user
          sign_in!(user)

          if user.student?
            security_log(:student_verified_email, {user: user, message: "Student verified email."})
            log_posthog(user, 'student_verified_email', { role: user.role })
            redirect_to signup_done_path
          elsif staff_signup_in_progress?
            security_log(:staff_verified_email, {user: user, message: "Staff verified email."})
            log_posthog(user, 'staff_verified_email')
            redirect_to(staff_details_form_path)
          else
            security_log(:educator_verified_email, {user: user, message: "Educator verified email."})
            log_posthog(user, 'educator_verified_email', { role: user.role })
            redirect_to(educator_sheerid_form_path)
          end
        },
        failure: lambda {
          redirect_to(newflow_signup_path)
        }
      )
    end

    def signup_done
      security_log(:user_viewed_signup_form, form_name: action_name)
      # Count the signup, not the visit: every funnel converges on this page, so
      # it stays the capture point, but only the first render per account sends
      # the event (see User#claim_signup_done_capture!).
      if current_user.claim_signup_done_capture!
        log_posthog(current_user, 'user_signup_done', { role: current_user.role })
      end
      @first_name = current_user.first_name
      @email_address = current_user.email_addresses.first&.value
    end

    protected ###############

    def pin_failure_reason(errors)
      errors.map { |error| PIN_FAILURE_REASONS[error.code] }.compact.first || 'other'
    end

    def resend_signup_email(verification_form_path:, posthog_event:)
      result = ResendSignupEmail.call(email_address: unverified_email_address)
      # Shown beside the resend button instead of at the top of the card
      flash[:message_placement] = 'resend'

      if result.errors.any?
        key = RESEND_FAILURE_MESSAGES.fetch(result.errors.first.code, :signup_email_resent_too_soon)
        flash[:alert] = I18n.t(:"login_signup_form.#{key}")
      else
        security_log(:signup_email_resent, user: unverified_user)
        log_posthog(unverified_user, posthog_event, { role: unverified_user.role })
        # The newflow layout renders flash as html_safe
        flash[:notice] = I18n.t(
          :"login_signup_form.signup_email_resent",
          email: ERB::Util.html_escape(unverified_email_address.value)
        )
      end

      redirect_to(verification_form_path)
    end

    def after_signup_email_change(verification_form_path:, resend_posthog_event:)
      if @handler_result.outputs.unchanged
        return resend_signup_email(
          verification_form_path: verification_form_path, posthog_event: resend_posthog_event
        )
      end

      security_log(:signup_email_changed, user: unverified_user, email: unverified_email_address.value)
      flash[:notice] = I18n.t(
        :"login_signup_form.signup_email_changed",
        email: ERB::Util.html_escape(unverified_email_address.value)
      )
      redirect_to(verification_form_path)
    end

    # Mid-signup the account lives in the session until the email PIN is entered,
    # after which it's just the signed-in user.
    def signup_in_progress_user
      unverified_user || (current_user unless current_user.is_anonymous?)
    end

    def next_step_after_role_switch(user)
      if unverified_user.present?
        email_verification_form_path_for(user)
      elsif user.student?
        signup_done_path
      else
        educator_sheerid_form_path
      end
    end

    def skip_signup_done_for_tutor_users
      return if !current_user.is_tutor_user?

      redirect_back(fallback_location: signup_done_path)
    end

    def exit_newflow_signup_if_logged_in
      if signed_in?
        log_posthog(current_user, 'user_redirected_because_signed_in')
        redirect_back(fallback_location: profile_newflow_path(request.query_parameters))
      end
    end

    # Set by StaffSignupController#staff_signup so the shared "click the link
    # in the confirmation email" path (as opposed to entering the PIN) can
    # route staff users to the staff details step instead of SheerID. Both
    # roles share this action since role isn't distinguishable from the User
    # record alone at this point in signup (role is still :instructor).
    def staff_signup_in_progress?
      session.delete(:staff_signup_in_progress).present?
    end
  end
end
