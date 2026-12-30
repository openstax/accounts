class AddEmailVerifiedCapturedAtToUsers < ActiveRecord::Migration[6.1]
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    add_column :users, :email_verified_captured_at, :datetime, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    remove_column :users, :email_verified_captured_at, if_exists: true
  end
end
