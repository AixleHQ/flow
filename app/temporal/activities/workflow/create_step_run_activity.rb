# frozen_string_literal: true

module Activities
  module Workflow
    class CreateStepRunActivity < ::Activities::Base
      def run(input)
        workflow_run = WorkflowRun.find(input.workflow_run_id)
        step = Step.find(input.step_id)
        attempts = workflow_run.step_runs.where(step: step).order(:id)

        step_run = if input.force_new
                     left_by_earlier_attempt(attempts) || StepRun.next_attempt!(workflow_run: workflow_run, step: step)
        else
                     attempts.first || workflow_run.step_runs.create!(step: step)
        end

        { "step_run_id" => step_run.id }
      end

      private

      # Temporal runs this activity again when it never got the result: the worker
      # died, or the call timed out, after the row was committed. That row is the
      # step's last one and still untouched, because the workflow never got its id.
      # Every path that asks for a new attempt has moved the one before it on.
      def left_by_earlier_attempt(attempts)
        return if Temporalio::Activity::Context.current.info.attempt <= 1

        last = attempts.last
        last if last&.pending? && last.terminal_session_id.nil? && last.started_at.nil?
      end
    end
  end
end
