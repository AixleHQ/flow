# frozen_string_literal: true

module PersonalTools
  class RetryStepRun < Base
    tool do
      display_name "Retry Step Run"
      description "Retry the latest failed step of a workflow run, or the one step_run_id names."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :run_id, type: :integer, description: "Workflow run id.", required: true
      param :step_run_id, type: :integer, description: "Step run id, from get_workflow_run."
    end

    def execute
      project = find_project!
      authorize!(project, :retry_step?, policy: Web::Company::Projects::WorkflowRunsPolicy, project: project)
      run = find_controllable_run!(project)

      step_run = params[:step_run_id].present? ? find_step_run!(run) : run.latest_failed_step_run
      return error("No retryable step") unless step_run&.retryable?

      result = WorkflowService.retry_step(step_run: step_run, by: user)
      return error(result[:error]) unless result[:ok]

      # A retry on an already-closed run starts a brand-new run (result[:run]);
      # a live in-place retry stays on the same run and step_run.
      if result[:run]
        success(run_id: result[:run].id, retried_step_run_id: nil)
      else
        success(run_id: run.id, retried_step_run_id: step_run.id)
      end
    end
  end
end
