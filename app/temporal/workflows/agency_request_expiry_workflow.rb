# frozen_string_literal: true

module Workflows
  class AgencyRequestExpiryWorkflow < Base
    def run(_input = nil)
      execute_activity(
        activities.agency_requests_expire_activity, {},
        start_to_close_timeout: 300,
        retry_policy: Temporalio::RetryPolicy.new(max_attempts: 2)
      )
    end
  end
end
