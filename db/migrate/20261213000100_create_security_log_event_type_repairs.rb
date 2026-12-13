class CreateSecurityLogEventTypeRepairs < ActiveRecord::Migration[6.1]
  def change
    create_table :security_log_event_type_repairs, id: false do |t|
      t.integer :security_log_id, null: false
      t.integer :old_event_type, null: false
      t.integer :new_event_type, null: false
      t.datetime :created_at, null: false
      t.index :security_log_id, unique: true
    end
  end
end
