# frozen_string_literal: true

module EmailTriggers
  # When an email thread's run ends, the emails skipped while it ran start one
  # more run, for the latest of them — the same rule as for pull requests
  # (PullRequests::FollowUpRun), on the shared run-transition seam.
  module FollowUpRun
    TRANSITIONS = %w[completed failed].freeze

    module_function

    def applies?(dispatch, transition = nil)
      (transition.nil? || TRANSITIONS.include?(transition.to_s)) &&
        dispatch.trigger_binding&.email? && TriggerSupport.event?(dispatch.trigger_event)
    end

    def report(dispatch, transition)
      return unless TRANSITIONS.include?(transition.to_s)

      run = dispatch.workflow_run&.reload
      return unless run && run.state.to_s == transition.to_s

      follow_up = TriggerSupport.follow_up_dispatch(run, dispatch.trigger_event.subject)
      return unless follow_up

      TriggerEngine.fire_for_binding(binding: follow_up.trigger_binding, event: follow_up.trigger_event)
    end
  end
end
