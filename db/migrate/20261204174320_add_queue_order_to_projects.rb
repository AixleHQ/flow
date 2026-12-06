# frozen_string_literal: true

# How a project picks which of its waiting sessions gets the next worker it
# receives (docs/design/worker-priorities.md §5.1). Existing projects keep the
# order of arrival; a project created where we host starts with oldest work
# first (Project#queue_order's default).
class AddQueueOrderToProjects < ActiveRecord::Migration[8.1]
  def change
    add_column :projects, :queue_order, :string, null: false, default: "arrival"
  end
end
