class AddAnnualCheckInToUsers < ActiveRecord::Migration[6.1]
  # if_not_exists: databases that ran this under an earlier version number already have it.
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    add_column :users, :check_in_completed_at, :datetime, if_not_exists: true
    add_column :users, :check_in_dismissed_at, :datetime, if_not_exists: true
    add_column :users, :check_in_dismissal_count, :integer,
               default: 0, null: false, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    remove_column :users, :check_in_dismissal_count, if_exists: true
    remove_column :users, :check_in_dismissed_at, if_exists: true
    remove_column :users, :check_in_completed_at, if_exists: true
  end
end
