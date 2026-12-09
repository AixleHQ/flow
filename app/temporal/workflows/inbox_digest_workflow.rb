# frozen_string_literal: true

module Workflows
  class InboxDigestWorkflow < Base
    def run(_input = nil)
      execute_activity(
        activities.inbox_send_digests_activity, {},
        start_to_close_timeout: 900,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 2)
      )
    end
  end
end
