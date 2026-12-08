# frozen_string_literal: true

module Agents
  # A step that pins no runtime stopped on its owner's quota or login: it runs again
  # on the next runtime in the owner's order that can start (docs/design/runtime-order.md,
  # "Moving a stopped step"). The workflow then creates the step's next run, and
  # SessionService, leaving out the runtimes this run stopped on, starts it on the
  # runtime named here.
  module NextRuntime
    STOPS = { "quota_exceeded" => "its quota ran out", "auth_expired" => "its login failed" }.freeze

    module_function

    # @return [Boolean] whether the step runs again on another runtime
    def move!(run, step_run:)
      from = step_run&.terminal_session&.agent_type
      return false if from.nil? || run.agent_runtime.present? || step_run.step.required_agent_runtime.present?

      to = RuntimeOrder.next_runtime(user_id: run.user_id, company_id: run.project&.company_id,
                                     except: run.runtimes_stopped_on | [ from ])
      return false if to.nil?

      note = "#{AgentRuntime.label_for(from)} stopped: #{STOPS.fetch(step_run.error_category.to_s, 'it stopped')}. " \
             "Running again on #{AgentRuntime.label_for(to)}, next in #{run.user&.name || 'the owner'}'s runtime order."
      run.transaction do
        step_run.update!(error_message: [ step_run.error_message, note ].compact_blank.join("\n\n"))
        # The stop is behind the run now, as after a team handoff: left in place it
        # would read as why a run that then completes, or fails on something else, ended.
        run.update!(failure_reason: nil, failed_agent_credential_id: nil)
      end
      true
    end
  end
end
