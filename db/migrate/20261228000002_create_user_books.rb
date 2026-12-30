class CreateUserBooks < ActiveRecord::Migration[6.1]
  # if_not_exists: databases that ran this under an earlier version number already have it.
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    create_table :user_books, if_not_exists: true do |t|
      t.references :user, null: false, foreign_key: true
      t.references :book, null: false, foreign_key: true

      t.timestamps
    end

    add_index :user_books, [:user_id, :book_id], unique: true, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    drop_table :user_books, if_exists: true
  end
end
