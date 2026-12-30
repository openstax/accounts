ActiveSupport.on_load(:action_controller_base) do
  ActionController::Base.class_exec do
    # We need some of the methods added here in all controllers
    # For example, `current_user` is used in the layout so it needs to exist everywhere
    # OpenStax Accounts's controllers all inherit from ApplicationController,
    # but gem controllers like FinePrint's and Blazer's do not, so adding them there wouldn't work
    # However, all controllers inherit from ActionController::Base,
    # so adding these methods to ActionController::Base directly here should work
    include UserSessionManagement
    include ApplicationHelper
    include OSU::OsuHelper
    include HttpAcceptLanguage::AutoLocale
    include RequireRecentSignin

    include AuthenticateMethods

    include ContractsNotRequired
    helper_method :contracts_not_required

    helper OSU::OsuHelper, ApplicationHelper, UserSessionManagement

    prepend_before_action :set_device_id
    before_action :save_redirect
    before_action :set_locale
    # Here rather than ApplicationController: the API controller serving
    # /api/user inherits from ActionController::Base but not from
    # ApplicationController, and only this reaches both. Ahead of
    # complete_signup_profile, whose redirect would halt the chain.
    before_action :record_last_seen
    before_action :complete_signup_profile

    fine_print_require :general_terms_of_use, :privacy_policy, unless: :disable_fine_print

    protected

    def complete_signup_profile
      return true if request.format != :html || request.options?
      redirect_to '/signup/profile' if current_user.is_needs_profile?
      # TODO: uncomment this line after fixing openstax_path_prefixer
      # redirect_to main_app.signup_profile_path if current_user.is_needs_profile?
    end

    def security_log(event_type, event_data = {})
      user = event_data[:user]

      if respond_to?(:current_api_user)
        api_user = current_api_user
        user ||= api_user.human_user
        application = api_user.application
      else
        user ||= current_user
        application = nil
      end

      SecurityLog.create!(
        user: user.try(:is_anonymous?) ? nil : user,
        application: application,
        remote_ip: request.remote_ip,
        event_type: event_type,
        event_data: event_data.except!(:user)
      )
    end

    def save_redirect
      return true if request.format != :html || request.options?

      url = params[:r]

      return true if url.blank? || !Host.trusted?(url)

      store_url(url: url)
    end

    def disable_fine_print
      user = respond_to?(:current_human_user) ? current_human_user : current_user
      api_call? ||
      user&.is_anonymous? ||
      request.options? ||
      contracts_not_required
    end

    def set_locale
      I18n.locale = http_accept_language.compatible_language_from(I18n.available_locales)
    end

    # Set whatever the visitor's consent choice: event-capture-api stores it with
    # every event, and K12 research sessions send events without a cookie banner.
    def set_device_id
      cookies.delete(:oxdid, domain: :all) if device_id_invalid?

      cookies[:oxdid] ||= {
        value: SecureRandom.uuid,
        expires: 13.months.from_now,
        domain: :all,
        secure: Rails.env.production?
      }
    end

    def analytics_consent?
      cookies[:'cookieyes-consent'].to_s.split(',').include?('analytics:yes')
    end

    def get_device_id
      cookies[:oxdid]
    end

    def device_id_invalid?
      cookies[:oxdid] && !(cookies[:oxdid] =~ UUID_REGEX)
    end
  end
end
