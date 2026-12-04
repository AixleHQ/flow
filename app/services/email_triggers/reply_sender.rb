# frozen_string_literal: true

module EmailTriggers
  # Sends one message in an email thread from the inbox's address, within the
  # rules of docs/design/email-triggers.md §8.1: only to the thread's people,
  # only when the email it answers came from an authenticated sender, within
  # the per-run, per-recipient and per-inbox limits, and not while a breaker is open.
  class ReplySender
    class Refused < StandardError; end

    PER_RUN = 5
    PER_RECIPIENT_HOURLY = 10
    PER_INBOX_DAILY = 500

    DEPLOYMENT_WINDOW = 24.hours
    DEPLOYMENT_MIN_SENT = 50
    DEPLOYMENT_BOUNCE_RATE = 0.03
    DEPLOYMENT_COMPLAINT_RATE = 0.0008

    def self.call(...) = new(...).call

    # SES replaces the Message-ID; the token is what its events carry back (DeliveryEvents::TAG).
    def self.message_id(token) = "flow.#{token}@#{Config.domain}"

    def self.deployment_breaker_open?
      sent = EmailMessage.outbound.where(created_at: DEPLOYMENT_WINDOW.ago..)
      total = sent.count
      return false if total < DEPLOYMENT_MIN_SENT

      sent.where(status: "bounced").count > total * DEPLOYMENT_BOUNCE_RATE ||
        sent.where(status: "complained").count > total * DEPLOYMENT_COMPLAINT_RATE
    end

    # replying_to: the inbound EmailMessage being answered. files: [{filename:, content:}].
    def initialize(replying_to:, text:, files: [], reply_all: false, workflow_run: nil)
      @replying_to = replying_to
      @inbox = replying_to.email_inbox
      @text = text.to_s
      @files = files
      @reply_all = reply_all
      @workflow_run = workflow_run
    end

    def call
      refuse_unless_allowed!
      token = SecureRandom.uuid
      message_id = self.class.message_id(token)
      EmailReplyMailer.reply(
        from: from_header, to: [ @replying_to.from_address ], cc: cc, subject: subject, text: @text,
        message_id: message_id, in_reply_to: @replying_to.message_id, references: references, tag: token, files: @files
      ).deliver_now
      record(message_id)
    end

    private

    def refuse_unless_allowed!
      refuse!("The email being answered came from a sender that is not authenticated (no DMARC or aligned DKIM pass), " \
              "so its address may be forged. No reply is sent.") unless @replying_to.authenticated
      refuse!("Replies from this address are paused: too many bounced or were reported as spam.") if @inbox.replies_paused?
      refuse!("Email replies are paused on this deployment: too many bounced or were reported as spam.") if self.class.deployment_breaker_open?
      refuse!("This run has already sent #{PER_RUN} emails.") if @workflow_run && sent.where(workflow_run: @workflow_run).count >= PER_RUN
      refuse!("This address has sent #{PER_INBOX_DAILY} emails today.") if sent.where(created_at: 1.day.ago..).count >= PER_INBOX_DAILY

      busy = recipients.find do |address|
        sent.where(created_at: 1.hour.ago..).where("to_addresses @> ?::jsonb OR cc_addresses @> ?::jsonb",
                                                  [ address ].to_json, [ address ].to_json).count >= PER_RECIPIENT_HOURLY
      end
      refuse!("#{busy} has had #{PER_RECIPIENT_HOURLY} emails from this address in the last hour.") if busy
    end

    def refuse!(message) = raise(Refused, message)

    def sent
      @inbox.email_messages.outbound
    end

    def recipients
      [ @replying_to.from_address ] + cc
    end

    def cc
      return [] unless @reply_all

      (Array(@replying_to.to_addresses) + Array(@replying_to.cc_addresses))
        .map(&:downcase).reject { |address| flow_address?(address) || address == @replying_to.from_address }.uniq
    end

    def flow_address?(address)
      address.end_with?("@#{Config.domain}")
    end

    def from_header
      name = @inbox.sender_name.presence || @inbox.project.name
      Mail::Address.new(@inbox.address).tap { |address| address.display_name = name.to_s.delete("\r\n") }.format
    end

    def subject
      original = @replying_to.subject.to_s
      original.match?(/\A\s*re:/i) ? original : "Re: #{original}".strip
    end

    def references
      [ @replying_to.thread_key, @replying_to.message_id ].compact_blank.uniq
    end

    def record(message_id)
      @inbox.email_messages.create!(
        direction: "out", message_id: message_id, thread_key: @replying_to.thread_key,
        in_reply_to: @replying_to.message_id, from_address: @inbox.address, from_name: @inbox.sender_name,
        to_addresses: [ @replying_to.from_address ], cc_addresses: cc, subject: subject, text: @text,
        authenticated: true, status: "sent", workflow_run: @workflow_run,
        board_task_id: @workflow_run&.board_task_id || @replying_to.board_task_id,
        attachments: @files.map { |file| { "filename" => file[:filename], "size" => file[:content].to_s.bytesize } }
      )
    end
  end
end
