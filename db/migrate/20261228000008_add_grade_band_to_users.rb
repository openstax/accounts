class AddGradeBandToUsers < ActiveRecord::Migration[6.1]
  # if_not_exists: databases that ran this under an earlier version number already have it.
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    # Instructor-reported grade band, only asked/shown for K-12 educators on the
    # compressed instructor profile step (step 4). Nullable/free-form like
    # expected_start_semester -- valid values are enforced in the handler, not the DB.
    add_column :users, :grade_band, :string, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    remove_column :users, :grade_band, if_exists: true
  end
end
