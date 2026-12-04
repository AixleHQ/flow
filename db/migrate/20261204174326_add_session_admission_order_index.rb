# frozen_string_literal: true

# Reads a pool's waiting sessions in its project's order without sorting the
# queue (SessionAdmissionService#queue_heads).
class AddSessionAdmissionOrderIndex < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :session_admissions, %i[session_admission_pool_id queue_class order_bucket order_key id],
              name: "session_admission_order",
              where: "released_at IS NULL AND admitted_at IS NULL",
              algorithm: :concurrently,
              if_not_exists: true
  end
end
