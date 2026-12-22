class AddReviewHoldToAdoptionReports < ActiveRecord::Migration[6.1]
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    add_column :adoption_reports, :review_status, :string, if_not_exists: true
    add_column :adoption_reports, :reviewed_at, :datetime, if_not_exists: true
    # Rails 6.1's if_not_exists never matches an existing bigint reference column.
    unless column_exists?(:adoption_reports, :reviewed_by_id)
      add_reference :adoption_reports, :reviewed_by, foreign_key: { to_table: :users }, null: true, index: true
    end
    add_index :adoption_reports, :review_status, where: "review_status = 'needs_review'",
              name: 'index_adoption_reports_on_needs_review', if_not_exists: true
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    remove_index :adoption_reports, name: 'index_adoption_reports_on_needs_review', if_exists: true
    remove_reference :adoption_reports, :reviewed_by, foreign_key: { to_table: :users }, index: true, if_exists: true
    remove_column :adoption_reports, :reviewed_at, if_exists: true
    remove_column :adoption_reports, :review_status, if_exists: true
  end
end
