# frozen_string_literal: true

module Workflows
  class CompanyDeletionSweepWorkflow < Base
    def run(_input = nil)
      marked = execute_activity(
        activities.tenants_mark_abandoned_trials_activity, {},
        start_to_close_timeout: 600,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 2)
      )
      purged = execute_activity(
        activities.tenants_purge_pending_deletion_activity, {},
        start_to_close_timeout: 3600,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 1)
      )
      { "marked" => marked, "purged" => purged }
    end
  end
end
