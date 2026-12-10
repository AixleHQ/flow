# frozen_string_literal: true

module PersonalTools
  class GetWorkflowRun < Base
    tool do
      display_name "Get Workflow Run"
      description "Return a workflow run with the state of each of its step runs, and the files its steps " \
                  "wrote to /workspace/outputs (read one with read_asset, source run). A run started for a board " \
                  "task names it in `task_number` and `task_title`. A test run of a workflow " \
                  "draft has `draft_test` true and `draft_of_workflow_id` naming the live workflow."
      audience :user
      tags :workflows
      read_only
      returns "ToolOutputs::WorkflowRunResource"
      param :project_id, type: :integer, description: "Project id.", required: true
      param :run_id, type: :integer, description: "Workflow run id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::WorkflowRunsPolicy, project: project)
      run = WorkflowRun.where(project: project).includes(:workflow_run_assets, step_runs: :step)
                       .find_by(id: params[:run_id])
      return error("Run not found in this project") unless run

      success(ToolOutputs::WorkflowRunResource.new(run).to_h)
    end
  end
end
