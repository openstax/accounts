class ApplicationController < ActionController::Base
  layout 'application'

  before_action :authenticate_user!
  before_action :complete_signup_profile
  before_action :check_if_password_expired
  before_action :set_sentry_user

  fine_print_require :general_terms_of_use, :privacy_policy, unless: :disable_fine_print

  def disable_fine_print
    request.options? ||
    contracts_not_required ||
    current_user.is_anonymous?
  end

  def check_if_admin
    return true if Rails.env.test?
    is_admin?
  end

  def check_if_password_expired
    return true if request.format != :html || request.options?

    identity = current_user.identity
    return unless identity.try(:password_expired?)

    flash[:alert] = I18n.t(:"controllers.identities.password_expired")
    redirect_to(password_reset_path)
  end

  def return_url_specified_and_allowed?
    # This returns true if `save_redirect` actually saved the URL
    params[:r] && params[:r] == stored_url
  end

  include Lev::HandleWith

  def set_sentry_user
    return if current_user.is_anonymous?
    Sentry.set_user(uuid: current_user.uuid)
  end

  # client_app (the OAuth app that sent the user here, from the session) and
  # return_to (host and first path segment of the stored `r=` URL) ride along
  # on every event so funnels can be segmented by originating product.
  # $session_id ties the event to the visit it came from. Explicit extra_props
  # values win over both.
  def log_posthog(user, event, extra_props = {})
    OXPosthog.log(user, event, posthog_browser_props.merge(extra_props))
  end

  # Capture an event when there is no resolved user (e.g. a failed login or
  # password reset for an unknown email), keyed on the browser's anonymous
  # posthog-js distinct_id so these attempts are finally visible in PostHog.
  def log_posthog_anonymous(event, extra_props = {})
    OXPosthog.log_anonymous(posthog_anonymous_distinct_id, event, posthog_session_props.merge(extra_props))
  end

  POSTHOG_SESSION_IDLE_MS = 30.minutes.in_milliseconds
  POSTHOG_SESSION_MAX_MS = 24.hours.in_milliseconds
  POSTHOG_SESSION_ID_REGEX = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  def posthog_browser_props
    { client_app: get_client_app&.name, return_to: posthog_return_to }.compact.merge(posthog_session_props)
  end

  def posthog_return_to
    uri = Addressable::URI.parse(stored_url)
    return if uri.nil? || uri.host.blank?

    [uri.host, uri.path.to_s.split('/').reject(&:blank?).first].compact.join('/')
  rescue Addressable::URI::InvalidURIError
    nil
  end

  def posthog_session_props
    { '$session_id': posthog_session_id }.compact
  end

  def posthog_anonymous_distinct_id
    distinct_id = posthog_cookie['distinct_id']
    distinct_id if distinct_id.is_a?(String) && distinct_id.present?
  end

  # posthog-js keeps `$sesid` as [last activity ms, session id, session start ms].
  # Only a live session is returned: PostHog ends one after 30 idle minutes or
  # 24 hours in total, and a server event sent after that would not join it.
  def posthog_session_id
    return unless analytics_consent?

    last_activity, session_id, started_at = posthog_cookie['$sesid']
    return unless session_id.is_a?(String) && session_id.match?(POSTHOG_SESSION_ID_REGEX)
    return unless [last_activity, started_at].all? { |ms| ms.is_a?(Numeric) && ms.to_f.finite? }

    now = Time.current.to_f * 1000
    session_id if now - last_activity <= POSTHOG_SESSION_IDLE_MS && now - started_at <= POSTHOG_SESSION_MAX_MS
  end

  # posthog-js stores its state in a cookie named "ph_<api_key>_posthog" whose
  # value is a JSON blob. The cookie is client-controlled: anything that parses
  # (`null`, `[]`, `"x"`) or does not must not blow up the request it decorates.
  def posthog_cookie
    @posthog_cookie ||= begin
      raw = cookies["ph_#{Rails.application.secrets.posthog_project_api_key}_posthog"]
      parsed = raw.is_a?(String) && raw.valid_encoding? && raw.present? ? JSON.parse(raw) : nil
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError, EncodingError
      {}
    end
  end

  respond_to :html

  protected #################

  def allow_iframe_access
    @iframe_parent = params[:parent]

    if @iframe_parent.blank?
      response.headers.except! 'X-Frame-Options'
      return true
    end

    if Host.trusted? @iframe_parent
      response.headers.except! 'X-Frame-Options'
    else
      raise SecurityTransgression.new("#{@iframe_parent} is not allowed to iframe content")
    end
    true
  end
end
