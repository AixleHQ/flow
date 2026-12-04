# frozen_string_literal: true

# The place a waiting session holds in its project's order
# (docs/design/worker-priorities.md §6.1): a class (0 a person is waiting,
# 1 moved to top, 2 everything else), then a bucket and a key the project's
# queue order fills in. The id breaks every tie, so the defaults (2, 0, 0) are
# the order of arrival and rows already waiting need no backfill.
class AddQueueKeyToSessionAdmissions < ActiveRecord::Migration[8.1]
  def change
    change_table :session_admissions, bulk: true do |t|
      t.integer :queue_class, limit: 2, null: false, default: 2
      t.integer :order_bucket, limit: 2, null: false, default: 0
      t.bigint :order_key, null: false, default: 0
    end
  end
end
