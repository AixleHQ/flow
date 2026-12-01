# frozen_string_literal: true

module Workflows
  # Drains the inbound email queue (see app/temporal/schedules.yml). Receiving is
  # keyed on the Message-ID per address, so a repeated attempt records nothing twice.
  class InboundEmailWorkflow < Base
    def run(_input = nil)
      execute_activity(
        activities.email_triggers_drain_inbound_activity, {},
        start_to_close_timeout: 300
      )
    end
  end
end
