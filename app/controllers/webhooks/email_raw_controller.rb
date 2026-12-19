# frozen_string_literal: true

module Webhooks
  # Raw MIME from a self-hoster's mail server, e.g. a Postfix pipe to curl
  # (docs/design/email-triggers.md §5.2). Answered as soon as the message is
  # stored; the receiver runs in a job.
  class EmailRawController < ActionController::API
    MAX_BYTES = 40.megabytes

    def receive
      return head :not_found unless raw_ingress?
      return head :unauthorized unless authorized?
      return head :content_too_large if request.content_length.to_i > MAX_BYTES

      raw = request.body.read(MAX_BYTES + 1).to_s
      return head :content_too_large if raw.bytesize > MAX_BYTES
      return head :unprocessable_content if raw.strip.empty?

      location = EmailTriggers::RawStore.store(raw)
      EmailTriggers::ReceiveRawJob.perform_later(location, envelope_recipients)
      head :accepted
    end

    private

    def raw_ingress?
      EmailTriggers::Config.configured? && EmailTriggers::Config.ingress == "raw" && EmailTriggers::Config.raw_token.present?
    end

    def authorized?
      given = request.authorization.to_s.delete_prefix("Bearer ").strip
      given.present? && ActiveSupport::SecurityUtils.secure_compare(given, EmailTriggers::Config.raw_token)
    end

    def envelope_recipients
      request.headers["X-Envelope-To"].to_s.split(/[,\s]+/).compact_blank
    end
  end
end
