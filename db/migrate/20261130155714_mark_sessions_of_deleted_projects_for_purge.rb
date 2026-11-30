# frozen_string_literal: true

# Until this release, deleting a project only detached its sessions: they kept their
# logs, usage and config-item reads with no project and no way to delete them. A
# detached session cannot be told apart from one started through the API without a
# project, so every session with no project is marked for the daily purge, except
# logins (auth_setup), which never have one.
class MarkSessionsOfDeletedProjectsForPurge < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      UPDATE terminal_sessions SET purge_requested_at = now()
      WHERE project_id IS NULL
        AND session_type <> 'auth_setup'
        AND purge_requested_at IS NULL
    SQL
  end

  def down
    # Nothing to restore: the mark only lets the purge find sessions that were already orphaned.
  end
end
