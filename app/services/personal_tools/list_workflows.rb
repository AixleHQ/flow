# frozen_string_literal: true

module PersonalTools
  class ListWorkflows < Base
    tool do
      display_name "List Workflows"
      description "List the workflows visible in a project, with step counts."
      audience :user
      tags :workflows
      read_only
      returns project_id: :integer, workflows: [ "ToolOutputs::WorkflowRowResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)

      workflows = Workflow.visible_for_project(project).order(:name).limit(100).to_a
      step_counts = Step.not_deleted.unscope(:order).where(workflow_id: workflows.map(&:id)).group(:workflow_id).count
      success(project_id: project.id,
              workflows: ToolOutputs::WorkflowRowResource.new(workflows, params: { step_counts: step_counts }).to_h)
    end
  end
end
