# frozen_string_literal: true

# Azure DevOps pull requests are served by the pull_request_* tools now, and the azure_devops_*
# pull request tools are deprecated (docs/design/azure-devops-pull-requests-on-port.md). Every
# workflow, step and session that is not over and has one of them gets its pull_request_*
# replacement beside it, so instructions naming either keep working. A suspended session counts
# as not over: it can be restored. Nothing is removed here.
#
# Reads the tables through inline models and loads no app class. Idempotent.
class AttachPullRequestToolsBesideAzureOnes < ActiveRecord::Migration[8.1]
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
    old_ids = code_tool_ids(REPLACEMENTS.keys)
    new_ids = code_tool_ids(REPLACEMENTS.values.uniq)
    @replacements = old_ids.to_h { |name, id| [ id, new_ids[REPLACEMENTS.fetch(name)] ] }.compact
    if @replacements.empty?
      say "attach_pull_request_tools_beside_azure_ones: nothing to attach"
      return
    end

    workflows = attach_links(MigrationWorkflowLink, :workflow_id)
    steps = attach_links(MigrationStepLink, :step_id)
    sessions = attach_session_tools
    say "attach_pull_request_tools_beside_azure_ones: #{workflows} workflows, #{steps} steps, #{sessions} sessions"
  end

  def down
    # Irreversible by intent: after this runs, a pull_request_* tool may have been attached by a
    # person, and nothing records which links came from here.
  end

  private

  def code_tool_ids(names)
    select_rows(<<~SQL.squish).to_h { |name, id| [ name, id.to_i ] }
      SELECT name, id FROM tools WHERE source = 'code' AND deleted_at IS NULL AND name IN (#{quoted(names)})
    SQL
  end

  def attach_links(model, owner_column)
    owner_ids = model.where(tool_id: @replacements.keys).distinct.pluck(owner_column)
    owner_ids.each do |owner_id|
      links = model.where(owner_column => owner_id)
      present = links.where.not(tool_id: nil).pluck(:tool_id)
      position = links.maximum(:position).to_i
      (replacements_for(present) - present).each_with_index do |tool_id, index|
        model.create!(owner_column => owner_id, tool_id: tool_id, position: position + index + 1)
      end
    end
    owner_ids.size
  end

  def attach_session_tools
    session_ids = select_values(<<~SQL.squish).map(&:to_i)
      SELECT DISTINCT session_tools.terminal_session_id FROM session_tools
        JOIN terminal_sessions ON terminal_sessions.id = session_tools.terminal_session_id
        WHERE session_tools.tool_id IN (#{@replacements.keys.join(', ')})
          AND terminal_sessions.state NOT IN (#{quoted(ENDED_SESSION_STATES)})
    SQL
    session_ids.each do |session_id|
      present = select_values("SELECT tool_id FROM session_tools WHERE terminal_session_id = #{session_id}").map(&:to_i)
      (replacements_for(present) - present).each do |tool_id|
        execute "INSERT INTO session_tools (terminal_session_id, tool_id) VALUES (#{session_id}, #{tool_id})"
      end
    end
    session_ids.size
  end

  def replacements_for(tool_ids) = (tool_ids & @replacements.keys).map { |id| @replacements[id] }.uniq

  def quoted(values) = values.map { |value| connection.quote(value) }.join(", ")
end
