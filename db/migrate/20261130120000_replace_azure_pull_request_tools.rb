# frozen_string_literal: true

# The Azure DevOps pull request tools the pull-request port now covers are gone from the
# app (docs/design/azure-devops-pull-requests-on-port.md). Every workflow, step and session
# that is not over gets their pull_request_* replacements instead, so it keeps what it could
# do. A suspended session counts as not over: it can be restored.
#
# Runs before the reconciler retires the old rows, which it does only once no migration is
# pending; the old rows are matched retired or not. Reads the tables through inline models
# and loads no app class. Idempotent.
class ReplaceAzurePullRequestTools < ActiveRecord::Migration[8.1]
  REPLACEMENTS = {
    "azure_devops_list_pull_requests" => "pull_request_list",
    "azure_devops_get_pull_request" => "pull_request_get",
    "azure_devops_get_pull_request_changes" => "pull_request_changes",
    "azure_devops_create_pull_request" => "pull_request_create",
    "azure_devops_update_pull_request" => "pull_request_update",
    "azure_devops_list_pull_request_threads" => "pull_request_list_comments",
    "azure_devops_create_pull_request_thread" => "pull_request_add_comment",
    "azure_devops_reply_pull_request_thread" => "pull_request_add_comment",
    "azure_devops_complete_pull_request" => "pull_request_merge",
    "azure_devops_vote_pull_request" => "pull_request_review"
  }.freeze

  ENDED_SESSION_STATES = %w[finished failed cancelled restored].freeze

  class MigrationWorkflowLink < ActiveRecord::Base
    self.table_name = "workflow_resource_links"
  end

  class MigrationStepLink < ActiveRecord::Base
    self.table_name = "step_resource_links"
  end

  def up
    old_ids = code_tool_ids(REPLACEMENTS.keys, live_only: false)
    new_ids = code_tool_ids(REPLACEMENTS.values.uniq, live_only: true)
    @replacements = old_ids.to_h { |name, id| [ id, new_ids[REPLACEMENTS.fetch(name)] ] }.compact
    if @replacements.empty?
      say "replace_azure_pull_request_tools: nothing to replace"
      return
    end

    workflows = replace_links(MigrationWorkflowLink, :workflow_id)
    steps = replace_links(MigrationStepLink, :step_id)
    sessions = replace_session_tools
    say "replace_azure_pull_request_tools: #{workflows} workflows, #{steps} steps, #{sessions} sessions"
  end

  def down
    # Irreversible: the replaced tools no longer exist in the app.
  end

  private

  def code_tool_ids(names, live_only:)
    sql = "SELECT name, id FROM tools WHERE source = 'code' AND name IN (#{quoted(names)})"
    sql += " AND deleted_at IS NULL" if live_only
    select_rows(sql).to_h { |name, id| [ name, id.to_i ] }
  end

  def replace_links(model, owner_column)
    owner_ids = model.where(tool_id: @replacements.keys).distinct.pluck(owner_column)
    owner_ids.each do |owner_id|
      links = model.where(owner_column => owner_id)
      present = links.where.not(tool_id: nil).pluck(:tool_id)
      replaced = present & @replacements.keys
      position = links.maximum(:position).to_i
      (replaced.map { |id| @replacements[id] }.uniq - present).each_with_index do |tool_id, index|
        model.create!(owner_column => owner_id, tool_id: tool_id, position: position + index + 1)
      end
      links.where(tool_id: replaced).delete_all
    end
    owner_ids.size
  end

  def replace_session_tools
    session_ids = select_values(<<~SQL.squish).map(&:to_i)
      SELECT DISTINCT session_tools.terminal_session_id FROM session_tools
        JOIN terminal_sessions ON terminal_sessions.id = session_tools.terminal_session_id
        WHERE session_tools.tool_id IN (#{@replacements.keys.join(', ')})
          AND terminal_sessions.state NOT IN (#{quoted(ENDED_SESSION_STATES)})
    SQL
    session_ids.each do |session_id|
      present = select_values("SELECT tool_id FROM session_tools WHERE terminal_session_id = #{session_id}").map(&:to_i)
      replaced = present & @replacements.keys
      (replaced.map { |id| @replacements[id] }.uniq - present).each do |tool_id|
        execute "INSERT INTO session_tools (terminal_session_id, tool_id) VALUES (#{session_id}, #{tool_id})"
      end
      execute "DELETE FROM session_tools WHERE terminal_session_id = #{session_id} AND tool_id IN (#{replaced.join(', ')})"
    end
    session_ids.size
  end

  def quoted(values) = values.map { |value| connection.quote(value) }.join(", ")
end
