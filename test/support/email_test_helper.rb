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

  # A bounce report (RFC 3464) as SES forwards one to the address a reply came
  # from. recipients: { address => [action, diagnostic code] }.
  def bounce_report(to:, recipients:, in_reply_to: nil)
    blocks = recipients.map do |address, (action, code)|
      "Final-Recipient: rfc822;#{address}\nAction: #{action}\nStatus: 5.1.10\nDiagnostic-Code: #{code}\n"
    end
    <<~RAW.gsub("\n", "\r\n")
      Return-Path: <>
      From: MAILER-DAEMON@us-east-2.amazonses.com
      To: #{to}
      Subject: Undeliverable: Re: Review the deck
      Message-ID: <#{SecureRandom.hex(8)}@us-east-2.amazonses.com>#{"\nIn-Reply-To: <#{in_reply_to}>" if in_reply_to}
      Auto-Submitted: auto-replied
      MIME-Version: 1.0
      Content-Type: multipart/report; report-type=delivery-status; boundary="report"

      --report
      Content-Type: text/plain; charset=us-ascii

      Your message couldn't be delivered.

      --report
      Content-Type: message/delivery-status

      Reporting-MTA: dns;mx.example.org
      Arrival-Date: Fri, 4 Dec 2026 15:06:29 +0000

      #{blocks.join("\n")}
      --report
      Content-Type: text/rfc822-headers

      From: Deals <#{to}>
      Subject: Re: Review the deck

      --report--
    RAW
  end

  def receive_email(raw, recipients:, verdicts: PASSING, authserv_id: nil)
    EmailTriggers::Receiver.call(raw: raw, recipients: Array(recipients), verdicts: verdicts,
                                 raw_location: EmailTriggers::RawStore.store(raw), authserv_id: authserv_id)
  end
end
