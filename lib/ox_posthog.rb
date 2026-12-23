require 'posthog'

class OXPosthog
  SCHOOL_IDENTIFY_TTL = 24.hours
  SCHOOL_IDENTIFY_CACHE_LIMIT = 10_000
  IDENTIFIED_SCHOOLS = Concurrent::Map.new

  def self.posthog
    @posthog ||= PostHog::Client.new(
      api_key: Rails.application.secrets.posthog_project_api_key,
      host: "https://us.i.posthog.com",
      on_error: Proc.new { |status, msg| Rails.logger.error("[PostHog] Error #{status}: #{msg}") },
      test_mode: Rails.env.test?,
    )
  end

  def self.release_props
    release = Rails.application.secrets.release_version.presence
    release ? { '$release_id': release } : {}
  end

  # Capture a named event for a user from anywhere in the app (controllers, handlers, jobs, etc.)
  # extra_props are merged into the event at the top level (alongside $set/$set_once).
  def self.log(user, event, extra_props = {})
    return if user.nil? || user.is_anonymous? || Rails.env.test?
    authentications = user.authentications.to_a
    has_external_id = user.has_external_id?
    person_properties = {
      role: user.role,
      faculty_status: user.faculty_status,
      school: user.school&.id,
      salesforce_school_id: user.school&.salesforce_id,
      recent_authentication_provider: authentications.max_by(&:id)&.provider,
      authentication_method_count: authentications.size,
      adopter_status: user.adopter_status,
      using_openstax_how: user.using_openstax_how,
      account_state: user.state,
      school_type: user.school_type,
      school_location: user.school_location,
      is_profile_complete: user.is_profile_complete,
      is_sheerid_verified: user.is_sheerid_verified,
      which_books: user.which_books,
      how_many_students: user.how_many_students,
      title_1_school: user.title_1_school,
      country_code: user.country_code,
      receive_newsletter: user.receive_newsletter,
      is_administrator: user.is_administrator,
      has_external_id: has_external_id,
    }
    unless user.student?
      person_properties.merge!(
        email: user.best_email_address_for_salesforce,
        name: user.full_name,
        salesforce_contact_id: user.salesforce_contact_id,
        salesforce_lead_id: user.salesforce_lead_id,
      )
    end
    attrs = {
      distinct_id: user.uuid,
      event: event,
      properties: {
        # Server events would otherwise be geo-resolved from this server's IP,
        # clobbering the person's real (client-side) geo properties.
        '$geoip_disable': true,
        **release_props,
        '$set': person_properties,
        '$set_once': {
          uuid: user.uuid,
          created_at: user.created_at&.iso8601,
          activated_at: user.activated_at&.iso8601,
          signup_flow: user.is_newflow ? 'newflow' : 'legacy',
        },
        **extra_props
      }
    }
    # ExternalIds are only ever set by Assignable, whose LMS launches carry no
    # client_id -- an external id is how we know this is an Assignable user
    # (the same rule as the API's `assignable_user`).
    attrs[:properties][:client_app] ||= 'Assignable' if has_external_id
    attrs[:groups] = { school: user.school.id.to_s } if user.school
    posthog.capture(attrs)
    identify_school(user.school) if user.school
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Capture a named event that has no resolved user -- e.g. a login or password
  # reset attempt for an email that matches no account. Keyed on the anonymous
  # posthog-js distinct_id so it lines up with the browser session, with the
  # $set/$set_once person-properties dropped (there is no person to resolve).
  def self.log_anonymous(distinct_id, event, extra_props = {})
    return if distinct_id.blank? || Rails.env.test?
    posthog.capture(
      distinct_id: distinct_id,
      event: event,
      properties: {
        '$process_person_profile': false,
        '$geoip_disable': true,
        **release_props,
        **extra_props
      }
    )
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  def self.identify_school(school)
    return if school.nil? || Rails.env.test?
    properties = {
      name: school.name,
      salesforce_id: school.salesforce_id,
      city: school.city,
      state: school.state,
      country: school.country,
      type: school.type,
      location: school.location,
      has_assignable_contacts: school.has_assignable_contacts,
      assignable_integrated: school.assignable_integrated,
      assignable_integration_possible: school.assignable_integration_possible,
    }
    sent = IDENTIFIED_SCHOOLS[school.id]
    return if sent && sent[:properties] == properties && Time.current - sent[:at] < SCHOOL_IDENTIFY_TTL

    posthog.group_identify(group_type: 'school', group_key: school.id.to_s, properties: properties)
    IDENTIFIED_SCHOOLS.clear if IDENTIFIED_SCHOOLS.size > SCHOOL_IDENTIFY_CACHE_LIMIT
    IDENTIFIED_SCHOOLS[school.id] = { properties: properties, at: Time.current }
  rescue StandardError => e
    Sentry.capture_exception(e)
  end

  # Flushes the queue only if this process created a client; the client is
  # lazy, so a process that never sent an event has nothing to flush.
  def self.shutdown
    @posthog&.shutdown(timeout: 3)
  rescue StandardError => e
    Rails.logger.error("[PostHog] Shutdown failed: #{e.message}")
    false
  end
end
