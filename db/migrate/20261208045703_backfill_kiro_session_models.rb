# frozen_string_literal: true

# A Kiro session that pinned no model was stored with no model at all, though its priced
# calls named the one they ran on (usually `auto`). Fill those in from the calls, leaving
# out Kiro's auxiliary `simple-task` model as Agents::KiroCliAdapter#session_models does.
class BackfillKiroSessionModels < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      UPDATE usage_statistics
      SET models = observed.models
      FROM (
        SELECT usage_statistics.id, array_agg(DISTINCT event->>'model')::varchar[] AS models
        FROM usage_statistics, jsonb_array_elements(usage_statistics.events_data) AS event
        WHERE usage_statistics.source = 'kiro_credits'
          AND cardinality(usage_statistics.models) = 0
          AND event->>'model' IS NOT NULL
          AND event->>'model' NOT IN ('', 'simple-task')
        GROUP BY usage_statistics.id
      ) AS observed
      WHERE usage_statistics.id = observed.id
    SQL
  end

  def down; end
end
