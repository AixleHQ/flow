# frozen_string_literal: true

module Activities
  module EmailTriggers
    # Reads what SES put on the inbound queue: received mail and the delivery
    # events of replies (docs/design/email-triggers.md §5.2).
    class DrainInboundActivity < ::Activities::Base
      def run(_input = nil)
        queue = ::EmailTriggers::InboundQueue.new
        return { read: 0 } unless ::EmailTriggers::Config.configured? && queue.configured?

        { read: queue.each_message { |body| ::EmailTriggers::NotificationHandler.call(body) } }
      end
    end
  end
end
