# frozen_string_literal: true

module EmailTriggers
  # The queue SES notifications reach through SNS: received mail, and the
  # delivery events of agents' replies (docs/design/email-triggers.md §5.2, §8.4).
  class InboundQueue < ::SqsQueue
    private

    def queue_url = Config.queue_url
    def region = Config.region
  end
end
