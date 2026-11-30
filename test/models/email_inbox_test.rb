# frozen_string_literal: true

require "test_helper"

class EmailInboxTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    @user = create(:user, company: company)
    @project = create(:project, company: company, owner: @user)
  end

  test "an address is a readable prefix and ten random characters on the inbound domain" do
    inbox = create(:email_inbox, project: @project, address_prefix: "Deck Review: Q3!")

    assert_match(/\Adeck-review-q3-[a-z2-7]{10}@in\.flow\.test\z/, inbox.address)
    assert_equal "deck-review-q3", inbox.prefix
    assert_equal inbox, EmailInbox.find_by_address(inbox.address.sub("@", "+urgent@").upcase)
    assert_equal "urgent", EmailInbox.tag_of(inbox.address.sub("@", "+urgent@"))
    assert_nil EmailInbox.find_by_address(inbox.address.sub("in.flow.test", "elsewhere.test"))
  end

  test "changing the address keeps the prefix and retires the old one at once" do
    inbox = create(:email_inbox, project: @project, address_prefix: "intake")
    old = inbox.address

    inbox.rotate_address!

    assert_not_equal old, inbox.address
    assert_equal "intake", inbox.prefix
    assert_nil EmailInbox.find_by_address(old)
  end

  test "a sender list takes addresses and @domains, and must name someone" do
    inbox = build(:email_inbox, project: @project, sender_policy: "list", allowed_senders: [ " Ada@Example.com ", "@example.org" ])
    assert inbox.valid?, inbox.errors.full_messages.to_sentence
    assert_equal [ "ada@example.com", "@example.org" ], inbox.allowed_senders

    inbox.allowed_senders = [ "not an address" ]
    assert_not inbox.valid?
    inbox.allowed_senders = []
    assert_not inbox.valid?
  end

  test "who may write: anyone, project members, or the list — the last two only when authenticated" do
    sender = ->(address, authenticated) { EmailTriggers::Receiver::Sender.new(address: address, authenticated: authenticated) }
    inbox = create(:email_inbox, project: @project)
    assert inbox.accepts?(sender.call("eve@elsewhere.test", false))

    inbox.update!(sender_policy: "members")
    assert inbox.accepts?(sender.call(@user.email.upcase, true))
    assert_not inbox.accepts?(sender.call(@user.email, false))

    inbox.update!(sender_policy: "list", allowed_senders: [ "@example.org", "ada@example.com" ])
    assert inbox.accepts?(sender.call("bob@example.org", true))
    assert inbox.accepts?(sender.call("ada@example.com", true))
    assert_not inbox.accepts?(sender.call("bob@sub.example.org", true))
  end
end
