# frozen_string_literal: true

# Per-session counters of the platform tool calls a session made
# (docs/design/session-tool-usage-analytics.md). One row per session, source and tool,
# filled by an incrementing upsert (SessionToolStats::Recorder); rows go with the session.
class CreateSessionToolStats < ActiveRecord::Migration[8.1]
  def change
    create_table :session_tool_stats do |t|
      t.references :terminal_session, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :step_run, null: true, foreign_key: { on_delete: :nullify }
      t.string :source, null: false, default: "platform"
      t.string :tool_name, null: false
      t.integer :calls, null: false, default: 0
      t.integer :failures, null: false, default: 0
      t.bigint :duration_ms, null: false, default: 0
      t.datetime :first_called_at, null: false
      t.datetime :last_called_at, null: false
      t.timestamps
    end

    add_index :session_tool_stats, %i[terminal_session_id source tool_name], unique: true,
                                                                            name: "index_session_tool_stats_on_session_source_tool"
  end
end
