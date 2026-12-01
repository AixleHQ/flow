# frozen_string_literal: true

module EmailTriggers
  # What SES reports about a reply Flow sent, matched to it by the Message-ID
  # Flow gave it, and the per-inbox breaker that pauses an address's replies
  # when they bounce or draw complaints (docs/design/email-triggers.md §8.4).
  module DeliveryEvents
    TYPES = %w[Bounce Complaint Delivery Reject].freeze
    STATUS = { "Delivery" => "delivered", "Bounce" => "bounced", "Complaint" => "complained", "Reject" => "bounced" }.freeze

    INBOX_WINDOW = 7.days
    INBOX_MIN_SENT = 20
    INBOX_BOUNCE_RATE = 0.05
    INBOX_COMPLAINTS = 2

    module_function

    def record(event)
      type = event["eventType"]
      return if type == "Bounce" && event.dig("bounce", "bounceType") != "Permanent"

      message = outbound_message(event)
      return if message.nil?
      return if message.status.in?(%w[bounced complained]) && type == "Delivery"

      message.update!(status: STATUS.fetch(type), ses_message_id: message.ses_message_id || event.dig("mail", "messageId"))
      trip(message.email_inbox) if message.status.in?(%w[bounced complained])
    end

    def outbound_message(event)
      id = event.dig("mail", "commonHeaders", "messageId").to_s.delete_prefix("<").delete_suffix(">")
      return nil if id.blank?

      EmailMessage.outbound.find_by(message_id: id)
    end

    def trip(inbox)
      sent = inbox.email_messages.outbound.where(created_at: INBOX_WINDOW.ago..)
      complaints = sent.where(status: "complained").count
      return inbox.pause_replies!("complaints") if complaints >= INBOX_COMPLAINTS
      return if sent.count < INBOX_MIN_SENT

      inbox.pause_replies!("bounces") if sent.where(status: "bounced").count > sent.count * INBOX_BOUNCE_RATE
    end
  end
end
