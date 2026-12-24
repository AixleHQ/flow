# frozen_string_literal: true

require "test_helper"

# When the From address is a fact: DMARC PASS, or for a domain with no DMARC
# record a passing DKIM signature of that domain in the MTA's own header.
class EmailTriggers::AuthenticationTest < ActiveSupport::TestCase
  def mail(results)
    raw = +""
    Array(results).each { |value| raw << "Authentication-Results: #{value}\r\n" }
    raw << "From: ada@example.com\r\nSubject: hi\r\n\r\nbody"
    Mail.new(raw)
  end

  def authenticated?(results, verdicts: {}, authserv_id: "amazonses.com", from_domain: "example.com")
    EmailTriggers::Authentication.new(mail: mail(results), verdicts: verdicts, authserv_id: authserv_id)
                                 .authenticated?(from_domain)
  end

  test "a DMARC pass is enough" do
    assert authenticated?([], verdicts: { dmarc: "pass" })
  end

  test "with no DMARC record, a passing DKIM signature of the From domain or its parent counts" do
    header = "amazonses.com; spf=pass (spfCheck: ok) smtp.mailfrom=ada@example.com; dkim=pass header.i=@example.com; dmarc=none"

    assert authenticated?(header)
    assert authenticated?(header, from_domain: "mail.example.com")
  end

  test "another domain's passing signature does not vouch for this one" do
    header = "amazonses.com; dkim=pass header.i=@attacker.test; dkim=fail header.i=@example.com; dmarc=none"

    assert_not authenticated?(header)
  end

  # The MTA copies the envelope sender into its header, and a sender's local part may
  # be a quoted string holding anything.
  test "a result spelled inside a quoted sender or a comment is text, not a result" do
    quoted = 'amazonses.com; spf=pass smtp.mailfrom="x; dkim=pass header.d=example.com; y"@attacker.test; dkim=none; dmarc=none'
    escaped = 'amazonses.com; spf=pass smtp.mailfrom="x\"; dkim=pass header.d=example.com; \"y"@attacker.test; dmarc=none'
    comment = "amazonses.com; spf=pass (sender is (really; dkim=pass header.d=example.com) fine) smtp.mailfrom=x@attacker.test; dmarc=none"

    assert_not authenticated?(quoted)
    assert_not authenticated?(escaped)
    assert_not authenticated?(comment)
  end

  # The signer chooses the local part of its DKIM identity, which may be quoted too.
  test "an address inside the quoted local part of a DKIM identity is not the signing domain" do
    assert_not authenticated?('amazonses.com; dkim=pass header.i="ada@example.com"@attacker.test; dmarc=none')
    assert_not authenticated?('amazonses.com; dkim=pass header.i="ada@example.com" @attacker.test; dmarc=none')
    assert_not authenticated?("amazonses.com; dkim=pass header.i=ada@example.com @attacker.test; dmarc=none")
    assert_not authenticated?('amazonses.com; dkim=pass header.i="x header.d=example.com"@attacker.test; dmarc=none')
    assert authenticated?('amazonses.com; dkim=pass header.i="ada@attacker.test"@example.com; dmarc=none')
  end

  test "a signature with the properties other mail servers add still counts" do
    header = "amazonses.com; dkim=pass (2048-bit key; unprotected) header.d=example.com header.i=@example.com " \
             'header.a=rsa-sha256 header.s=sel1 header.b="Ab+/c="; dmarc=none'

    assert authenticated?(header)
  end

  test "a DMARC fail is not outweighed by a passing signature" do
    header = "amazonses.com; dkim=pass header.d=example.com; dmarc=fail"

    assert_not authenticated?(header)
    assert_not authenticated?("amazonses.com; dkim=pass header.d=example.com", verdicts: { dmarc: "FAIL" })
  end

  # The MTA puts its header on top; one further down came with the mail.
  test "only the topmost header of the trusted MTA counts" do
    real = "amazonses.com; dkim=none; dmarc=none"
    planted = "amazonses.com; dkim=pass header.d=example.com; dmarc=pass"

    assert_not authenticated?([ real, planted ])
  end

  test "a header from another MTA, or no trusted MTA at all, vouches for nothing" do
    header = "mx.attacker.test; dkim=pass header.d=example.com; dmarc=pass"

    assert_not authenticated?(header)
    assert_not authenticated?("amazonses.com; dkim=pass header.d=example.com", authserv_id: nil)
  end

  test "the trusted header's results fill in verdicts the ingress did not give" do
    auth = EmailTriggers::Authentication.new(mail: mail("mx.flow.test; spf=pass; dkim=pass header.d=example.com; dmarc=pass"),
                                             verdicts: { spam: "PASS" }, authserv_id: "mx.flow.test")

    assert_equal({ "spf" => "PASS", "dkim" => "PASS", "dmarc" => "PASS", "spam" => "PASS" }, auth.verdicts)
    assert auth.authenticated?("example.com")
  end
end
