module Newflow
  class EducatorSignupController < SignupController
    include EducatorSignupHelper

    skip_forgery_protection(only: :sheerid_webhook)

    before_action(:prevent_caching, only: :sheerid_webhook)
    before_action(:exit_newflow_signup_if_logged_in, only: :educator_signup_form)
    before_action(:restart_signup_if_missing_unverified_user, only: %i[
        educator_change_signup_email_form
        educator_change_signup_email
        educator_email_verification_form
        educator_verify_email_by_pin
        educator_resend_signup_email
      ]
    )
    before_action(:newflow_authenticate_user!, only: %i[
        educator_sheerid_form
        educator_add_school_email
        educator_profile_form
        educator_complete_profile
        educator_pending_cs_verification
        educator_cs_verification_form
        educator_cs_verification_request
      ]
    )
    before_action(:store_if_sheerid_is_unviable_for_user, only: :educator_profile_form)
    before_action(:store_sheerid_verification_for_user, only: :educator_profile_form)
    before_action(:exit_signup_if_steps_complete, only: %i[
        educator_sheerid_form
        educator_add_school_email
        educator_profile_form
        educator_cs_verification_form
      ]
    )

    def educator_signup
      if verify_recaptcha_with_fallback
        handle_with(
          EducatorSignup::SignupForm,
          contracts_required: !contracts_not_required,
          client_app: get_client_app,
          is_BRI_book: is_BRI_book_adopter?,
          success: lambda {
            @user = @handler_result.outputs.user
            save_unverified_user(@user.id)
            log_data = { user: @user }
            if stored_url.present?
              log_data[:redirect] = stored_url
            end
            security_log(:educator_began_signup, log_data)
            log_posthog(@user, 'educator_started_signup', { role: @user.role })
            clear_cache_BRI_marketing
            redirect_to(educator_email_verification_form_path)
          },
          failure: lambda {
            security_log(:educator_sign_up_failed, { reason: @handler_result.errors.map(&:code), email: @handler_result.outputs.email })
            render :educator_signup_form
          }
        )
      else
        render :educator_signup_form
      end
    end

    def educator_change_signup_email_form
      @email = unverified_email_address.value
      @total_steps = 4
    end

    def educator_change_signup_email
      if verify_recaptcha_with_fallback
        handle_with(
          ChangeSignupEmail,
          user: unverified_user,
          email_address: unverified_email_address,
          success: lambda {
            after_signup_email_change(
              verification_form_path: educator_email_verification_form_path,
              resend_posthog_event: 'educator_resent_signup_email'
            )
          },
          failure: lambda {
            @email = unverified_email_address.value
            render :educator_change_signup_email_form
          }
        )
      else
        @email = unverified_email_address.value
        render :educator_change_signup_email_form
      end
    end

    def educator_email_verification_form
      @total_steps = 4
      @first_name = unverified_user.first_name
      @email = unverified_email_address.value
      @resend_wait_seconds = ResendSignupEmail.seconds_until_allowed(unverified_email_address)
    end

    def educator_verify_email_by_pin
      handle_with(
        EducatorSignup::VerifyEmailByPin,
        email_address: unverified_email_address,
        success: lambda {
          @email = unverified_email_address.value
          clear_unverified_user
          sign_in!(@handler_result.outputs.user)
          security_log(:educator_verified_email, email:@email)
          log_posthog(@handler_result.outputs.user, 'educator_verified_email', { role: @handler_result.outputs.user.role })
          redirect_to(educator_sheerid_form_path)
        },
        failure: lambda {
          @total_steps = 4
          @first_name = unverified_user.first_name
          @email = unverified_email_address.value
          @resend_wait_seconds = ResendSignupEmail.seconds_until_allowed(unverified_email_address)
          security_log(:educator_verify_email_failed, email: @email)
          log_posthog(unverified_user, 'educator_verified_email_failed', {
            role: unverified_user.role,
            reason: pin_failure_reason(@handler_result.errors)
          })
          render(:educator_email_verification_form)
        }
      )
    end

    def educator_resend_signup_email
      resend_signup_email(
        verification_form_path: educator_email_verification_form_path,
        posthog_event: 'educator_resent_signup_email'
      )
    end

    def educator_sheerid_form
      # "Use my current email anyway" - quietly suppress the gate for the
      # rest of this signup session and land back on this same page.
      if params[:use_current_email].present?
        session[SKIP_SCHOOL_EMAIL_GATE_SESSION_KEY] = true
        security_log(:educator_used_current_email_for_sheerid, user: current_user)
        redirect_to(educator_sheerid_form_path) and return
      end

      @show_school_email_gate = show_school_email_gate?
      @on_file_email = on_file_email_for_sheerid
      @sheerid_url = generate_sheer_id_url(user: current_user)
      log_posthog(current_user, 'educator_view_sheer_id_form')
      security_log(:user_viewed_sheerid_form, user: current_user)
    end

    # Submits the inline "School email" field on the SheerID gate banner:
    # adds it as a new (unverified) ContactInfo on the current user and
    # sends the standard confirmation PIN, then returns to the SheerID
    # step, which now pre-fills with the new school email.
    def educator_add_school_email
      handle_with(
        EducatorSignup::AddSchoolEmail,
        user: current_user,
        success: lambda {
          # CreateEmailForUser (invoked by the handler) already writes the
          # :email_added_to_user SecurityLog entry - no need to duplicate it here.
          log_posthog(current_user, 'educator_added_school_email')
          redirect_to(educator_sheerid_form_path)
        },
        failure: lambda {
          @show_school_email_gate = true
          @on_file_email = on_file_email_for_sheerid
          @sheerid_url = generate_sheer_id_url(user: current_user)
          render(:educator_sheerid_form)
        }
      )
    end

    # SheerID makes a POST request to this endpoint when it verifies an educator
    # http://developer.sheerid.com/program-settings#webhooks
    def sheerid_webhook
      handle_with(
        EducatorSignup::SheeridWebhook,
        verification_id: sheerid_provided_verification_id_param,
        success: lambda {
          security_log(:sheerid_webhook_received, { data: @handler_result })
          render(status: :ok, plain: 'Success')
        },
        failure: lambda {
          security_log(:sheerid_webhook_failed, { data: @handler_result })
          Sentry.capture_message(
            '[SheerID Webhook] Failed!',
            extra: {
              verification_id: sheerid_provided_verification_id_param,
              reason: @handler_result.errors.first.code
            }
          )
          render(status: :unprocessable_entity)
        }
      )
    end

    def educator_profile_form
      @book_titles = book_data.titles
      @books_by_subject = book_data.books_by_subject
      security_log(:user_viewed_profile_form, form_name: action_name, user: current_user)
      log_posthog(current_user, 'educator_viewed_profile_form')
    end

    def educator_complete_profile
      handle_with(
        EducatorSignup::CompleteProfile,
        user: current_user,
        success: lambda {
          user = @handler_result.outputs.user
          log_posthog(user, 'educator_complete_profile', {
            educator_specific_role: user.role,
            using_openstax_how: user.using_openstax_how,
            who_chooses_books: user.who_chooses_books,
            books_used: user.which_books,
            books_used_count: user.books_used_details&.keys&.length || 0,
            total_students: user.how_many_students,
            did_use_sheerid: !user.is_educator_pending_cs_verification,
            is_cs_form: !!user.is_educator_pending_cs_verification,
            expected_start_semester: user.expected_start_semester
          })
          security_log(:user_profile_complete, { user: user })
          log_posthog(user, 'educator_cs_review_requested') if @handler_result.outputs.requested_cs_review
          clear_incomplete_educator

          if user.is_educator_pending_cs_verification?
            redirect_to(educator_pending_cs_verification_path)
          else
            redirect_to(signup_done_path)
          end
        },
        failure: lambda {
          @book_titles = book_data.titles
          @books_by_subject = book_data.books_by_subject
          security_log(:educator_sign_up_failed, user: current_user, reason: @handler_result.errors)
          log_posthog(current_user, 'educator_complete_profile_failed')
          if @handler_result.outputs.is_on_cs_form
            redirect_to(educator_cs_verification_form_url, alert: "Please check your input and try again. Email address and School Name are required fields.")
          else
            render :educator_profile_form
          end
        }
      )
    end

    def educator_pending_cs_verification
      security_log(:user_sent_to_cs_for_review, user: current_user)
      @email_address = current_user.email_addresses.last&.value
      log_posthog(current_user, 'educator_sent_to_cs_for_review')
    end

    private #################

    def store_if_sheerid_is_unviable_for_user
      if is_school_not_supported_by_sheerid? || is_country_not_supported_by_sheerid?
        current_user.update!(is_sheerid_unviable: true)
        security_log(:user_not_viable_for_sheerid, user: current_user)
      end
    end

    def exit_signup_if_steps_complete
      case true
      when current_user.is_educator_pending_cs_verification? && !(current_user.confirmed_faculty? || current_user.rejected_faculty?)
        redirect_to(educator_pending_cs_verification_path)
      when (current_user.confirmed_faculty? || current_user.rejected_faculty?) && current_user.is_profile_complete?
        redirect_back(fallback_location: profile_newflow_path)
      when %w[educator_sheerid_form educator_add_school_email].include?(action_name) &&
           (current_user.step_3_complete? || current_user.is_sheerid_unviable?)
        redirect_to(educator_profile_form_path)
      when action_name == 'educator_profile_form' && current_user.is_profile_complete?
        redirect_to(profile_newflow_path)
      end
    end

    def book_data
      @book_data ||= FetchBookData.new
    end

    def store_sheerid_verification_for_user
      if sheerid_provided_verification_id_param.present? && current_user.sheerid_verification_id.blank?
        # Persist a placeholder row -- the webhook fills in the real details
        # later, but the admin panel and user-resolution-by-verification-id
        # need a row to exist as soon as we know the id.
        SheeridVerification.find_or_create_by!(
          verification_id: sheerid_provided_verification_id_param
        ) do |verification|
          verification.current_step = 'pending'
        end

        # update the user
        current_user.update!(sheerid_verification_id: sheerid_provided_verification_id_param)

        # log it
        SecurityLog.create!(
          event_type: :sheerid_verification_id_added_to_user_during_signup,
          user: current_user,
          event_data: { verification_id: sheerid_provided_verification_id_param }
        )
      end
    end
  end
end
