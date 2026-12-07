# frozen_string_literal: true

module Workflows
  class NotificationPruneWorkflow < Base
    def run(_input = nil)
      execute_activity(
        activities.inbox_prune_activity, {},
        start_to_close_timeout: 900,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 2)
      )
    end
  end
end
