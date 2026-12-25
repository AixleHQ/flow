# frozen_string_literal: true

module Activities
  module Workflow
    class LaunchStepSessionActivity < ::Activities::Base
      def run(input)
        step_run = StepRun.find(input.step_run_id)
        session = SessionService.create_for_workflow_step(step_run: step_run)
        announce_decision(step_run) if awaits_decision?(step_run)

        { "terminal_session_id" => session.id, "step_run_id" => step_run.id }
      rescue AgentCredential::PreflightError => e
        step_run.mark_failed!(e.message)
        return no_session(step_run) if step_run.skipped?

        # The owner reads this on the step; renewing the login is theirs to do.
        raise Temporalio::Error::ApplicationError.new(e.message, type: "PreflightError", non_retryable: true,
                                                      category: TemporalExceptions::BENIGN)
      rescue Runners::Errors::Refused => e
        # The runner is the workflow's to change; a retry finds the same runner.
        WorkflowService.fail_step_on_runner_refusal(step_run: step_run, refusal: e)
        return no_session(step_run) if step_run.skipped?

        raise Temporalio::Error::ApplicationError.new(e.message, type: "RunnerRefused", non_retryable: true,
                                                      category: TemporalExceptions::BENIGN)
      rescue SessionAdmissionService::Stopped => e
        # Skipped before its session launched: the run moves on, so this is not a failure.
        return no_session(step_run) if step_run.reload.skipped?

        give_up(step_run, e) unless step_run.workflow_run.reload.stopped?
        # The run was cancelled, or its company stopped, before this step launched;
        # a retry finds the same thing.
        raise TemporalExceptions.non_retryable(e, benign: true)
      rescue Temporalio::Error::CanceledError
        raise
      rescue StandardError => e
        if step_run && last_try?(e)
          give_up(step_run, e)
          return no_session(step_run) if step_run.skipped?
        end
        raise
      end

      private

      def no_session(step_run)
        { "terminal_session_id" => nil, "step_run_id" => step_run.id }
      end

      # Activities::Base makes the two record errors final on any try.
      def last_try?(error)
        return true if error.is_a?(ActiveRecord::RecordNotFound) || error.is_a?(ActiveRecord::RecordInvalid)

        info = Temporalio::Activity::Context.current.info
        limit = info.retry_policy&.max_attempts.to_i
        limit.positive? && info.attempt >= limit
      end

      # Nothing else ends this step, and a session an earlier try left in the queue
      # would still be launched. A failure here must not hide the launch error.
      def give_up(step_run, error)
        message = "The step's session could not be launched: #{error.message}"
        return unless step_run.reload.mark_failed!(message)

        session = step_run.terminal_session
        Sessions::Lifecycle.fail(session, error_message: message) if session && !session.ended?
      rescue StandardError => e
        log(:error, "step_run ##{step_run.id} not closed: #{e.message}")
      end

      # The same rule as PrepareStepListActivity and WorkflowExecutionWorkflow#auto_advance?: a
      # step that does not advance on its own waits for its owner to approve, skip or retry.
      def awaits_decision?(step_run)
        run = step_run.workflow_run
        return false if run.non_interactive?
        return true if run.interactive?

        override = (run.step_overrides || {})[step_run.step_id.to_s] || {}
        !(override.key?("auto_run") ? override["auto_run"] : step_run.step.allow_non_interactive)
      end

      def announce_decision(step_run)
        Notifications.publish("step.awaiting_decision", subject: step_run, project: step_run.workflow_run.project)
      end
    end
  end
end
