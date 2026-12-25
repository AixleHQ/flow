# frozen_string_literal: true

module EmailTriggers
  # Whether an email's From address is a fact or a claim
  # (docs/design/email-triggers.md §5.4). DMARC PASS is enough. A domain with no
  # DMARC record (GRAY) still counts when the receiving MTA's own
  # Authentication-Results shows a passing DKIM signature of the From domain;
  # only the topmost such header is the MTA's, anything below it came with the mail.
  class Authentication
    PASS = "PASS"
    FAIL = "FAIL"
    SES_AUTHSERV_ID = "amazonses.com"

    # A value may be part quoted and part not: `"a@b"@example.com` is one address.
    PROPERTY = /([a-z0-9.-]+)\s*=\s*((?:"(?:\\.|[^"\\])*"|[^\s"])+)/i

    Result = Struct.new(:mechanism, :result, :properties, keyword_init: true)

    def initialize(mail:, verdicts:, authserv_id:)
      @mail = mail
      @verdicts = verdicts.to_h.transform_keys(&:to_s).transform_values { |value| value.to_s.upcase }
      @authserv_id = authserv_id.to_s.downcase.presence
    end

    def verdicts
      header = trusted_results
      return @verdicts unless header

      derived = header.to_h { |result| [ result.mechanism, result.result.upcase ] }.slice("spf", "dkim", "dmarc")
      derived.merge(@verdicts)
    end

    def authenticated?(from_domain)
      return false if from_domain.blank?
      return true if verdicts["dmarc"] == PASS
      return false if verdicts["dmarc"] == FAIL

      Array(trusted_results).any? do |result|
        result.mechanism == "dkim" && result.result.casecmp?("pass") && aligned?(signing_domain(result), from_domain)
      end
    end

    private

    def trusted_results
      return nil if @authserv_id.nil?

      @trusted_results ||= begin
        header = Array(@mail.header.fields).select { |field| field.name.to_s.casecmp?("Authentication-Results") }
                                           .map { |field| field.value.to_s }
                                           .find { |value| authserv_id_of(value) == @authserv_id }
        header && parse(header)
      end
    end

    def authserv_id_of(value)
      clauses(value).first.to_s.strip.split(/\s+/).first.to_s.downcase
    end

    def parse(value)
      clauses(value).drop(1).filter_map do |clause|
        match = clause.strip.match(/\A([a-z0-9-]+)\s*=\s*([a-z]+)(.*)\z/im)
        next unless match

        Result.new(mechanism: match[1].downcase, result: match[2].downcase, properties: properties_of(match[3]))
      end
    end

    # None when some of the text is not a property: a value read only in part could
    # name a domain the MTA did not.
    def properties_of(text)
      return {} if text.gsub(PROPERTY, "").present?

      text.scan(PROPERTY).to_h { |key, value| [ key.downcase, value ] }
    end

    # The header's clauses, without its comments. A ";" inside a quoted string or
    # a comment is text, not the end of a clause (RFC 8601 section 2.2): the MTA
    # copies the envelope sender into the header, and a sender may be a quoted
    # string that spells out a result of its own. Comments nest.
    def clauses(value)
      clauses = [ +"" ]
      depth = 0
      quoted = false
      scanner = StringScanner.new(value)
      until scanner.eos?
        if (quoted || depth.positive?) && scanner.scan(/\\./m)
          clauses.last << scanner.matched if quoted
          next
        end

        char = scanner.getch
        if quoted
          quoted = false if char == '"'
          clauses.last << char
        elsif depth.positive?
          depth += { "(" => 1, ")" => -1 }.fetch(char, 0)
        elsif char == "("
          depth = 1
          clauses.last << " "
        elsif char == ";"
          clauses << +""
        else
          quoted = true if char == '"'
          clauses.last << char
        end
      end
      clauses
    end

    # The signer writes the local part of header.i, and a quoted one may hold an "@":
    # only what follows the last "@" outside the quotes is the domain.
    def signing_domain(result)
      domain = result.properties["header.d"].presence&.delete('"')
      domain ||= result.properties["header.i"].to_s.gsub(/"(?:\\.|[^"\\])*"/, "").split("@").last
      domain.to_s.downcase
    end

    def aligned?(signing, from_domain)
      signing.present? && (from_domain == signing || from_domain.end_with?(".#{signing}"))
    end
  end
end
