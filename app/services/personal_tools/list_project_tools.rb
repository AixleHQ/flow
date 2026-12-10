# frozen_string_literal: true

module PersonalTools
  # The catalog a workflow author picks a step's `tool_ids` from.
  #
  # Deliberately NOT chained with `.ui_visible`: that scope means "custom tools
  # the UI lets you manage" (`db_source`), which is mutually exclusive with the
  # platform half of `visible_for_project` — chaining the two stripped every
  # platform tool back out and answered `[]` for any project without custom
  # tools. `visible_for_project` is the same set the UI pickers offer, so it is
  # what an MCP client should see too.
  class ListProjectTools < Base
    # High enough that a real project is never clipped; when it is, the payload
    # says so instead of pretending the list is complete.
    LIMIT = 200

    tool do
      display_name "List Project Tools"
      description "List the tools available in a project — attachable platform tools plus the " \
                  "project's own custom tools — with description, tags and integration " \
                  "requirement, so a step's tool_ids can be chosen rather than guessed. These are the " \
                  "tools to attach: board, chat, tracker, Coder and Azure DevOps tools are never " \
                  "served to a session that did not attach them."
      audience :user
      tags :resources
      read_only
      returns project_id: :integer, tools_count: :integer, tools: [ "ToolOutputs::ProjectToolRowResource" ],
              truncated: :boolean, note: optional(:string)
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::ToolsPolicy, project: project)

      # One row past the cap: enough to tell "exactly full" from "clipped".
      found = Tool.visible_for_project(project).order(:source, :name).limit(LIMIT + 1).to_a
      truncated = found.size > LIMIT
      rows = ToolOutputs::ProjectToolRowResource.new(found.first(LIMIT)).to_h

      payload = { project_id: project.id, tools_count: rows.size, tools: rows, truncated: truncated }
      payload[:note] = "Listing capped at #{LIMIT} tools; more are available." if truncated
      success(payload)
    end
  end
end
