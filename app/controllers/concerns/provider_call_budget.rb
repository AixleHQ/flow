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

  class_methods do
    # For an action that makes a long chain of provider calls, such as connecting or testing
    # a connection: under the page limit a slow but working provider would fail it every time.
    def connect_deadline(only:)
      before_action(only: only) { Http::Deadline.start!(Http::Deadline.connect_limit) }
    end
  end
end
