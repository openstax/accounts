# Applies a change to a user's book interests in Salesforce's Subject_Interest__c
# (on their Contact, or Lead while they are pending verification) through sfapi
# (POST /book-interests) and mirrors the result in users.which_books. That field is
# shared: the openstax.org interest form, sales reps' screen flows and Lead_Flow_Trigger
# all write it, so we never send a whole list. We send the books to add and remove and
# sfapi does the read-modify-write, retrying refused picklist values one at a time.
#
# Inputs:
#   user:   push for this user. Without one, sweeps every user with unsent
#           "Considering it" answers (the daily cron retries).
#   add:    abbreviations to add (the `Books` value set, i.e. CMS salesforce_abbreviation).
#   remove: abbreviations to remove. A book in both lists is removed.
# A user's unsent "Considering it" answers are always added too, and stamped sent.
#
# Never creates a Lead: the interest form's Leads are made by Pardot, and
# CreateOrUpdateSalesforceLead sends which_books when it makes one. A user sfapi
# finds no record for only gets which_books updated.
class PushBookInterest

  lev_routine transaction: :no_transaction, active_job_enqueue_options: { queue: :salesforce }

  def self.call_for_all_unpushed
    call(user: nil)
  end

  protected #################

  def exec(user: nil, add: [], remove: [])
    add = BookInterest.parse(add)
    remove = BookInterest.parse(remove)

    status.set_job_name(self.class.name)
    status.set_job_args(user: user&.to_global_id.to_s, add: add, remove: remove)

    unless Settings::Salesforce.push_book_interest_enabled
      log(:info, 'disabled (push_book_interest_enabled); skipping')
      BookInterest.update_user!(user, add: add, remove: remove) if user
      outputs.pushed_user_count = 0
      return
    end

    users = user ? [user] : users_with_unsent_interest
    outputs.pushed_user_count = users.count { |a_user| push_for_user(a_user, add, remove) }
  end

  private #################

  def unsent_scope(reports)
    reports.unpushed.where(status: 'considering').where.not(salesforce_book_name: nil)
  end

  def users_with_unsent_interest
    User.where(id: unsent_scope(AdoptionReport).select(:user_id).distinct)
  end

  # Failures are reported and swallowed so they can't stop a sweep; unsent rows
  # stay unsent for the next run.
  def push_for_user(user, add, remove)
    reports = unsent_scope(user.adoption_reports).order(:id).to_a
    to_add = BookInterest.apply(add + reports.map(&:salesforce_book_name), remove: remove)
    return false if to_add.empty? && remove.empty?

    response = Sfapi::Client.new.post('/book-interests', request_body(user, to_add, remove),
                                      read_timeout: Sfapi::Client::WRITE_READ_TIMEOUT)
    refused = BookInterest.parse(response['refused'])

    BookInterest.set_user!(user, BookInterest.parse(response['subject_interest']))
    report_refused(user, response, refused)
    stamp(reports.reject { |report| refused.include?(report.salesforce_book_name) })
    remember_contact(user, response)
    true
  rescue Sfapi::NotFound
    log(:info, "no Salesforce record for user_id=#{user.id}")
    BookInterest.update_user!(user, add: to_add, remove: remove)
    false
  rescue Sfapi::Conflict
    log(:info, "skipping user_id=#{user.id}: previous change still processing in Salesforce")
    false
  rescue Sfapi::Invalid
    Sentry.capture_message('PushBookInterest: sfapi rejected the change', level: :warning, extra: { user_id: user.id })
    false
  rescue Sfapi::Unavailable => e
    log(:warn, "sfapi unavailable pushing book interest for user_id=#{user.id}: #{e.message}")
    report_unavailable(e)
    false
  rescue StandardError => e
    log(:warn, "error pushing book interest for user_id=#{user.id}: #{e.class}")
    Sentry.capture_exception(e, extra: { user_id: user.id })
    false
  end

  def request_body(user, to_add, remove)
    {
      accounts_uuid: user.uuid,
      contact_id: user.salesforce_contact_id.presence,
      lead_id: user.salesforce_lead_id.presence,
      add: to_add,
      remove: remove,
      tracking_parameters: tracking_parameters
    }
  end

  def report_refused(user, response, refused)
    return if refused.empty?

    Sentry.capture_message('PushBookInterest: Salesforce refused some books',
                           level: :warning,
                           extra: { user_id: user.id, target: response['record_type'], refused: refused })
  end

  def stamp(reports)
    AdoptionReport.where(id: reports.map(&:id)).update_all(salesforce_pushed_at: Time.zone.now) if reports.any?
  end

  def remember_contact(user, response)
    record_id = response['record_id']
    return unless response['record_type'] == 'contact' && record_id.present?
    return if user.salesforce_contact_id == record_id

    user.update_column(:salesforce_contact_id, record_id)
  rescue StandardError => e
    log(:warn, "could not store the Contact id for user_id=#{user.id}: #{e.class}")
  end

  def report_unavailable(error)
    return if @unavailable_reported

    @unavailable_reported = true
    Sentry.capture_message("PushBookInterest: sfapi unavailable (#{error.class.name})", level: :warning)
  end

  # Salesforce copies this onto the Adoption__c a later report creates; sfapi fills it only when blank.
  def tracking_parameters
    "#{Rails.application.secrets.openstax_url}/accounts/i/account/books?related=MyOpenStax"
  end

  def log(level, message)
    Rails.logger.public_send(level, "[PushBookInterest] #{message}")
  end

end
