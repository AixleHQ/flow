# frozen_string_literal: true

# Limits the provider calls made while this request is served: how long the clients may
# sleep between retries (Http::RetryWait) and how long the calls may take in all
# (Http::Deadline).
module ProviderCallBudget
  extend ActiveSupport::Concern

  included do
    before_action do
      Current.retry_wait_left = Http::RetryWait::WEB_BUDGET
      Http::Deadline.start!
    end
  end
end
