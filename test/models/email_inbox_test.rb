# frozen_string_literal: true

require "test_helper"

class EmailInboxTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    @user = create(:user, company: company)
    @project = create(:project, company: company, owner: @user)
  end

  test "an address is sixteen random characters on the inbound domain, different for every inbox" do
    inbox = create(:email_inbox, project: @project)

    assert_match(/\A[a-z2-7]{16}@in\.flow\.test\z/, inbox.address)
    assert_not_equal inbox.local_part, create(:email_inbox, project: @project).local_part
    assert_equal inbox, EmailInbox.find_by_address(inbox.address.sub("@", "+urgent@").upcase)
    assert_equal "urgent", EmailInbox.tag_of(inbox.address.sub("@", "+urgent@"))
    assert_nil EmailInbox.find_by_address(inbox.address.sub("in.flow.test", "elsewhere.test"))
  end

  test "changing the address retires the old one at once" do
    inbox = create(:email_inbox, project: @project)
    old = inbox.address

    inbox.rotate_address!

    assert_match(/\A[a-z2-7]{16}@/, inbox.address)
    assert_not_equal old, inbox.address
    assert_nil EmailInbox.find_by_address(old)
  end

  test "an address can start with a chosen name, which a change keeps, replaces or drops" do
    inbox = create(:email_inbox, project: @project, address_name: " Deck-Review ")
    assert_match(/\Adeck-review-[a-z2-7]{10}@in\.flow\.test\z/, inbox.address)
    assert_equal inbox, EmailInbox.find_by_address(inbox.address)

    inbox = EmailInbox.find(inbox.id)
    old = inbox.address
    inbox.rotate_address!
    assert_match(/\Adeck-review-[a-z2-7]{10}@/, inbox.address)
    assert_not_equal old, inbox.address

    inbox.rotate_address!(name: "deals")
    assert_match(/\Adeals-[a-z2-7]{10}@/, inbox.address)
    inbox.rotate_address!(name: "")
    assert_match(/\A[a-z2-7]{16}@/, inbox.address)
    assert_nil EmailInbox.find(inbox.id).address_name
  end

  test "two inboxes can have the same name" do
    first, second = create_list(:email_inbox, 2, project: @project, address_name: "deals")

    assert_not_equal first.address, second.address
  end

  test "a name an address can't hold is refused" do
    [ "deck review", "deck--review", "-deck", "deck+a", "a@b", "дек", "a" * 41 ].each do |name|
      assert_not build(:email_inbox, project: @project, address_name: name).valid?, name
    end
    assert build(:email_inbox, project: @project, address_name: "a" * 40).valid?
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
