module Admin
  class UsersController < Admin::BaseController
    layout 'admin', except: :js_search

    before_action :get_user, only: [:edit, :update, :become, :soft_delete]

    # Used by dialog
    def js_search
      security_log :users_searched_by_admin, search: params[:search]
      handle_with(UsersSearch, complete: lambda { render 'search' })
    end

    def index; end

    # Used by full console page
    def search
      security_log :users_searched_by_admin, search: params[:search]
      handle_with(UsersSearch, complete: lambda { render 'index' })
    end

    def update
      respond_to do |format|
        format.html do
          if apply_update
            redirect_to edit_admin_user_path(@user), notice: 'User profile was successfully updated.'
          else
            flash.delete(:notice)
            # The rollback deleted rows these loaded lists still show, and
            # restored the external uuids update_user had removed from them.
            @user.email_addresses.reset
            @user.contact_infos.reset
            @user.external_uuids.reset
            @user.application_users.reset
            @user.consent_preferences = User.where(id: @user.id).pick(:consent_preferences)
            restore_submitted_choices
            render action: "edit"
          end
        end
      end
    end

    def soft_delete
      result = SoftDeleteUser.call(@user)

      security_log :user_deleted_by_admin, user: @user, admin_id: @current_user.id

      # redirect_to admin_users_path
      flash[:alert] = "Authentications and PII removed from account."
      redirect_to admin_users_path
    end

    def become
      admin = current_user
      security_log :admin_became_user, user_id: params[:id], username: @user.username
      sign_in!(@user, {}, false)
      security_log :sign_in_successful, admin_user_id: admin.id, admin_username: admin.username
      redirect_to request.referrer
    end

    def mark_users_updated
      ApplicationUser.update_all('unread_updates = unread_updates + 1')
      redirect_to actions_admin_users_path, notice: 'Incremented unread update count'
    end

    def force_update_lead
      Newflow::CreateOrUpdateSalesforceLead.call(user: get_user)
    end

    protected

    def get_user
      @user = User.find(params[:id])
    end

    # The steps before update_user can fail first, and the re-rendered form would
    # then show the old values, which the next Save would write.
    def restore_submitted_choices
      @user.assign_attributes(
        params.require(:user).permit(:role, :faculty_status, :school_type, :is_administrator, :is_test)
      )
    end

    # A failed step rolls back the steps before it, so a rejected email can't
    # leave a new password saved. Returns nil when it rolled back.
    def apply_update
      was_administrator = @user.is_administrator
      old_updated_at = @user.updated_at

      User.transaction do
        raise ActiveRecord::Rollback unless change_user_password && add_email_to_user &&
                                            change_salesforce_contact && update_user &&
                                            update_application_users && update_consent_preferences &&
                                            update_self_reported_school

        @user.touch if @user.updated_at == old_updated_at
        security_log :user_updated_by_admin, user_id: params[:id], username: @user.username,
                                            user_params: request.filtered_parameters['user']

        security_log :admin_created, user_id: params[:id], username: @user.username \
          if @user.is_administrator && !was_administrator
        security_log :admin_deleted, user_id: params[:id], username: @user.username \
          if !@user.is_administrator && was_administrator

        security_log :trusted_launch_removed, user_id: params[:id], username: @user.username \
          if params[:user][:keep_external_uuids] == '0'

        true
      end
    end

    def add_email_to_user
      result = AddEmailToUser.call(params[:user][:email_address], @user)
      return true unless result.errors.any?
      flash[:alert] = "Failed to add new email address: #{result.errors.collect(&:translate)}"
      false
    end

    def change_user_password
      return true if params[:user][:password].blank?

      @user.identity.password = params[:user][:password]
      @user.identity.password_confirmation = params[:user][:password]
      return true if @user.identity.save
      flash[:alert] = "Failed to change password: #{@user.identity.errors.full_messages}"
      false
    end

    def change_salesforce_contact
      new_id = params[:user][:salesforce_contact_id]

      if new_id.blank? || new_id == @user.salesforce_contact_id
        return true
      end

      if new_id.downcase == 'remove'
        flash[:notice] = 'Removed the Salesforce Contact ID'
        @user.salesforce_contact_id = nil
        return @user.save
      end

      begin
        contact = OpenStax::Salesforce::Remote::Contact.find(new_id)

        if contact.present?
          # The contact really exists, so save its ID to the User
          flash[:notice] = 'Updated Salesforce Contact'
          @user.salesforce_contact_id = new_id
          return @user.save
        else
          flash[:alert] = "Can't find a Salesforce contact with ID #{new_id}"
        end
      rescue
        # exploded, probably due to badly formed SF ID
        flash[:alert] = 'Failed to update Salesforce Contact ID'
      end

      # if haven't returned yet, either exploded or contact was `nil` (not found)
      false
    end

    # The fields are only submitted after "Change" is clicked, so an ordinary save
    # can't record a choice nobody made or overwrite one the user just made.
    def update_consent_preferences
      submitted = params[:user][:consent_preferences]
      return true if submitted.blank?

      accepted, rejected = User::OPTIONAL_CONSENT_CATEGORIES.partition { |name| submitted[name] == '1' }
      old_preferences = @user.consent_preferences
      new_preferences = { 'accepted' => ['necessary', *accepted], 'rejected' => rejected }
      return true if new_preferences == old_preferences

      @user.update!(consent_preferences: new_preferences)
      security_log :consent_preferences_updated_by_admin,
                   user: @user, admin_id: current_user.id, admin_username: current_user.username,
                   old_preferences: old_preferences, new_preferences: new_preferences
      true
    end

    # The console's form always carries both fields; a request without them is
    # not an edit, and clearing a school here would push that to Salesforce.
    def update_self_reported_school
      return true unless params[:user].key?(:self_reported_school)

      new_name = params[:user][:self_reported_school]
      new_school_id = params[:user][:school_id]

      return true if new_name.to_s == @user.self_reported_school.to_s &&
                     new_school_id.to_s == @user.self_reported_school_record&.id.to_s

      result = UpdateSelfReportedSchool.call(
        user: @user, school_name: new_name, school_id: new_school_id
      )
      return true unless result.errors.any?
      flash[:alert] = "Failed to update self-reported school: #{result.errors.collect(&:translate)}"
      false
    end

    def update_user
      @user.is_administrator = params[:user][:is_administrator]
      @user.is_test = params[:user][:is_test]
      @user.role = params[:user][:role] if params[:user][:role]
      if params[:user][:faculty_status]
        @user.faculty_status_source = 'admin'
        @user.faculty_status = params[:user][:faculty_status]
      end
      @user.school_type = params[:user][:school_type] if params[:user][:school_type]
      @user.school_location = params[:user][:school_location] if params[:user][:school_location]
      if @user.external_uuids.any? && params[:user][:keep_external_uuids] == '0'
        @user.external_uuids.destroy_all
      end
      user_params = params.require(:user).permit(:first_name, :last_name, :username)
      @user.update! user_params
    end

    # Checkboxes send an array of roles; apps without a role list send one comma-separated string.
    def update_application_users
      roles_before = @user.application_users.to_h { |au| [au.application_id, au.roles.dup] }
      changes = []
      params.fetch(:application_users, {}).permit!.to_h.each_value do |submitted|
        change = application_user_change(submitted)
        return false unless change

        changes << change
      end

      @user.application_users = changes.map do |application_user, roles|
        application_user.roles = roles
        application_user.save!
        application_user
      end
      log_application_role_changes(roles_before)
      true
    end

    # Logged against the user whose roles changed, so the change shows in their own security log.
    # The edit's own user_updated_by_admin entry is logged against the admin.
    def log_application_role_changes(roles_before)
      roles_after = @user.application_users.to_h { |au| [au.application_id, au.roles] }
      app_ids = roles_before.keys | roles_after.keys
      names = Doorkeeper::Application.where(id: app_ids).pluck(:id, :name).to_h

      app_ids.each do |app_id|
        added = roles_after.fetch(app_id, []) - roles_before.fetch(app_id, [])
        removed = roles_before.fetch(app_id, []) - roles_after.fetch(app_id, [])
        access = if !roles_before.key?(app_id) then 'added'
                 elsif !roles_after.key?(app_id) then 'removed'
                 end
        next if added.empty? && removed.empty? && access.nil?

        security_log :user_updated_by_admin, {
          user: @user, application_id: app_id, application_name: names[app_id],
          application_access: access, roles_added: added, roles_removed: removed,
          admin_id: current_user.id, admin_username: current_user.username
        }.compact_blank
      end
    end

    # [application_user, roles] for one submitted app, or nil (with an alert) when it can't be
    # saved.
    def application_user_change(submitted)
      application = Doorkeeper::Application.find_by(id: submitted[:application_id].to_i)
      unless application
        flash[:alert] = "There is no application with id #{submitted[:application_id]}."
        return
      end

      existing = @user.application_users.to_a.find { |au| au.application_id == application.id }
      roles = Array(submitted[:roles]).flat_map { |r| r.to_s.split(',') }
                                      .map(&:strip).reject(&:blank?)
      roles = allowed_roles(application, roles, existing&.roles || [])
      roles && [existing || @user.application_users.new(application: application), roles]
    end

    # The roles, or nil (with an alert) when one isn't on the app's list. Matching is exact
    # because Assignments and StaxPass compare roles case-sensitively: Admin is not admin.
    # A role the user already holds stays allowed after it leaves the list.
    def allowed_roles(application, roles, held_roles)
      return roles.uniq if application.available_roles.empty?

      unknown = roles.reject { |role| application.available_role?(role) || held_roles.include?(role) }
      if unknown.any?
        flash[:alert] = "#{application.name} has no role named #{unknown.join(', ')}. " \
                        "Add it to the app's role list first."
        return
      end

      roles.uniq
    end
  end
end
