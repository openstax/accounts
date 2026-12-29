class RemoveReviewHoldFromAdoptionReports < ActiveRecord::Migration[6.1]
  def up
    execute "SET LOCAL lock_timeout = '5s'"
    remove_index :adoption_reports, name: 'index_adoption_reports_on_needs_review'
    remove_reference :adoption_reports, :reviewed_by, foreign_key: { to_table: :users }, index: true
    remove_column :adoption_reports, :reviewed_at
    remove_column :adoption_reports, :review_status
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"
    add_column :adoption_reports, :review_status, :string
    add_column :adoption_reports, :reviewed_at, :datetime
    add_reference :adoption_reports, :reviewed_by, foreign_key: { to_table: :users }, null: true, index: true
    add_index :adoption_reports, :review_status, where: "review_status = 'needs_review'",
              name: 'index_adoption_reports_on_needs_review'
  end
end
