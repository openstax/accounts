require 'rails_helper'

module Newflow
  describe EducatorSignupController, type: :controller do
    before { turn_on_educator_feature_flag }

    describe 'GET #educator_signup_form' do
      it 'renders educator signup_form' do
        get(:educator_signup_form)
        expect(response).to  render_template(:educator_signup_form)
      end
    end

    describe 'GET #educator_profile_form' do
      render_views
      let(:user) { FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE, school_type: school_type, is_profile_complete: false) }

      before do
        allow_any_instance_of(FetchBookData).to receive(:titles).and_return([])
        controller.sign_in!(user)
      end

      context 'when the user is affiliated with a K-12 school' do
        let(:school_type) { :k12_school }

        it 'labels the instructor role radio as "K-12 Teacher"' do
          get(:educator_profile_form)
          expect(response.body).to include('K-12 Teacher')
          expect(response.body).to_not match(/>\s*Instructor\s*</)
        end
      end

      context 'when the user has a default (non-K-12) school type' do
        let(:school_type) { :college }

        it 'labels the instructor role radio as "Instructor"' do
          get(:educator_profile_form)
          expect(response.body).to match(/>\s*Instructor\s*</)
          expect(response.body).to_not include('K-12 Teacher')
        end
      end
    end

    describe 'GET #educator_sheerid_form' do
      render_views
      let(:user) { FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE, is_profile_complete: false) }

      before { controller.sign_in!(user) }

      context "when the user's on-file email does not look like a school email" do
        before { FactoryBot.create(:email_address, user: user, value: 'j.delgado@gmail.com', verified: true) }

        it 'shows the school-email gate banner naming the current email' do
          get(:educator_sheerid_form)
          expect(response.body).to include(I18n.t(:"login_signup_form.school_email_gate_title"))
          expect(response.body).to include('j.delgado@gmail.com')
        end
      end

      context "when the user's on-file email already looks like a school email" do
        before { FactoryBot.create(:email_address, user: user, value: 'j.delgado@rice.edu', verified: true) }

        it 'does not show the school-email gate banner' do
          get(:educator_sheerid_form)
          expect(response.body).to_not include(I18n.t(:"login_signup_form.school_email_gate_title"))
        end
      end

      context 'when the user previously chose to use their current email anyway' do
        before do
          FactoryBot.create(:email_address, user: user, value: 'j.delgado@gmail.com', verified: true)
          session[Newflow::EducatorSignupHelper::SKIP_SCHOOL_EMAIL_GATE_SESSION_KEY] = true
        end

        it 'does not show the school-email gate banner' do
          get(:educator_sheerid_form)
          expect(response.body).to_not include(I18n.t(:"login_signup_form.school_email_gate_title"))
        end
      end

      context 'when the user clicks "use my current email anyway"' do
        before { FactoryBot.create(:email_address, user: user, value: 'j.delgado@gmail.com', verified: true) }

        it 'sets the session flag and redirects back to the sheerid form' do
          get(:educator_sheerid_form, params: { use_current_email: true })
          expect(response).to redirect_to(educator_sheerid_form_path)
          expect(session[Newflow::EducatorSignupHelper::SKIP_SCHOOL_EMAIL_GATE_SESSION_KEY]).to eq true
        end
      end
    end

    describe 'POST #educator_add_school_email' do
      let(:user) { FactoryBot.create(:user, role: User::INSTRUCTOR_ROLE, is_profile_complete: false) }

      before do
        FactoryBot.create(:email_address, user: user, value: 'j.delgado@gmail.com', verified: true)
        controller.sign_in!(user)
      end

      context 'with a valid school email' do
        let(:params) { { school_email: { email: 'j.delgado@rice.edu' } } }

        it 'adds it as a new ContactInfo on the user and redirects to the sheerid form' do
          expect {
            post(:educator_add_school_email, params: params)
          }.to change(user.email_addresses, :count).from(1).to(2)

          expect(user.email_addresses.find_by(value: 'j.delgado@rice.edu').is_school_issued).to eq true
          expect(response).to redirect_to(educator_sheerid_form_path)
        end

        it 'sends the standard confirmation PIN email to the new address' do
          expect_any_instance_of(NewflowMailer).to(
            receive(:signup_email_confirmation).once.and_call_original
          )
          post(:educator_add_school_email, params: params)
          perform_enqueued_jobs
        end
      end

      context 'with a blank email' do
        render_views
        let(:params) { { school_email: { email: '' } } }

        it 're-renders the sheerid form with the gate showing' do
          post(:educator_add_school_email, params: params)
          expect(response).to render_template(:educator_sheerid_form)
          expect(response.body).to include(I18n.t(:"login_signup_form.school_email_gate_title"))
        end
      end
    end

    describe 'POST #educator_signup' do
      before do
        load('db/seeds.rb') # create the FinePrint contracts
      end

      it 'calls Handlers::EducatorSignup::SignupForm' do
        expect_any_instance_of(EducatorSignup::SignupForm).to receive(:call).once.and_call_original
        post(:educator_signup)
      end

      context 'success' do
        let(:params) do
          {
            signup: {
              first_name: 'Bryan',
              last_name: 'Dimas',
              email: 'user2@openstax.org',
              password: 'password',
              phone_number: Faker::PhoneNumber.phone_number_with_country_code,
              newsletter: false,
              terms_accepted: true,
              contract_1_id: FinePrint::Contract.first.id,
              contract_2_id: FinePrint::Contract.second.id,
              role: :instructor
            }
          }
        end

        it 'saves unverified user in the session' do
          expect_any_instance_of(described_class).to receive(:save_unverified_user).and_call_original
          post(:educator_signup, params: params)
        end

        it 'creates a security log' do
          expect {
            post(:educator_signup, params: params)
          }.to change {
            SecurityLog.where(event_type: :educator_began_signup, user: User.last).count
          }
        end

        it 'includes redirect URL in security log message when present' do
          redirect_url = "https://openstax.org/books/chemistry-2e"
          # GET educator_signup_form with `?r=URL` stores the url
          get(:educator_signup_form, params: { r: redirect_url })

          post(:educator_signup, params: params)

          log = SecurityLog.where(event_type: :educator_began_signup).last
          expect(log.event_data['redirect']).to eq(redirect_url)
        end

        it 'does not include redirect URL in security log message when absent' do
          post(:educator_signup, params: params)

          log = SecurityLog.where(event_type: :educator_began_signup).last
          expect(log.event_data['redirect']).to be_nil
        end

        it 'redirects to educator_email_verification_form_path' do
          post(:educator_signup, params: params)
          expect(response).to  redirect_to(educator_email_verification_form_path)
        end
      end

      context 'failure' do
        let(:params) do
          {
            signup: {
              first_name: 'Bryan',
              last_name: 'Dimas',
              email: '1', # cause it to fail
              password: 'password',
              phone_number: Faker::PhoneNumber.phone_number_with_country_code,
              newsletter: false,
              terms_accepted: true,
              contract_1_id: FinePrint::Contract.first.id,
              contract_2_id: FinePrint::Contract.second.id,
              role: :instructor
            }
          }
        end

        it 'renders instructor signup form with errors' do
          post(:educator_signup, params: params)

          expect(response).to render_template(:educator_signup_form)
          expect(assigns(:"handler_result").errors).to  be_present
        end

        it 'creates a security log' do
          EmailDomainMxValidator.strategy = EmailDomainMxValidator::FakeStrategy.new(expecting: false)

          expect {
            post(:educator_signup, params: params)
          }.to change {
            SecurityLog.educator_sign_up_failed.count
          }
        end
      end

      context 'when recaptcha is disabled' do
        let(:params) do
          {
            signup: {
              first_name: Faker::Name.first_name,
              last_name: Faker::Name.last_name,
              email: 'user2@openstax.org',
              password: 'password',
              phone_number: Faker::PhoneNumber.phone_number_with_country_code,
              newsletter: false,
              terms_accepted: true,
              contract_1_id: FinePrint::Contract.first.id,
              contract_2_id: FinePrint::Contract.second.id,
              role: :instructor
            }
          }
        end

        before do
          allow(Settings::Recaptcha).to receive(:disabled?) { true }
        end

        it 'bypasses recaptcha verification and allows signup' do
          expect_any_instance_of(described_class).not_to receive(:verify_recaptcha)
          post(:educator_signup, params: params)
          expect(response).to redirect_to(educator_email_verification_form_path)
        end
      end
    end

    describe 'POST #educator_change_signup_email' do
      let(:user) { create_newflow_user('original@openstax.org') }

      before do
        user.update_attribute('state', 'unverified')
        user.email_addresses.first.update!(verified: false)
        allow_any_instance_of(described_class).to receive(:unverified_user).and_return(user)
        allow(OXPosthog).to receive(:log)
      end

      context 'success' do
        let(:params) {
          {
            change_signup_email: {
              email: 'newemail@openstax.org'
            }
          }
        }

        it 'sends a new PIN and returns to the PIN screen' do
          expect {
            post(:educator_change_signup_email, params: params)
          }.to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

          expect(response).to redirect_to(educator_email_verification_form_path)
          expect(flash[:notice]).to eq I18n.t(
            :"login_signup_form.signup_email_changed", email: 'newemail@openstax.org'
          )
          expect(SecurityLog.where(event_type: :signup_email_changed, user: user)).to exist
        end
      end

      context 'when the same address is entered again' do
        let(:params) { { change_signup_email: { email: 'Original@OpenStax.org' } } }

        it 'resends it under the resend limits' do
          user.email_addresses.update_all(confirmation_sent_at: nil)

          expect {
            post(:educator_change_signup_email, params: params)
          }.to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

          expect(response).to redirect_to(educator_email_verification_form_path)
          expect(SecurityLog.where(event_type: :signup_email_resent, user: user)).to exist
        end

        it 'asks the user to wait when the email was just sent' do
          user.email_addresses.update_all(confirmation_sent_at: 10.seconds.ago)

          expect {
            post(:educator_change_signup_email, params: params)
          }.not_to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

          expect(response).to redirect_to(educator_email_verification_form_path)
          expect(flash[:alert]).to eq I18n.t(:"login_signup_form.signup_email_resent_too_soon")
        end
      end

      context 'when the hourly email limit is used up' do
        let(:params) { { change_signup_email: { email: 'newemail@openstax.org' } } }

        before do
          Newflow::ResendSignupEmail::HOURLY_LIMIT.times do
            SecurityLog.create!(user: user, event_type: :signup_email_changed)
          end
        end

        it 'keeps the address and shows the limit on the form' do
          expect {
            post(:educator_change_signup_email, params: params)
          }.not_to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

          expect(response).to render_template(:educator_change_signup_email_form)
          expect(user.email_addresses.first.reload.value).to eq 'original@openstax.org'
        end
      end

      context 'failure' do
        params = {
          change_signup_email: {
            email: '' # cause a failure
          }
        }

        it 'renders educator_change_signup_email_form' do
          user = User.last

          post(:educator_change_signup_email, params: params)
          expect(response).to render_template(:educator_change_signup_email_form)
        end
      end

      context 'when recaptcha is disabled' do
        let(:params) {
          {
            change_signup_email: {
              email: 'newemail@openstax.org'
            }
          }
        }

        before do
          allow(Settings::Recaptcha).to receive(:disabled?) { true }
        end

        it 'bypasses recaptcha verification and allows email change' do
          expect_any_instance_of(described_class).not_to receive(:verify_recaptcha)
          post(:educator_change_signup_email, params: params)
          expect(response).to redirect_to(educator_email_verification_form_path)
        end
      end
    end

    describe 'GET #educator_email_verification_form' do
      context 'with current incomplete educator' do
        before { allow_any_instance_of(described_class).to receive(:unverified_user).and_return(user) }

        let(:user) { FactoryBot.create(:user_with_emails, state: User::UNVERIFIED) }

        it 'renders correct template' do
          get(:educator_email_verification_form)
          expect(response).to render_template(:educator_email_verification_form)
        end
      end
    end

    describe 'the PIN screen escape hatches' do
      render_views

      let(:user) { FactoryBot.create(:user_with_emails, state: User::UNVERIFIED, emails_count: 1) }

      before do
        user.email_addresses.update_all(verified: false)
        allow_any_instance_of(described_class).to receive(:unverified_user).and_return(user)
      end

      it 'offers to resend the email and to change the address, outside the PIN form' do
        get(:educator_email_verification_form)

        page = Capybara.string(response.body)
        expect(page).to have_css(
          "form.signup-alternatives__form[action='#{educator_resend_signup_email_path}']"
        )
        expect(page).to have_link(href: educator_change_signup_email_form_path)
        expect(page).not_to have_css("form[action='#{educator_verify_pin_path}'] form")
      end
    end

    describe 'POST #educator_verify_email_by_pin' do
      let(:user) { FactoryBot.create(:user_with_emails, state: User::UNVERIFIED, emails_count: 1) }

      before do
        user.email_addresses.update_all(verified: false)
        allow_any_instance_of(described_class).to receive(:unverified_user).and_return(user)
        allow(OXPosthog).to receive(:log)
      end

      it 'tags a wrong PIN with an allowlisted reason and nothing else' do
        post(:educator_verify_email_by_pin, params: { confirm: { pin: '000000x' } })

        expect(response).to render_template(:educator_email_verification_form)
        expect(OXPosthog).to have_received(:log).with(
          user, 'educator_verified_email_failed', { role: user.role, reason: 'pin_not_correct' }
        )
      end

      it 'tags a locked-out attempt as attempts_exhausted' do
        email = user.email_addresses.first
        ConfirmByPin.sequential_failure_for(email).update!(length: ConfirmByPin.max_pin_failures)

        post(:educator_verify_email_by_pin, params: { confirm: { pin: email.confirmation_pin } })

        expect(OXPosthog).to have_received(:log).with(
          user, 'educator_verified_email_failed', hash_including(reason: 'attempts_exhausted')
        )
      end
    end

    describe 'POST #educator_resend_signup_email' do
      let(:user) { FactoryBot.create(:user_with_emails, state: User::UNVERIFIED, emails_count: 1) }

      before do
        user.email_addresses.update_all(verified: false, confirmation_sent_at: nil)
        allow_any_instance_of(described_class).to receive(:unverified_user).and_return(user)
        allow(OXPosthog).to receive(:log)
      end

      it 'resends the email and returns to the PIN screen' do
        expect {
          post(:educator_resend_signup_email)
        }.to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

        expect(response).to redirect_to(educator_email_verification_form_path)
        expect(flash[:notice]).to eq I18n.t(
          :"login_signup_form.signup_email_resent",
          email: ERB::Util.html_escape(user.email_addresses.first.value)
        )
        expect(OXPosthog).to have_received(:log).with(
          user, 'educator_resent_signup_email', hash_including(role: user.role)
        )
        expect(SecurityLog.where(event_type: :signup_email_resent, user: user)).to exist
      end

      it 'asks the user to wait when the email was just sent' do
        user.email_addresses.update_all(confirmation_sent_at: 10.seconds.ago)

        expect {
          post(:educator_resend_signup_email)
        }.not_to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

        expect(response).to redirect_to(educator_email_verification_form_path)
        expect(flash[:alert]).to eq I18n.t(:"login_signup_form.signup_email_resent_too_soon")
      end

      it 'tells the user when the hourly limit is reached' do
        5.times { SecurityLog.create!(user: user, event_type: :signup_email_resent) }

        expect {
          post(:educator_resend_signup_email)
        }.not_to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

        expect(response).to redirect_to(educator_email_verification_form_path)
        expect(flash[:alert]).to eq I18n.t(:"login_signup_form.signup_email_resend_limit_reached")
      end

      it 'restarts signup when there is no signup in progress' do
        allow_any_instance_of(described_class).to receive(:unverified_user).and_call_original

        post(:educator_resend_signup_email)

        expect(response).to redirect_to(newflow_signup_path)
      end
    end


    describe 'POST #sheerid_webhook' do
      let(:handler) { EducatorSignup::SheeridWebhook }

      let(:params) do
        { 'verificationId': Faker::Alphanumeric.alphanumeric(number: 24) }
      end

      it 'is processed by the lev handler' do
        expect(handler).to receive(:handle)

        post(:sheerid_webhook, params: params)
      end

      describe 'must be externally available' do
        before(:each) do
          allow(handler).to receive(:handle).and_return(true)
        end

        it 'is not forgery protected' do
          with_forgery_protection do
            expect_any_instance_of(ActionController::Base).not_to receive(:verify_authenticity_token)

            post(:sheerid_webhook, params: params)
          end
        end
      end
    end

    describe 'PostHog event for educator_complete_profile' do
      render_views
      let(:user) { create_newflow_user('educator@openstax.org', 'password', nil, nil, 'instructor') }

      before do
        disable_sfdc_client if defined?(disable_sfdc_client)
        allow(OXPosthog).to receive(:log)
        controller.sign_in! user
      end

      it 'includes expected_start_semester in the props hash' do
        post :educator_complete_profile, params: {
          signup: {
            school_name: 'Test School',
            educator_specific_role: 'instructor',
            using_openstax_how: 'as_primary',
            who_chooses_books: 'instructor',
            books_used: ['Algebra and Trigonometry'],
            books_used_details: {
              'Algebra and Trigonometry' => {
                'num_students_using_book' => '30',
                'how_using_book' => 'As the core textbook for my course'
              }
            },
            expected_start_semester: 'this_semester'
          }
        }

        expect(OXPosthog).to have_received(:log).with(
          kind_of(User),
          'educator_complete_profile',
          hash_including(expected_start_semester: 'this_semester')
        )
      end

      it 'sends nil for users on the as_future path' do
        post :educator_complete_profile, params: {
          signup: {
            school_name: 'Test School',
            educator_specific_role: 'instructor',
            using_openstax_how: 'as_future',
            who_chooses_books: 'instructor',
            books_of_interest: ['Algebra and Trigonometry'],
            books_used: [],
            expected_start_semester: 'this_semester'
          }
        }

        expect(OXPosthog).to have_received(:log).with(
          kind_of(User),
          'educator_complete_profile',
          hash_including(expected_start_semester: nil)
        )
      end
    end

    describe 'PostHog event for educator_cs_review_requested' do
      let(:user) { create_newflow_user('educator@openstax.org', 'password', nil, nil, 'instructor') }
      let(:signup_params) do
        {
          school_name: 'Test School',
          educator_specific_role: 'instructor',
          using_openstax_how: 'as_primary',
          who_chooses_books: 'instructor',
          books_used: ['Algebra and Trigonometry'],
          books_used_details: {
            'Algebra and Trigonometry' => {
              'num_students_using_book' => '30',
              'how_using_book' => 'As the core textbook for my course'
            }
          }
        }
      end

      before do
        disable_sfdc_client if defined?(disable_sfdc_client)
        allow(OXPosthog).to receive(:log)
        controller.sign_in! user
      end

      it 'is sent once when the CS form sets requested_cs_verification_at' do
        post :educator_complete_profile, params: { signup: signup_params.merge(is_cs_form: 'true', school_issued_email: 'prof@school.edu') }

        expect(user.reload.requested_cs_verification_at).to be_present
        expect(OXPosthog).to have_received(:log).with(kind_of(User), 'educator_cs_review_requested', anything).once
      end

      it 'sends educator_faculty_status_changed with source cs_form when the form moves the status' do
        user.update!(faculty_status: User::REJECTED_BY_SHEERID)

        post :educator_complete_profile, params: {
          signup: signup_params.merge(is_cs_form: 'true', school_issued_email: 'prof@school.edu')
        }

        expect(OXPosthog).to have_received(:log).once.with(
          kind_of(User), 'educator_faculty_status_changed',
          from: User::REJECTED_BY_SHEERID, to: User::PENDING_FACULTY, source: 'cs_form'
        )
      end

      it 'is not sent for a normal profile submission' do
        post :educator_complete_profile, params: { signup: signup_params }

        expect(user.reload.requested_cs_verification_at).to be_nil
        expect(OXPosthog).not_to have_received(:log).with(anything, 'educator_cs_review_requested', anything)
      end

      it 'is not sent when the CS form fails validation' do
        post :educator_complete_profile, params: {
          signup: signup_params.merge(is_cs_form: 'true', school_issued_email: 'prof@school.edu', educator_specific_role: 'bogus')
        }

        expect(OXPosthog).not_to have_received(:log).with(anything, 'educator_cs_review_requested', anything)
      end

      it 'is not sent when the pending page is viewed' do
        user.update!(is_educator_pending_cs_verification: true)

        get :educator_pending_cs_verification

        expect(OXPosthog).not_to have_received(:log).with(anything, 'educator_cs_review_requested', anything)
      end
    end

    describe 'GET #educator_profile_form exit_signup_if_steps_complete' do
      # `is_educator_pending_cs_verification` is only cleared automatically by
      # `advance_faculty_status!`; a direct admin edit of faculty_status (a
      # deliberate ladder bypass, per FacultyStatusLadder) can leave it set on
      # an already-confirmed user. The old condition
      # `(!confirmed_faculty? || !rejected_faculty?)` was a tautology (a user
      # can never be both), so it always redirected such a user back to the
      # pending CS page even after CX approved them.
      let(:user) do
        u = create_newflow_user('cs-approved@openstax.org', 'password', nil, nil, 'instructor')
        u.update!(
          is_educator_pending_cs_verification: true,
          faculty_status: User::CONFIRMED_FACULTY,
          is_profile_complete: true
        )
        u
      end

      before { controller.sign_in!(user) }

      it 'does not redirect a CS-form user who is now confirmed_faculty with a complete profile to the pending CS page' do
        get(:educator_profile_form)
        expect(response).not_to redirect_to(educator_pending_cs_verification_path)
      end

      it 'still redirects a pending CS-form user (not yet confirmed or rejected) to the pending CS page' do
        user.update!(faculty_status: User::PENDING_FACULTY)
        get(:educator_profile_form)
        expect(response).to redirect_to(educator_pending_cs_verification_path)
      end
    end

    describe 'GET #educator_profile_form renders the expected_start_semester fieldset' do
      render_views
      let(:user) { create_newflow_user('educator2@openstax.org', 'password', nil, nil, 'instructor') }

      before do
        user.update!(is_profile_complete: false)
        controller.sign_in! user
      end

      context 'when the feature flag is off' do
        before { allow(Settings::FeatureFlags).to receive(:expected_start_semester_enabled).and_return(false) }

        it 'does not render the expected_start_semester fieldset' do
          get :educator_profile_form
          expect(response.body).not_to include(I18n.t(:"educator_profile_form.expected_start_semester"))
          expect(response.body).not_to include('signup[expected_start_semester]')
        end
      end

      context 'when the feature flag is on' do
        before { allow(Settings::FeatureFlags).to receive(:expected_start_semester_enabled).and_return(true) }

        it 'renders the expected_start_semester fieldset and the four options' do
          get :educator_profile_form
          expect(response.body).to include(I18n.t(:"educator_profile_form.expected_start_semester"))
          expect(response.body).to include('signup[expected_start_semester]')
          expect(response.body).to include('This semester')
          expect(response.body).to include('Next semester')
          expect(response.body).to include('Next academic year')
          expect(response.body).to include('Just exploring')
        end

        it 'renders the fieldset with display:none so JS shows it conditionally (Task 8)' do
          get :educator_profile_form
          expect(response.body).to match(/<fieldset[^>]*class="[^"]*expected-start-semester[^"]*"[^>]*style="display: none;?"/)
        end
      end
    end
  end
end
