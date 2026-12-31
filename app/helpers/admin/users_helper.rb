module Admin
  module UsersHelper
    SALESFORCE_MANAGED_NOTE = 'Managed in Salesforce. Change it on the Contact; ' \
                              'Accounts copies it over about every 5 minutes.'.freeze

    def admin_user_readonly_row(label, &block)
      content_tag(:div, class: 'form-group readonly-row') do
        safe_join([
          content_tag(:div, label, class: 'col-sm-2 control-label'),
          content_tag(:div, class: 'col-sm-10') do
            content_tag(:div, class: 'form-control-static', &block)
          end
        ])
      end
    end

    def admin_user_timestamp(time)
      time.strftime('%B %-d, %Y at %-l:%M %p %Z')
    end

    def admin_user_copy_button(value, label)
      button_tag 'Copy', type: 'button', class: 'btn btn-default btn-xs copy-value',
                         data: { copy: value }, aria: { label: label }
    end

    # Falls back to plain text when Salesforce is unreachable.
    def admin_salesforce_link(salesforce_id, text = salesforce_id)
      return text if salesforce_id.blank? || admin_salesforce_instance_url.nil?

      link_to text, "#{admin_salesforce_instance_url}/#{salesforce_id}",
              target: '_blank', rel: 'noopener'
    end

    # After a failed save these are the submitted rows, so the edits aren't lost.
    def admin_user_application_rows(user)
      if params[:user].nil?
        return user.application_users.includes(:application).map do |app_user|
          { application: app_user.application, roles: app_user.roles }
        end
      end

      submitted = (params[:application_users]&.to_unsafe_h || {}).values
      applications = Doorkeeper::Application.where(id: submitted.pluck('application_id')).index_by(&:id)
      submitted.filter_map do |row|
        application = applications[row['application_id'].to_i]
        { application: application, roles: admin_submitted_roles(row['roles']) } if application
      end
    end

    # One entry per ticked box, plus the "Other role" box, which can hold several separated by commas.
    def admin_submitted_roles(roles)
      Array(roles).flat_map { |role| role.to_s.split(',') }.map(&:strip).reject(&:blank?).uniq
    end

    # { role => number of people who have it on this app }, most common first, so a typo ends up last.
    def admin_app_role_counts(application)
      @admin_app_role_counts ||= ApplicationUser.role_counts
      @admin_app_role_counts.fetch(application.id, {})
    end

    def admin_tutor_user_info_url(application, user)
      return unless application.name == 'OpenStax Tutor'

      uri = URI.parse(application.redirect_uri.split.first)
      uri.path = '/admin/users/info'
      uri.query = "openstax_uid=#{user.id}"
      uri.to_s
    rescue StandardError
      nil
    end

    private

    def admin_salesforce_instance_url
      return @admin_salesforce_instance_url if defined?(@admin_salesforce_instance_url)

      @admin_salesforce_instance_url = begin
        ActiveForce.sfdc_client.instance_url
      rescue StandardError
        nil
      end
    end
  end
end
