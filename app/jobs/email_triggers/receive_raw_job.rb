# frozen_string_literal: true

module EmailTriggers
  # The receiver for a message the raw ingress stored. A message that reached no
  # Flow inbox is deleted again: nothing will ever read it.
  class ReceiveRawJob < ApplicationJob
    queue_as :default

    HEADER_RECIPIENTS = %w[To Cc Delivered-To X-Original-To].freeze

    def perform(location, envelope_recipients = [])
      raw = RawStore.read(location)
      recipients = Array(envelope_recipients).presence || header_recipients(raw)
      written = Receiver.call(raw: raw, recipients: recipients, raw_location: location,
                              authserv_id: Config.trusted_authserv_id)
      RawStore.delete(location) if written.empty?
    rescue RawStore::Error => e
      Rails.logger.warn("[EmailTriggers::ReceiveRawJob] #{e.message}")
    end

    private

    def header_recipients(raw)
      mail = ParsedEmail.parse(raw).mail
      HEADER_RECIPIENTS.flat_map do |name|
        mail.header.fields.select { |field| field.name.to_s.casecmp?(name) }
            .flat_map { |field| field.value.to_s.scan(/[^\s<>,;"]+@[^\s<>,;"]+/) }
      end.map(&:downcase).uniq
    end
  end
end
