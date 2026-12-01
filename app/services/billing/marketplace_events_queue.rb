# frozen_string_literal: true

module Billing
  # The queue a rule in the seller account delivers subscription events into.
  #
  # The one AWS call in this feature that is NOT signed as the seller: the queue
  # lives in the account this application runs in, so the pod's own identity
  # reads it. Nothing here assumes a role.
  class MarketplaceEventsQueue < ::SqsQueue
    DEFAULT_REGION = "us-east-1"

    private

    def settings
      ::Settings.aws_marketplace&.saas || Hashie::Mash.new
    end

    def queue_url = settings.events_queue_url
    def region = settings.region.presence || DEFAULT_REGION
  end
end
