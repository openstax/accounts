class AddAvailableRolesToOauthApplications < ActiveRecord::Migration[6.1]
  def change
    add_column :oauth_applications, :available_roles, :string,
               array: true, default: [], null: false, if_not_exists: true
  end
end
