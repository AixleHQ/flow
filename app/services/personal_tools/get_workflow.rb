# frozen_string_literal: true

module PersonalTools
  class GetWorkflow < Base
    tool do
      display_name "Get Workflow"
      description "Return a workflow's full definition: base resources, steps, sub-steps, agents, " \
                  "dependencies. Step and sub-step instructions come back complete — use " \
                  "get_workflow_step for one step's remaining wiring (retries, failure and skip " \
                  "policy, preferred model, asset specs). draft_workflow_id names the workflow's open " \
                  "draft; on a draft, draft_of_workflow_id names the live workflow."
      audience :user
      tags :workflows
      read_only
      returns "ToolOutputs::WorkflowResource"
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = Workflow.editable_for_project(project).find_by(id: params[:workflow_id])
      return error("Workflow not found in this project") unless workflow

      steps = workflow.steps.not_deleted.includes(:agent, :resource_links, :sub_steps).order(:position).to_a
      success(ToolOutputs::WorkflowResource.new(workflow, params: { steps: steps }).to_h)
    end
  end
end
