# frozen_string_literal: true

# Limits how long the provider clients may sleep between retries while this request
# is being served (Http::RetryWait).
module RetryWaitBudget
  extend ActiveSupport::Concern

  included do
    before_action { Current.retry_wait_left = Http::RetryWait::WEB_BUDGET }
  end
end
