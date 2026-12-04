# frozen_string_literal: true

module EmailTriggers
  # An inbound message, read once with the mail gem into what the receiver,
  # the guards and the run need (docs/design/email-triggers.md §5.3).
  class ParsedEmail
    Attachment = Struct.new(:filename, :content_type, :bytesize, :inline, :part, keyword_init: true) do
      def journal = { "filename" => filename, "content_type" => content_type, "size" => bytesize, "inline" => inline }
    end

    AUTOMATIC_PRECEDENCE = %w[bulk junk list].freeze
    # How SES words a refusal to send to an address on its suppression list.
    SES_SUPPRESSION_NOTICE = "is on the suppression list"

    attr_reader :mail

    def self.parse(raw)
      new(Mail.new(raw.to_s.b))
    end

    def initialize(mail)
      @mail = mail
    end

    def message_id
      @message_id ||= normalize_id(mail.message_id) || "generated-#{Digest::SHA256.hexdigest(mail.to_s)[0, 32]}"
    end

    def in_reply_to
      Array(mail.in_reply_to).filter_map { |id| normalize_id(id) }.first
    end

    def references
      Array(mail.references).filter_map { |id| normalize_id(id) }
    end

    def from_address
      sender&.address.to_s.downcase.presence
    end

    def from_name
      sender&.display_name.to_s.strip.presence
    end

    def from_domain
      from_address.to_s.split("@", 2).last
    end

    def to_addresses = addresses(:to)
    def cc_addresses = addresses(:cc)

    def subject
      mail.subject.to_s.scrub("").strip.presence
    end

    def text
      @text ||= begin
        part = mail.multipart? ? mail.text_part : (mail if mail.mime_type.to_s.start_with?("text/plain") || mail.mime_type.nil?)
        if part
          utf8(part.decoded)
        else
          html = mail.multipart? ? mail.html_part : (mail if mail.mime_type.to_s == "text/html")
          html ? Loofah.fragment(utf8(html.decoded)).to_text.strip : ""
        end
      end
    end

    def attachments
      @attachments ||= mail.attachments.map do |part|
        Attachment.new(filename: File.basename(part.filename.to_s.scrub("")).presence || "attachment",
                       content_type: part.mime_type, bytesize: part.body.decoded.bytesize,
                       inline: inline?(part), part: part)
      end
    end

    def files = attachments.reject(&:inline)

    # Auto-Submitted other than "no", Precedence bulk/junk/list, or a bounce (empty Return-Path).
    def automatic?
      auto = header("Auto-Submitted").to_s.strip.downcase
      return true if auto.present? && auto != "no"
      return true if AUTOMATIC_PRECEDENCE.include?(header("Precedence").to_s.strip.downcase)

      return_path = mail.header["Return-Path"]
      return_path.present? && return_path.value.to_s.strip.in?([ "<>", "" ])
    end

    def header(name)
      mail.header[name]&.value
    end

    # A bounce report (RFC 3464): each recipient it failed, in the same shape
    # as a reply's delivery report (DeliveryEvents#recipients). Empty for any
    # other email.
    def delivery_report
      @delivery_report ||= begin
        part = mail.all_parts.find { |candidate| candidate.mime_type == "message/delivery-status" }
        part ? failed_recipients(part.body.decoded) : {}
      end
    end

    private

    # The report is one block of fields about the message, then one per recipient.
    def failed_recipients(status)
      utf8(status).split(/\r?\n\s*\r?\n/).drop(1).each_with_object({}) do |block, failed|
        fields = Mail::Header.new(block)
        next unless fields["Action"]&.value.to_s.strip.casecmp?("failed")

        address = fields["Final-Recipient"]&.value.to_s.split(";", 2).last.to_s.strip.downcase
        next if address.blank?

        failed[address] = recipient_failure(fields)
      end
    rescue StandardError
      {}
    end

    def recipient_failure(fields)
      detail = DeliveryEvents.diagnostic(fields["Diagnostic-Code"]&.value) || fields["Status"]&.value.to_s.strip.presence
      if detail.to_s.include?(SES_SUPPRESSION_NOTICE)
        { "status" => "suppressed", "detail" => DeliveryEvents::SUPPRESSED_DETAIL }
      else
        { "status" => "bounced", "detail" => detail }.compact
      end
    end

    def sender
      @sender ||= Array(mail[:from]&.addrs).first
    rescue StandardError
      nil
    end

    def addresses(field)
      Array(mail[field]&.addrs).map { |addr| addr.address.to_s.downcase }.compact_blank.uniq
    rescue StandardError
      []
    end

    def inline?(part)
      part.inline? && part.content_id.present? && part.mime_type.to_s.start_with?("image/")
    end

    def normalize_id(id)
      id.to_s.strip.delete_prefix("<").delete_suffix(">").strip.presence
    end

    def utf8(text)
      text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("").strip
    end
  end
end
