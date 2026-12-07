# frozen_string_literal: true


class AddBmadVersionToProjects < ActiveRecord::Migration[8.1]
  # Pins every project that has used BMAD to the 6.x install it was built on:
  # its workflows name 6.x skills and read 6.x files (epics.md,
  # sprint-status.yaml) that 7.x no longer has. New projects get 7.x.
  def up
    add_column :projects, :bmad_version, :string

    execute <<~SQL.squish
      UPDATE projects SET bmad_version = '6'
      WHERE id IN (
        SELECT w.project_id FROM steps s JOIN workflows w ON w.id = s.workflow_id
        WHERE s.bmad_enabled AND s.deleted_at IS NULL AND w.deleted_at IS NULL AND w.project_id IS NOT NULL
        UNION
        SELECT ts.project_id FROM terminal_sessions ts
        WHERE ts.project_id IS NOT NULL AND ts.context_metadata ? 'bmad_install_status'
      )
    SQL
  end

  def down
    remove_column :projects, :bmad_version
  end
end
