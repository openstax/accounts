class AddCanReadApplicationRolesToOauthApplications < ActiveRecord::Migration[6.1]
  def change
    add_column :oauth_applications, :can_read_application_roles, :boolean, default: false, null: false
  end
end
