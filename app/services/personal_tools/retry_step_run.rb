# frozen_string_literal: true

module PersonalTools
  class RetryStepRun < Base
    tool do
      display_name "Retry Step Run"
      description "Retry a failed workflow run: starts a new run with the same parameters."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :run_id, type: :integer, description: "Workflow run id.", required: true
      param :step_run_id, type: :integer, description: "Failed step run id, from get_workflow_run. Defaults to the latest failed step."
    end

    def execute
      project = find_project!
      authorize!(project, :retry_step?, policy: Web::Company::Projects::WorkflowRunsPolicy, project: project)
      run = find_controllable_run!(project)

      step_run = params[:step_run_id].present? ? find_step_run!(run) : run.latest_failed_step_run
      return error("No retryable step") unless step_run&.retryable?

      result = WorkflowService.retry_step(step_run: step_run, by: user)
      return error(result[:error]) unless result[:ok]

      success(run_id: result[:run].id, retried_step_run_id: nil)
    end
  end
end
