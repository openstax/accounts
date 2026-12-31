module Newflow
  class SendSignupConfirmationEmail
    # Ahead of every other job. Priority rather than a new queue, so workers
    # started with an explicit QUEUES list still run it.
    PRIORITY = -20

    lev_routine

    protected ###############

    def exec(email_address:, show_pin: true)
      delivery = EmailDelivery.track_signup_confirmation!(email_address)
      # Stamped here and not in the mailer: a stamp that moved when a worker sent
      # the email would outlast the countdown already on the PIN screen.
      email_address.update_column(:confirmation_sent_at, Time.current)

      NewflowMailer.signup_email_confirmation(
        email_address: email_address, show_pin: show_pin, email_delivery_id: delivery.id
      ).deliver_later(priority: PRIORITY)

      outputs.email_delivery = delivery
    end
  end
end
