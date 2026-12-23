require 'rails_helper'

module Newflow
  module LearnerSignup
    describe VerifyEmailByPin, type: :handler do
      before { disable_sfdc_client }

      let(:user) { FactoryBot.create(:user, state: 'unverified', role: :self_learner) }
      let(:email) { FactoryBot.create(:email_address, user: user) }

      it 'verifies the address and activates the user' do
        described_class.call(params: { confirm: { pin: email.confirmation_pin } }, email_address: email)

        expect(email.reload.verified).to be(true)
        expect(user.reload.state).to eq('activated')
      end

      it 'counts each wrong PIN exactly once' do
        2.times do
          described_class.call(params: { confirm: { pin: 'nope' } }, email_address: email)
        end

        expect(ConfirmByPin.sequential_failure_for(email).length).to eq 2
      end
    end
  end
end
