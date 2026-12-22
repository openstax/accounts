class AddAssignableIntegrationToSchools < ActiveRecord::Migration[6.1]
  # While ALTER TABLE waits for its lock, every later query on the table queues behind it,
  # so give up after a few seconds instead of stalling signup behind a long transaction.
  LOCK_TIMEOUT = '5s'.freeze

  def up
    execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
    add_column :schools, :assignable_integrated, :boolean, default: false, null: false
    add_column :schools, :assignable_integration_possible, :boolean, default: false, null: false
  end

  def down
    execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
    remove_column :schools, :assignable_integration_possible
    remove_column :schools, :assignable_integrated
  end
end
