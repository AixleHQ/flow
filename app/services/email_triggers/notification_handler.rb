# frozen_string_literal: true

module EmailTriggers
  # One message from the inbound queue: an email SES received and stored in the
  # bucket, or what became of a reply Flow sent (docs/design/email-triggers.md
  # §5.2, §8.4). SNS delivers raw, but an envelope is unwrapped all the same.
  module NotificationHandler
    VERDICT_KEYS = { "spam" => "spamVerdict", "virus" => "virusVerdict", "spf" => "spfVerdict",
                     "dkim" => "dkimVerdict", "dmarc" => "dmarcVerdict" }.freeze

    module_function

    def call(body)
      notification = unwrap(body)
      if notification["notificationType"] == "Received"
        receive(notification)
      elsif DeliveryEvents::TYPES.include?(notification["eventType"])
        DeliveryEvents.record(notification)
      end
    end

    def unwrap(body)
      body = body.to_h
      return body unless body["Type"] == "Notification" && body["Message"].is_a?(String)

      JSON.parse(body["Message"])
    rescue JSON::ParserError
      {}
    end

    def receive(notification)
      receipt = notification["receipt"].to_h
      action = receipt["action"].to_h
      return if action["type"] != "S3" || action["objectKey"].blank?

      # Redelivery would not move the object, so it is answered, not retried.
      if action["bucketName"] != Config.bucket
        return Rails.logger.warn("[EmailTriggers::NotificationHandler] ignored an email stored outside the inbound bucket")
      end

      location = { "storage" => "s3", "bucket" => action["bucketName"], "key" => action["objectKey"] }
      Receiver.call(
        raw: RawStore.read(location), recipients: receipt["recipients"], raw_location: location,
        verdicts: VERDICT_KEYS.transform_values { |key| receipt.dig(key, "status") }.compact,
        ses_message_id: notification.dig("mail", "messageId"), authserv_id: Authentication::SES_AUTHSERV_ID
      )
    end
  end
end
