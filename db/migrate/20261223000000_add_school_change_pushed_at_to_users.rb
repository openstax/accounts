class AddSchoolChangePushedAtToUsers < ActiveRecord::Migration[6.1]
  # See AddSchoolChangeRequestToUsers for the lock timeout.
  LOCK_TIMEOUT = '5s'.freeze

  def up
    execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
    add_column :users, :school_change_pushed_at, :datetime, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
    remove_column :users, :school_change_pushed_at, if_exists: true
  end
end
