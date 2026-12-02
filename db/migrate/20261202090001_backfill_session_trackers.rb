# frozen_string_literal: true

# Gives the workflows and the sessions that exist what they get today
# (docs/design/session-trackers.md §7), so the gates that read a session's tracker set take
# nothing away from them.
#
# This is the only backfill: it runs once at the deploy, and no service or rake task reruns it
# (design §7.2). It keeps its own SQL: it loads no app class, so a later change to a model cannot
# change what it does. It has no automated test; it is checked by hand (design §11).
#
# Idempotent: a link or a row that exists is not added again. Prints one summary line.
class BackfillSessionTrackers < ActiveRecord::Migration[8.1]
  LIVE_STATES = "('not_started', 'queued', 'running', 'ready', 'finishing', 'suspended')"

  # Every tracker of a project but a detached one (active or in error): what a session reached
  # before trackers were chosen per session.
  ATTACHED_TRACKER = "t.status <> 'detached'"

  # A tool of the tracker_* family: `requires_integration` is how every one of them says so.
  TRACKER_TOOL = "tl.requires_integration = 'tracker'"

  # A workflow uses trackers when a tracker_* tool is attached to its base list or to one of its
  # steps (design §7.1). A workflow that inherits every project resource has them too: it is
  # served every tool of the project, the tracker_* tools among them.
  WORKFLOW_USES_TRACKERS = <<~SQL.squish
    (
      EXISTS (SELECT 1 FROM workflow_resource_links l JOIN tools tl ON tl.id = l.tool_id
              WHERE l.workflow_id = w.id AND #{TRACKER_TOOL})
      OR EXISTS (SELECT 1 FROM steps st
                 JOIN step_resource_links l ON l.step_id = st.id
                 JOIN tools tl ON tl.id = l.tool_id
                 WHERE st.workflow_id = w.id AND st.deleted_at IS NULL AND #{TRACKER_TOOL})
      OR (w.config ->> 'inherit_all_project_resources') = 'true'
    )
  SQL

  # The session's step run: the one that holds it, else the one a step session names in its
  # metadata (a suspended session whose step has moved on to the session that restored it).
  STEP_RUN_OF_SESSION = <<~SQL.squish
    COALESCE(
      (SELECT x.id FROM step_runs x WHERE x.terminal_session_id = s.id ORDER BY x.id DESC LIMIT 1),
      CASE WHEN (s.metadata ->> 'step_run_id') ~ '^[0-9]+$' THEN (s.metadata ->> 'step_run_id')::bigint END
    )
  SQL

  def up
    workflows = backfill_workflows
    sessions = backfill_sessions
    say "session trackers: #{workflows} workflow links, #{sessions} session rows"
  end

  def down
    # The rows are inert without the gates; nothing to undo.
  end

  private

  def backfill_workflows
    execute(<<~SQL.squish).cmd_tuples
      INSERT INTO workflow_resource_links (workflow_id, project_tracker_id, position)
      SELECT w.id, t.id,
             COALESCE((SELECT MAX(l.position) FROM workflow_resource_links l WHERE l.workflow_id = w.id), -1) +
               ROW_NUMBER() OVER (PARTITION BY w.id ORDER BY t.id)
      FROM workflows w
      JOIN project_trackers t ON t.project_id = w.scope_id AND #{ATTACHED_TRACKER}
      WHERE w.scope_type = 'Project' AND #{WORKFLOW_USES_TRACKERS}
        AND NOT EXISTS (SELECT 1 FROM workflow_resource_links l
                        WHERE l.workflow_id = w.id AND l.project_tracker_id = t.id)
    SQL
  end

  # A workflow session gets its workflow's set (as migrated above), its step's, and the tracker
  # that started its run, if it belongs to the session's project (the id in a run's shared_context
  # is not trusted). A standalone session gets every attached tracker of its project when it has a
  # tracker_* tool; one without gets nothing.
  def backfill_sessions
    execute(<<~SQL.squish).cmd_tuples
      INSERT INTO session_trackers (terminal_session_id, project_tracker_id)
      SELECT DISTINCT s.id, wanted.project_tracker_id
      FROM terminal_sessions s
      LEFT JOIN step_runs sr ON sr.id = #{STEP_RUN_OF_SESSION}
      LEFT JOIN workflow_runs wr ON wr.id = sr.workflow_run_id
      JOIN LATERAL (
        SELECT l.project_tracker_id FROM workflow_resource_links l
          WHERE wr.id IS NOT NULL AND l.workflow_id = wr.workflow_id AND l.project_tracker_id IS NOT NULL
        UNION
        SELECT l.project_tracker_id FROM step_resource_links l
          WHERE sr.id IS NOT NULL AND l.step_id = sr.step_id AND l.project_tracker_id IS NOT NULL
        UNION
        SELECT t.id FROM project_trackers t
          WHERE wr.id IS NOT NULL AND t.id::text = (wr.shared_context #>> '{tracker,project_tracker_id}')
            AND t.project_id = s.project_id
        UNION
        SELECT t.id FROM project_trackers t
          WHERE wr.id IS NULL AND t.project_id = s.project_id AND #{ATTACHED_TRACKER}
            AND EXISTS (SELECT 1 FROM session_tools st JOIN tools tl ON tl.id = st.tool_id
                        WHERE st.terminal_session_id = s.id AND #{TRACKER_TOOL})
      ) wanted ON TRUE
      WHERE s.state IN #{LIVE_STATES}
        AND NOT EXISTS (SELECT 1 FROM session_trackers e
                        WHERE e.terminal_session_id = s.id AND e.project_tracker_id = wanted.project_tracker_id)
    SQL
  end
end
