# frozen_string_literal: true

# Flow no longer offers Gemini CLI. Past sessions keep it as their runtime; what a new session
# would start from gives it up. A step or an unfinished run that named it goes on with its
# owner's runtime order, so the model and effort picked for Gemini CLI go with it.
class RetireGeminiCli < ActiveRecord::Migration[8.1]
  def up
    steps = connection.update(<<~SQL.squish)
      UPDATE steps SET required_agent_runtime = NULL, preferred_model = NULL, reasoning_effort = NULL
      WHERE required_agent_runtime = 'gemini_cli'
    SQL
    runs = connection.update(<<~SQL.squish)
      UPDATE workflow_runs SET agent_runtime = NULL, shared_context = shared_context - 'requested_model'
      WHERE agent_runtime = 'gemini_cli' AND state NOT IN ('completed', 'failed', 'cancelled')
    SQL
    credentials = connection.delete("DELETE FROM agent_credentials WHERE agent_type = 'gemini_cli'")
    orders = %w[company_memberships agency_memberships].sum do |table|
      connection.update("UPDATE #{table} SET runtime_order = array_remove(runtime_order, 'gemini_cli') " \
                        "WHERE 'gemini_cli' = ANY (runtime_order)")
    end
    connection.update("UPDATE company_memberships SET selected_agents = array_remove(selected_agents, 'gemini_cli') " \
                      "WHERE 'gemini_cli' = ANY (selected_agents)")
    say "#{steps} steps and #{runs} unfinished runs unpinned, #{credentials} connections removed, #{orders} runtime orders changed"
  end

  def down
    # Nothing to restore: which steps named it is not kept, and the keys are gone.
  end
end
