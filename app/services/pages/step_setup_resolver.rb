# frozen_string_literal: true

module Pages
  # The setup a step's own sessions get (its workflow's base lists, the step's, and
  # the project's when the workflow inherits them), resolved for a page agent,
  # which runs no step: there is no run, no task and no origin to add.
  class StepSetupResolver < SessionConfigResolver
    def initialize(session, step)
      super(session)
      @setup_step = step
    end

    private

    def step = @setup_step
    def workflow = @setup_step.workflow
    def step_run = nil
    def workflow_run = nil
    def board_task = nil
    def workflow_session? = true
    def standalone_session? = false
    def board_triggered? = false
    def resolve_mode = "interactive"
  end
end
