# frozen_string_literal: true

module EmailTriggers
  # One inbound message, from either ingress, onto every Flow inbox it was
  # addressed to: recorded in the journal, checked against the guards, and
  # published as an `email.received` event when it passes
  # (docs/design/email-triggers.md §5). A dropped email is recorded, never
  # bounced: the sender may be forged, and a bounce would go to the victim.
  class Receiver
    HOURLY_LIMIT = 60
    SENDER_HOURLY_LIMIT = 20
    FAIL = "FAIL"

    Sender = Struct.new(:address, :authenticated, keyword_init: true) do
      def authenticated? = authenticated
    end

    def self.call(...) = new(...).call

    # raw: the message as received; recipients: the envelope recipients;
    # verdicts: {spam:, virus:, spf:, dkim:, dmarc:} as the ingress saw them.
    def initialize(raw:, recipients:, verdicts: {}, raw_location: {}, ses_message_id: nil, authserv_id: nil)
      @raw = raw
      @recipients = Array(recipients)
      @verdicts = verdicts
      @raw_location = raw_location.to_h
      @ses_message_id = ses_message_id
      @authserv_id = authserv_id
    end

    # Returns the EmailMessage rows written, one per inbox reached.
    def call
      return [] unless Config.configured?

      parsed = ParsedEmail.parse(@raw)
      authentication = Authentication.new(mail: parsed.mail, verdicts: @verdicts, authserv_id: @authserv_id)
      inboxes.filter_map { |inbox, address| receive(inbox, address, parsed, authentication) }
    end

    private

    def inboxes
      @recipients.each_with_object({}) do |address, found|
        inbox = EmailInbox.find_by_address(address)
        if inbox
          found[inbox] ||= address
        elsif address.to_s.downcase.end_with?("@#{Config.domain}")
          Rails.logger.info("[EmailTriggers::Receiver] unknown_address #{address.to_s.split('@').first.to_s[0, 8]}…")
        end
      end
    end

    def receive(inbox, address, parsed, authentication)
      return nil if inbox.email_messages.exists?(message_id: parsed.message_id)

      authenticated = authentication.authenticated?(parsed.from_domain)
      verdicts = authentication.verdicts
      reason = drop_reason(inbox, parsed, verdicts, Sender.new(address: parsed.from_address, authenticated: authenticated))
      message = inbox.email_messages.create!(
        direction: "in", message_id: parsed.message_id, thread_key: thread_key(inbox, parsed),
        in_reply_to: parsed.in_reply_to, from_address: parsed.from_address, from_name: parsed.from_name,
        to_addresses: parsed.to_addresses, cc_addresses: parsed.cc_addresses, subject: parsed.subject,
        text: parsed.text, authenticated: authenticated, verdicts: verdicts, raw_location: @raw_location,
        attachments: parsed.attachments.map(&:journal), delivery_report: parsed.delivery_report,
        ses_message_id: @ses_message_id, status: reason ? "dropped" : "accepted", drop_reason: reason
      )
      unless reason
        tasks = TriggerSupport.comment_on_cards(message)
        message.update!(board_task: tasks.first) if tasks.one?
        publish(inbox, address, parsed, message)
      end
      message
    rescue ActiveRecord::RecordNotUnique
      nil
    end

    def drop_reason(inbox, parsed, verdicts, sender)
      return "disabled" unless listening?(inbox)
      return "virus" if verdicts["virus"] == FAIL
      return "spam" if verdicts["spam"] == FAIL
      return "automatic" if parsed.automatic?
      return "own_message" if own_message?(parsed)
      return "sender_not_allowed" unless inbox.accepts?(sender)

      "rate_limited" if rate_limited?(inbox, parsed.from_address)
    end

    def listening?(inbox)
      inbox.trigger_bindings.active.joins(:workflow).merge(Workflow.active).exists?
    end

    def own_message?(parsed)
      return true if parsed.message_id.end_with?("@#{Config.domain}")

      local, domain = parsed.from_address.to_s.split("@", 2)
      domain == Config.domain && EmailInbox.exists?(local_part: local.to_s.split("+", 2).first)
    end

    def rate_limited?(inbox, from_address)
      recent = inbox.email_messages.inbound.accepted.where(created_at: 1.hour.ago..)
      recent.count >= HOURLY_LIMIT || recent.where(from_address: from_address).count >= SENDER_HOURLY_LIMIT
    end

    # The key the message names, or its own Message-ID. Both are the sender's to
    # write, so a key whose thread exists is taken only by someone who took part in
    # it; anyone else starts a thread of their own, on a key no thread has.
    def thread_key(inbox, parsed)
      key = named_thread_key(inbox, parsed) || parsed.message_id
      return key if joins?(inbox, key, parsed)

      "#{parsed.message_id}##{SecureRandom.hex(6)}"
    end

    def named_thread_key(inbox, parsed)
      return parsed.references.first if parsed.references.any?
      return nil if parsed.in_reply_to.blank?

      inbox.email_messages.find_by(message_id: parsed.in_reply_to)&.thread_key || parsed.in_reply_to
    end

    def joins?(inbox, key, parsed)
      thread = EmailMessage.in_thread(inbox, key)
      return true unless thread.exists?

      sender = parsed.from_address.to_s.downcase
      thread.pluck(:from_address, :to_addresses, :cc_addresses).any? do |from, to, cc|
        ([ from ] + Array(to) + Array(cc)).compact_blank.map(&:downcase).include?(sender)
      end
    end

    def publish(inbox, address, parsed, message)
      event = TriggerEngine.publish(
        event_type: TriggerBinding::EMAIL_EVENT_TYPE, source: TriggerSupport::SOURCE,
        subject: TriggerSupport.subject(inbox.id, message.thread_key), project: inbox.project,
        dedup_key: "email:#{inbox.id}:#{message.message_id}",
        data: { "email" => event_data(inbox, address, parsed, message) }
      )
      run = event && TriggerDispatch.where(trigger_event_id: event.id).where.not(workflow_run_id: nil).order(:id).first&.workflow_run
      message.update!(trigger_event_id: event&.id, workflow_run_id: run&.id,
                      board_task_id: run&.board_task_id || message.board_task_id)
    end

    def event_data(inbox, address, parsed, message)
      {
        "inbox_id" => inbox.id, "inbox" => inbox.address, "tag" => EmailInbox.tag_of(address),
        "email_message_id" => message.id, "message_id" => message.message_id, "thread_key" => message.thread_key,
        "is_reply" => parsed.in_reply_to.present? || parsed.references.any?,
        "from" => { "address" => parsed.from_address, "name" => parsed.from_name, "domain" => parsed.from_domain },
        "to" => parsed.to_addresses, "cc" => parsed.cc_addresses, "subject" => parsed.subject,
        "received_at" => message.created_at.utc.iso8601, "authenticated" => message.authenticated,
        "has_attachments" => parsed.files.any?, "attachment_names" => parsed.files.map(&:filename),
        "attachments" => parsed.files.map { |file| { "name" => file.filename, "size" => file.bytesize, "content_type" => file.content_type } }
      }
    end
  end
end
