# frozen_string_literal: true

# Builds the messages an email trigger receives and feeds them through the
# receiver the way the ingresses do (docs/design/email-triggers.md §5).
module EmailTestHelper
  PASSING = { "dmarc" => "PASS", "spam" => "PASS", "virus" => "PASS" }.freeze

  def raw_email(to:, from: "Ada Lovelace <ada@example.com>", subject: "Review the deck", body: "Please review it.",
                message_id: "#{SecureRandom.hex(6)}@example.com", in_reply_to: nil, references: nil, headers: {},
                files: {})
    mail = Mail.new
    mail.from = from
    mail.to = to
    mail.subject = subject
    mail.message_id = "<#{message_id}>"
    mail.in_reply_to = "<#{in_reply_to}>" if in_reply_to
    mail.references = Array(references).map { |id| "<#{id}>" }.join(" ") if references
    headers.each { |name, value| mail[name] = value }
    if files.any?
      mail.text_part = Mail::Part.new(body: body)
      files.each { |name, content| mail.add_file(filename: name, content: content) }
    else
      mail.body = body
    end
    mail.to_s
  end

  def receive_email(raw, recipients:, verdicts: PASSING, authserv_id: nil)
    EmailTriggers::Receiver.call(raw: raw, recipients: Array(recipients), verdicts: verdicts,
                                 raw_location: EmailTriggers::RawStore.store(raw), authserv_id: authserv_id)
  end
end
