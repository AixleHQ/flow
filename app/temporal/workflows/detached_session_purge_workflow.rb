# frozen_string_literal: true

module Workflows
  class DetachedSessionPurgeWorkflow < Base
    def run(_input = nil)
      execute_activity(
        activities.session_purge_detached_activity, {},
        start_to_close_timeout: 3600,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 1)
      )
    end
  end
end
