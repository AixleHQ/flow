# frozen_string_literal: true

module Workflows
  class RunnerHealthCheckWorkflow < Base
    def run(_input = nil)
      health = execute_activity(
        activities.runner_health_check_activity, {},
        start_to_close_timeout: 120,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 2)
      )
      execute_activity(
        activities.runner_health_reconcile_activity, {},
        start_to_close_timeout: 120,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 2)
      )
      health
    end
  end
end
