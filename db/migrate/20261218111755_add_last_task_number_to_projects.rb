# frozen_string_literal: true

# Task numbers become project-wide (docs/design/multi-boards.md): the `#N`
# counter moves from the board to the project. This step copies it; the board's
# copy is dropped in MoveBoardRecordsToProjects.
class AddLastTaskNumberToProjects < ActiveRecord::Migration[8.1]
  def up
    add_column :projects, :last_task_number, :integer, null: false, default: 0

    copied = exec_update(<<~SQL.squish)
      UPDATE projects SET last_task_number = boards.last_task_number
      FROM boards WHERE boards.project_id = projects.id
    SQL
    say "copied the task counter of #{copied} boards to their projects"
  end

  def down
    remove_column :projects, :last_task_number
  end
end
