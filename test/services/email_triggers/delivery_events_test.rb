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
                           message_id: "flow.#{SecureRandom.uuid}@in.flow.test")
  end

  def event(type, message, **extra)
    { "eventType" => type, "mail" => { "messageId" => "ses-#{message.id}",
                                       "commonHeaders" => { "messageId" => "<#{message.message_id}>" } } }.merge(extra)
  end

  test "a delivery and a permanent bounce are recorded; a transient one is not" do
    delivered = reply
    bounced = reply
    retried = reply

    EmailTriggers::DeliveryEvents.record(event("Delivery", delivered))
    EmailTriggers::DeliveryEvents.record(event("Bounce", bounced, "bounce" => { "bounceType" => "Permanent" }))
    EmailTriggers::DeliveryEvents.record(event("Bounce", retried, "bounce" => { "bounceType" => "Transient" }))

    assert_equal %w[delivered bounced sent], [ delivered, bounced, retried ].map { |m| m.reload.status }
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
    EmailTriggers::DeliveryEvents.record(event("Bounce", reply, "bounce" => { "bounceType" => "Permanent" }))
    assert_not @inbox.reload.replies_paused?, "one bounce in twenty is five percent, not above it"

    EmailTriggers::DeliveryEvents.record(event("Bounce", sent.first, "bounce" => { "bounceType" => "Permanent" }))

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
