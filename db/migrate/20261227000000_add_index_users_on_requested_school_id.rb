class AddIndexUsersOnRequestedSchoolId < ActiveRecord::Migration[6.1]
  disable_ddl_transaction!

  INDEX_NAME = 'index_users_on_requested_school_id'.freeze

  # Serves the school sync, which looks up pending requests for every school.
  def up
    # A failed CONCURRENTLY build leaves an invalid index that IF NOT EXISTS would then keep.
    execute "DROP INDEX CONCURRENTLY IF EXISTS #{INDEX_NAME}" if invalid_index?
    add_index :users, :requested_school_id,
              where: 'requested_school_id IS NOT NULL',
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
