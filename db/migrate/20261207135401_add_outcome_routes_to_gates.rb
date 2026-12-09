# frozen_string_literal: true

class AddOutcomeRoutesToGates < ActiveRecord::Migration[8.1]
  def change
    add_reference :gates, :on_pass_column, foreign_key: { to_table: :board_columns, on_delete: :nullify }
    add_reference :gates, :on_fail_column, foreign_key: { to_table: :board_columns, on_delete: :nullify }
    add_column :gates, :settled_at, :datetime

    # Every gate that already ended has had its outcome acted on.
    up_only do
      execute "UPDATE gates SET settled_at = COALESCE(resolved_at, updated_at) WHERE status <> 'pending'"
    end
  end
end
