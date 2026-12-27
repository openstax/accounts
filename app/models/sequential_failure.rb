class SequentialFailure < ApplicationRecord
  enum kind: [:confirm_by_pin]

  validates :reference, presence: true,
                        uniqueness: {scope: :kind}
  validates :length, presence: true

  attr_accessor :num_failures_allowed

  def reset!
    self.length = 0
    self.class.transaction { save! }
  end

  # One statement, so concurrent failures neither lose counts nor collide on
  # the unique index. The RETURNING value is this caller's own count; re-reading
  # the row would pick up other requests' increments. The statement sits in its
  # own transaction block only so a repeatable-read serialization failure is
  # retried: openstax_transaction_retry patches ActiveRecord::Base.transaction
  # and nothing else.
  def increment!
    row = self.class.transaction { self.class.connection.select_one(upsert_sql) }

    self.id = row['id']
    self.length = row['length']
    @new_record = false
    changes_applied
    self
  end

  def attempts_remaining?
    attempts_remaining > 0
  end

  def attempts_remaining
    raise StandardError, "`num_failures_allowed` must be set" if num_failures_allowed.nil?
    [0, num_failures_allowed - length].max
  end

  private

  def upsert_sql
    self.class.sanitize_sql_array([<<~SQL.squish, self.class.kinds.fetch(kind), reference])
      INSERT INTO sequential_failures (kind, reference, length, created_at, updated_at)
      VALUES (?, ?, 1, NOW(), NOW())
      ON CONFLICT (kind, reference)
      DO UPDATE SET length = COALESCE(sequential_failures.length, 0) + 1, updated_at = NOW()
      RETURNING id, length
    SQL
  end
end
