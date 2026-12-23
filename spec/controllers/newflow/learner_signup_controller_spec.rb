require 'rails_helper'

module Newflow
  describe LearnerSignupController, type: :controller do
    let(:user) do
      FactoryBot.create(:user_with_emails, state: User::UNVERIFIED, role: :self_learner, emails_count: 1)
    end
    let(:email_address) { user.email_addresses.first }

    before do
      user.email_addresses.update_all(verified: false, confirmation_sent_at: nil)
      allow_any_instance_of(described_class).to receive(:unverified_user).and_return(user)
      allow(OXPosthog).to receive(:log)
    end

    describe 'GET #learner_email_verification_form' do
      render_views

      it 'offers the resend and change-email actions' do
        get(:learner_email_verification_form)

        expect(response.status).to eq(200)
        expect(response.body).to include(learner_resend_signup_email_path)
        expect(response.body).to include(learner_change_signup_email_form_path)
      end
    end

    describe 'POST #learner_resend_signup_email' do
      it 'resends the email and returns to the PIN screen' do
        expect {
          post(:learner_resend_signup_email)
        }.to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

        expect(response).to redirect_to(learner_email_verification_form_path)
        expect(flash[:notice]).to eq I18n.t(
          :"login_signup_form.signup_email_resent", email: ERB::Util.html_escape(email_address.value)
        )
        expect(OXPosthog).to have_received(:log).with(
          user, 'self_learner_resent_signup_email', hash_including(role: user.role)
        )
      end

      it 'asks the user to wait when the email was just sent' do
        user.email_addresses.update_all(confirmation_sent_at: 10.seconds.ago)

        expect {
          post(:learner_resend_signup_email)
        }.not_to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

        expect(flash[:alert]).to eq I18n.t(:"login_signup_form.signup_email_resent_too_soon")
      end
    end

    describe 'POST #learner_change_signup_email' do
      it 'sends a new PIN and returns to the PIN screen' do
        post(:learner_change_signup_email, params: { change_signup_email: { email: 'newemail@openstax.org' } })

        expect(response).to redirect_to(learner_email_verification_form_path)
        expect(flash[:notice]).to eq I18n.t(
          :"login_signup_form.signup_email_changed", email: 'newemail@openstax.org'
        )
      end

      it 'resends under the resend limits when the same address is entered again' do
        user.email_addresses.update_all(confirmation_sent_at: 10.seconds.ago)

        expect {
          post(:learner_change_signup_email, params: { change_signup_email: { email: email_address.value } })
        }.not_to have_enqueued_mail(NewflowMailer, :signup_email_confirmation)

        expect(response).to redirect_to(learner_email_verification_form_path)
        expect(flash[:alert]).to eq I18n.t(:"login_signup_form.signup_email_resent_too_soon")
      end
    end

    describe 'POST #learner_verify_email_by_pin' do
      it 'captures the failure with an allowlisted reason' do
        post(:learner_verify_email_by_pin, params: { confirm: { pin: 'nope' } })

        expect(response).to render_template(:learner_email_verification_form)
        expect(OXPosthog).to have_received(:log).with(
          user, 'self_learner_verified_email_failed', { role: user.role, reason: 'pin_not_correct' }
        )
      end
    end
  end
end
