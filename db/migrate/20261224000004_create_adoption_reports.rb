class CreateAdoptionReports < ActiveRecord::Migration[6.1]
  # if_not_exists: databases that ran this under an earlier version number already have it.
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    create_table :adoption_reports, if_not_exists: true do |t|
      t.references :user, null: false, foreign_key: true
      t.references :book, foreign_key: true
      t.string :book_title, null: false
      t.string :school_year, null: false
      t.string :status, null: false, default: 'using'
      t.integer :students
      t.string :source, null: false, default: 'books_modal'
      t.datetime :salesforce_pushed_at
      t.string :salesforce_id
      t.timestamps
    end

    add_index :adoption_reports, [:user_id, :book_title, :school_year],
              unique: true, name: 'index_adoption_reports_on_user_book_year', if_not_exists: true
    add_index :adoption_reports, :salesforce_pushed_at, if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    drop_table :adoption_reports, if_exists: true
  end
end
