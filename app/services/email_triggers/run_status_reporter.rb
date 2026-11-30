# frozen_string_literal: true

module EmailTriggers
  # Tells the person whose email started a run that it failed, in the thread,
  # when the trigger reports failures (docs/design/email-triggers.md §8.5). The
  # run's agent may never get to say so itself. No internal detail and no link:
  # the sender may have no account.
  module RunStatusReporter
    TEXT = "Sorry — the workflow your email started failed before it could finish, so there is no answer this time. " \
           "Someone on the team can see what went wrong."

    module_function

    def applies?(dispatch, transition = nil)
      binding = dispatch.trigger_binding
      binding&.email? && binding.status_reporting.to_s == "failures" && TriggerSupport.event?(dispatch.trigger_event) &&
        (transition.nil? || transition.to_s == "failed")
    end

    def report(dispatch, transition)
      return unless transition.to_s == "failed"

      run = dispatch.workflow_run&.reload
      return unless run&.failed?

      message = TriggerSupport.message_for(dispatch.trigger_event)
      return if message.nil? || !message.authenticated

      ReplySender.call(replying_to: message, text: TEXT, workflow_run: run)
    rescue ReplySender::Refused => e
      Rails.logger.info("[EmailTriggers::RunStatusReporter] run #{run&.id}: #{e.message}")
    end
  end
end
