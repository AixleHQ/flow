# frozen_string_literal: true

module PersonalTools
  class SkipStepRun < Base
    tool do
      display_name "Skip Step Run"
      description "Skip the step a workflow run is on, or the one step_run_id names, and stop its session."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :run_id, type: :integer, description: "Workflow run id.", required: true
      param :step_run_id, type: :integer,
                          description: "Step run id, from get_workflow_run. Needed when several steps run side by side."
      param :reason, type: :string, description: "Why the step is being skipped."
    end

    def execute
      project = find_project!
      authorize!(project, :skip_step?, policy: Web::Company::Projects::WorkflowRunsPolicy, project: project)
      run = find_controllable_run!(project)

      started = run.step_runs.started.order(:started_at, :id).to_a
      if params[:step_run_id].present?
        step_run = find_step_run!(run)
      elsif started.many?
        return error("Steps #{started.map(&:id).join(', ')} are running side by side: pass step_run_id")
      else
        step_run = started.first
        return error("No step of run #{run.id} is running") unless step_run
      end

      result = WorkflowService.skip_step(step_run: step_run, reason: params[:reason], by: user)
      return error(result[:error]) unless result[:ok]

      success(run_id: run.id, skipped_step_run_id: step_run.id)
    end
  end
end
