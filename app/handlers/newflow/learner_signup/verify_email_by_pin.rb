module Newflow
  module LearnerSignup
    class VerifyEmailByPin < VerifyUserEmailByPin
      # Confirming and activating are each idempotent, so resubmitting repairs a failed activation.
      lev_handler transaction: :no_transaction

      paramify :confirm do
        attribute :pin, type: String
        validates :pin, presence: true
      end

      protected ###############

      def authorized?
        true
      end

      def handle
        super
      end

      private #################

      # ActivateStudent only flips the user's state to `activated`; nothing in it is student-specific.
      def activate_user(claiming_user)
        transfer_errors_from(
          StudentSignup::ActivateStudent.call(user: claiming_user).errors, { type: :verbatim }, true
        )
      end

    end
  end
end
