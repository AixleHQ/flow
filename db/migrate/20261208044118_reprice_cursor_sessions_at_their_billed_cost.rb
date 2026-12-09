# frozen_string_literal: true

# Cursor sessions were priced at their events' token price (`tokenUsage.totalCents`), which
# leaves out Cursor's token rate on Teams plans. Each stored event also carries what Cursor
# charged (`chargedCents`), so a session's own events price it again the way
# Agents::CursorCliAdapter now does: `chargedCents`, else `totalCents`. Only that adapter
# writes the `cursor_api` source.
#
# Idempotent: the cost is derived from events_data, which this does not change.
class RepriceCursorSessionsAtTheirBilledCost < ActiveRecord::Migration[8.1]
  def up
    statistics = execute(<<~SQL.squish)
      UPDATE usage_statistics
      SET total_cents_precise = billed.cents,
          cost_cents = CEIL(billed.cents)
      FROM (
        SELECT s.id,
               ROUND(SUM(
                 CASE
                   WHEN jsonb_typeof(e -> 'chargedCents') = 'number' THEN (e ->> 'chargedCents')::numeric
                   WHEN jsonb_typeof(e -> 'tokenUsage' -> 'totalCents') = 'number'
                     THEN (e -> 'tokenUsage' ->> 'totalCents')::numeric
                   ELSE 0
                 END
               ), 6) AS cents
        FROM usage_statistics s
        CROSS JOIN LATERAL jsonb_array_elements(
          CASE WHEN jsonb_typeof(s.events_data) = 'array' THEN s.events_data ELSE '[]'::jsonb END
        ) AS e
        WHERE s.source = 'cursor_api'
        GROUP BY s.id
      ) billed
      WHERE usage_statistics.id = billed.id
        AND usage_statistics.total_cents_precise IS DISTINCT FROM billed.cents
    SQL

    sessions = execute(<<~SQL.squish)
      UPDATE terminal_sessions
      SET cost_cents = usage_statistics.cost_cents
      FROM usage_statistics
      WHERE usage_statistics.terminal_session_id = terminal_sessions.id
        AND usage_statistics.source = 'cursor_api'
        AND terminal_sessions.cost_cents IS DISTINCT FROM usage_statistics.cost_cents
    SQL

    say "Repriced #{statistics.cmd_tuples} Cursor usage statistics and #{sessions.cmd_tuples} sessions"
  end

  # The billed cost stays right after a rollback.
  def down; end
end
