class AddSchoolChangeRequestToUsers < ActiveRecord::Migration[6.1]
  # While ALTER TABLE waits for its lock, every later query on users queues behind it,
  # so give up after a few seconds instead of stalling logins behind a long transaction.
  LOCK_TIMEOUT = '5s'.freeze

  def up
    execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
    add_column :users, :school_change_requested_at, :datetime, if_not_exists: true
    add_column :users, :requested_school_id, :bigint, if_not_exists: true
    add_column :users, :requested_school_name, :string, if_not_exists: true
    add_column :users, :school_change_pushed_at, :datetime, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
    remove_column :users, :school_change_pushed_at, if_exists: true
    remove_column :users, :requested_school_name, if_exists: true
    remove_column :users, :requested_school_id, if_exists: true
    remove_column :users, :school_change_requested_at, if_exists: true
  end
end
