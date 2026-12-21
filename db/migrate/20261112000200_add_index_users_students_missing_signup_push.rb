class AddIndexUsersStudentsMissingSignupPush < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  INDEX_NAME = 'index_users_linked_students_missing_signup_push'.freeze

  # Serves the nightly signup-date pass: linked students not yet sent, newest first.
  def up
    # A failed CONCURRENTLY build leaves an invalid index that IF NOT EXISTS would then keep.
    execute "DROP INDEX CONCURRENTLY IF EXISTS #{INDEX_NAME}" if invalid_index?
    add_index :users, :id,
              where: 'role = 1 AND salesforce_student_id IS NOT NULL AND salesforce_student_signup_pushed_at IS NULL',
              name: INDEX_NAME,
              algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :users, name: INDEX_NAME, algorithm: :concurrently, if_exists: true
  end

  private

  def invalid_index?
    select_value(<<~SQL.squish).present?
      SELECT 1 FROM pg_index JOIN pg_class ON pg_class.oid = pg_index.indexrelid
      WHERE pg_class.relname = '#{INDEX_NAME}' AND NOT pg_index.indisvalid
    SQL
  end
end
