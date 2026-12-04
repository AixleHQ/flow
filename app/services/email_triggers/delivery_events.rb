# frozen_string_literal: true

module EmailTriggers
  # What SES reports about a reply Flow sent, matched to it by the message tag
  # Flow gave it, and the per-inbox breaker that pauses an address's replies
  # when they bounce or draw complaints (docs/design/email-triggers.md §8.4).
  module DeliveryEvents
    TYPES = %w[Bounce Complaint Delivery Reject].freeze
    STATUS = { "Delivery" => "delivered", "Bounce" => "bounced", "Complaint" => "complained", "Reject" => "bounced" }.freeze

    # SES rewrites the Message-ID it is given, so a reply is found by this tag
    # (X-SES-MESSAGE-TAGS), which its events carry back under mail.tags.
    TAG = "flow_reply"

    # SES refuses an address on its suppression list without trying it and
    # leaves that out of its bounce rate, so the breakers leave it out too.
    SUPPRESSED_SUBTYPES = %w[OnAccountSuppressionList Suppressed OnTenantSuppressionList].freeze
    SUPPRESSED_DETAIL = "Not sent: the address bounced or complained before and is on the suppression list."

    # Worst last: a message, and each recipient, keeps the worst outcome reported.
    # A forwarder can accept a reply (Delivery) and fail it later (Bounce), and
    # events arrive in any order.
    MESSAGE_ORDER = %w[sent delivered bounced complained].freeze
    RECIPIENT_ORDER = %w[delivered suppressed bounced complained].freeze
    DETAIL_LIMIT = 500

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

      counted = !suppressed?(event)
      status = counted ? worst(MESSAGE_ORDER, message.status, STATUS.fetch(type)) : message.status
      message.update!(status: status, ses_message_id: message.ses_message_id || event.dig("mail", "messageId"),
                      delivery_report: merge(message.delivery_report, recipients(event)))
      trip(message.email_inbox) if counted && type != "Delivery"
    end

    def outbound_message(event)
      token = Array(event.dig("mail", "tags", TAG)).first
      return nil if token.blank?

      EmailMessage.outbound.find_by(message_id: ReplySender.message_id(token))
    end

    def suppressed?(event)
      event["eventType"] == "Bounce" && SUPPRESSED_SUBTYPES.include?(event.dig("bounce", "bounceSubType"))
    end

    # { address => { "status" =>, "detail" => } } for the recipients the event is about.
    def recipients(event)
      case event["eventType"]
      when "Delivery"
        each_address(event.dig("delivery", "recipients")) { { "status" => "delivered" } }
      when "Bounce"
        Array(event.dig("bounce", "bouncedRecipients")).to_h { |recipient| bounced(event, recipient) }
      when "Complaint"
        each_address(Array(event.dig("complaint", "complainedRecipients")).pluck("emailAddress")) { { "status" => "complained" } }
      when "Reject"
        detail = "Not sent: SES rejected the message (#{event.dig('reject', 'reason')})."
        each_address(event.dig("mail", "destination")) { { "status" => "bounced", "detail" => detail } }
      else
        {}
      end
    end

    def each_address(addresses)
      Array(addresses).compact_blank.to_h { |address| [ address.to_s.downcase, yield ] }
    end

    def bounced(event, recipient)
      address = recipient["emailAddress"].to_s.downcase
      return [ address, { "status" => "suppressed", "detail" => SUPPRESSED_DETAIL } ] if suppressed?(event)

      detail = diagnostic(recipient["diagnosticCode"]) || recipient["status"].presence || event.dig("bounce", "bounceSubType")
      [ address, { "status" => "bounced", "detail" => detail }.compact ]
    end

    # "smtp; 550 5.1.1 user unknown" -> "550 5.1.1 user unknown"
    def diagnostic(code)
      code.to_s.sub(/\A\s*smtp\s*;\s*/i, "").squish.truncate(DETAIL_LIMIT).presence
    end

    def merge(report, entries)
      entries.each_with_object(report.to_h.dup) do |(address, entry), merged|
        current = merged[address]&.fetch("status", nil)
        merged[address] = entry if current.nil? || worst(RECIPIENT_ORDER, current, entry["status"]) == entry["status"]
      end
    end

    def worst(order, current, incoming)
      order.index(incoming).to_i >= order.index(current).to_i ? incoming : current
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
