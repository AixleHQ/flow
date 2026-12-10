# frozen_string_literal: true

module PersonalTools
  class GetStepRun < Base
    tool do
      display_name "Get Step Run"
      description "Return one step run in full: state, timings, retry count, error " \
                  "category/message/history, skip reason and note, plus its terminal session's " \
                  "state, error and context metadata (where the BMAD install status lands). " \
                  "This is the tool for diagnosing a step that failed instead of just seeing " \
                  "that it did — get_workflow_run only reports states. The context builder's " \
                  "per-section breakdown and resource resolution are left out unless include_context is true."
      audience :user
      tags :workflows
      read_only
      returns "ToolOutputs::StepRunResource"
      param :project_id, type: :integer, description: "Project id.", required: true
      param :step_run_id, type: :integer, description: "Step run id, from get_workflow_run.", required: true
      param :include_context, type: :boolean,
                              description: "Also return how the session's context was built: every section, and " \
                                           "which tools, skills and repositories resolved from where (default false)."
    end

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::WorkflowRunsPolicy, project: project)
      step_run = find_step_run(project)
      return error("Step run not found in this project") unless step_run

      success(ToolOutputs::StepRunResource.new(step_run, params: { include_context: params[:include_context] }).to_h)
    end

    private

    # Scoped through the project's own workflow runs — never a global
    # StepRun.find, which would reach another company's run by id.
    def find_step_run(project)
      StepRun.where(workflow_run_id: WorkflowRun.where(project: project).select(:id))
             .includes(:step, :terminal_session)
             .find_by(id: params[:step_run_id])
    end
  end
end
