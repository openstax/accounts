class AddLmsUsedToUsers < ActiveRecord::Migration[6.1]
  # if_not_exists: databases that ran this under an earlier version number already have it.
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    # Self-reported answer to the Overview "do you use an LMS?" card. Stores
    # one of User::LMS_OPTIONS' keys (e.g. "canvas", "none"); nil means unanswered.
    add_column :users, :lms_used, :string, if_not_exists: true
    add_column :users, :lms_prompt_dismissed_at, :datetime, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    remove_column :users, :lms_prompt_dismissed_at, if_exists: true
    remove_column :users, :lms_used, if_exists: true
  end
end
