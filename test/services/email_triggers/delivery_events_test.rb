# frozen_string_literal: true

require "test_helper"

# What SES reports about a reply, and the breakers that stop replies before
# SES's own review would.
class EmailTriggers::DeliveryEventsTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    @project = create(:project, company: company, owner: create(:user, company: company))
    @inbox = create(:email_inbox, project: @project)
  end

  def reply(status: "sent", created_at: Time.current)
    create(:email_message, email_inbox: @inbox, direction: "out", status: status, created_at: created_at,
                           message_id: EmailTriggers::ReplySender.message_id(SecureRandom.uuid))
  end

  # As SES publishes it: the Message-ID it reports is the one it gave the mail.
  def event(type, message, **extra)
    token = message.message_id[/\Aflow\.(.+)@/, 1]
    { "eventType" => type,
      "mail" => { "messageId" => "ses-#{message.id}",
                  "commonHeaders" => { "messageId" => "ses-#{message.id}" },
                  "tags" => { "ses:configuration-set" => [ "replies" ], EmailTriggers::DeliveryEvents::TAG => [ token ] } } }
      .merge(extra)
  end

  def bounce(recipients, sub_type: "General")
    { "bounce" => { "bounceType" => "Permanent", "bounceSubType" => sub_type, "bouncedRecipients" => recipients } }
  end

  test "a delivery and a permanent bounce are recorded; a transient one is not" do
    delivered = reply
    bounced = reply
    retried = reply

    EmailTriggers::DeliveryEvents.record(event("Delivery", delivered))
    EmailTriggers::DeliveryEvents.record(event("Bounce", bounced, **bounce([])))
    EmailTriggers::DeliveryEvents.record(event("Bounce", retried, "bounce" => { "bounceType" => "Transient" }))

    assert_equal %w[delivered bounced sent], [ delivered, bounced, retried ].map { |m| m.reload.status }
  end

  test "a reply is found by its tag, and an event without one matches nothing" do
    sent = reply
    untagged = event("Delivery", sent)
    untagged["mail"].delete("tags")

    EmailTriggers::DeliveryEvents.record(untagged)
    assert_equal "sent", sent.reload.status

    EmailTriggers::DeliveryEvents.record(event("Delivery", sent))
    assert_equal [ "delivered", "ses-#{sent.id}" ], sent.reload.values_at(:status, :ses_message_id)
  end

  test "each recipient keeps the worst that happened to it, with the receiving server's reason" do
    sent = reply

    EmailTriggers::DeliveryEvents.record(event("Delivery", sent, "delivery" => { "recipients" => %w[ada@example.com cy@example.org] }))
    EmailTriggers::DeliveryEvents.record(event("Bounce", sent, **bounce([ {
      "emailAddress" => "Cy@example.org", "action" => "failed", "status" => "5.1.10",
      "diagnosticCode" => "smtp; 550 5.1.10 RESOLVER.ADR.RecipientNotFound; Recipient cy@example.org not found"
    } ])))
    EmailTriggers::DeliveryEvents.record(event("Delivery", sent, "delivery" => { "recipients" => [ "cy@example.org" ] }))

    assert_equal "bounced", sent.reload.status
    assert_equal({ "ada@example.com" => { "status" => "delivered" },
                   "cy@example.org" => { "status" => "bounced",
                                         "detail" => "550 5.1.10 RESOLVER.ADR.RecipientNotFound; Recipient cy@example.org not found" } },
                 sent.delivery_report)
  end

  test "an address SES suppresses is reported on the reply and counts toward no breaker" do
    Array.new(19) { reply(status: "delivered") }
    sent = reply

    EmailTriggers::DeliveryEvents.record(event("Bounce", sent, **bounce([ { "emailAddress" => "cy@example.org" } ],
                                                                        sub_type: "OnAccountSuppressionList")))

    assert_equal "sent", sent.reload.status
    assert_equal({ "cy@example.org" => { "status" => "suppressed", "detail" => EmailTriggers::DeliveryEvents::SUPPRESSED_DETAIL } },
                 sent.delivery_report)
    assert_not @inbox.reload.replies_paused?
  end

  test "two complaints pause the address's replies" do
    first = reply
    second = reply

    EmailTriggers::DeliveryEvents.record(event("Complaint", first))
    assert_not @inbox.reload.replies_paused?
    EmailTriggers::DeliveryEvents.record(event("Complaint", second))

    assert_equal "complaints", @inbox.reload.replies_paused_reason
  end

  test "bounces above five percent of twenty or more replies pause the address" do
    sent = Array.new(19) { reply(status: "delivered") }
    EmailTriggers::DeliveryEvents.record(event("Bounce", reply, **bounce([])))
    assert_not @inbox.reload.replies_paused?, "one bounce in twenty is five percent, not above it"

    EmailTriggers::DeliveryEvents.record(event("Bounce", sent.first, **bounce([])))

    assert_equal "bounces", @inbox.reload.replies_paused_reason
  end

  test "the deployment's breaker opens on its own rates over the last day" do
    Array.new(EmailTriggers::ReplySender::DEPLOYMENT_MIN_SENT - 2) { reply(status: "delivered") }
    2.times { reply(status: "bounced") }
    assert EmailTriggers::ReplySender.deployment_breaker_open?

    travel 25.hours do
      assert_not EmailTriggers::ReplySender.deployment_breaker_open?
    end
  end
end
