# frozen_string_literal: true

# Which project of a company gets a shared worker first, where we host
# (docs/design/worker-priorities.md §4.3). Every project starts Normal, which
# keeps today's order: between projects of one priority the longest wait goes
# first.
class AddWorkerPriorityToProjects < ActiveRecord::Migration[8.1]
  def change
    add_column :projects, :worker_priority, :string, null: false, default: "normal"
  end
end
