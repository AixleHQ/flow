# frozen_string_literal: true

module EmailTriggers
  # The deployment's inbound mail settings (docs/design/email-triggers.md §13).
  module Config
    INGRESSES = %w[ses raw].freeze

    module_function

    def settings
      ::Settings.inbound_email || Hashie::Mash.new
    end

    def domain
      settings.domain.to_s.strip.downcase.presence
    end

    def configured?
      domain.present?
    end

    def ingress
      INGRESSES.include?(settings.ingress.to_s) ? settings.ingress.to_s : "ses"
    end

    def queue_url = settings.queue_url.presence
    def bucket = settings.bucket.presence
    def raw_token = settings.raw_token.presence
    def trusted_authserv_id = settings.trusted_authserv_id.to_s.strip.downcase.presence

    # The queue's own region: SQS URLs name it, and the bucket SES writes to sits beside it.
    def region
      queue_url.to_s[%r{\Ahttps://sqs\.([a-z0-9-]+)\.amazonaws\.com/}, 1] || ::Settings.aws&.region.presence || "us-east-1"
    end

    def reply_smtp_settings
      reply = ::Settings.email_reply || Hashie::Mash.new
      source = reply.address.present? ? reply : (::Settings.mailer || Hashie::Mash.new)
      {
        address: source.address, port: source.port.presence&.to_i, domain: ::Settings.mailer&.domain,
        user_name: source.user_name, password: source.password,
        authentication: (source.authentication.presence || "plain").to_sym, enable_starttls_auto: true
      }.compact
    end

    def reply_configuration_set
      ::Settings.email_reply&.configuration_set.presence
    end
  end
end
