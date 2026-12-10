# frozen_string_literal: true

module PersonalTools
  class ListAgents < Base
    tool do
      display_name "List Agents"
      description "List the agents available in a project (usable as a step's agent)."
      audience :user
      tags :workflows
      read_only
      returns project_id: :integer, agents: [ "ToolOutputs::AgentRowResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::AgentsPolicy, project: project)

      agents = Agent.visible_for_project(project).limit(100).to_a
      success(project_id: project.id, agents: ToolOutputs::AgentRowResource.new(agents).to_h)
    end
  end
end
