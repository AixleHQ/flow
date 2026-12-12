# frozen_string_literal: true

require "test_helper"

class Feedback::PayingCompanyAnnouncementTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    freeze_time
    @slack = stub_slack_client!
    @company = create(:company, name: "Acme <!channel>", email_domain: "acme-robotics.example",
                                stripe_customer_id: "cus_acme", created_at: 12.days.ago)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)
    @payer = create(:user, name: "Jane Doe", email: "jane@acme-robotics.example")
  end

  def configure(channel: "C0FEEDBACK")
    Settings.stubs(:feedback).returns(Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: channel))
  end

  def announce(**options)
    Feedback::PayingCompanyAnnouncement.later(@company, **{ by: @payer }.merge(options))
    perform_enqueued_jobs
  end

  test "posts who paid, how, and how long the company has been with us" do
    configure

    announce(billing_email: "finance@acme-robotics.example")

    assert_equal <<~TEXT.chomp, @slack.posted_messages.sole[:text]
      *💳 New paying customer: Acme &lt;!channel&gt;*
      *Payer:* Card (Stripe)
      *Tenant ID:* #{@company.id}
      *Domain:* acme-robotics.example
      *Paid by:* Jane Doe (jane@acme-robotics.example)
      *Billing email:* finance@acme-robotics.example
      *Workers:* 4
      *Tenant since:* #{12.days.ago.utc.strftime('%Y-%m-%d')} (12 days ago)
    TEXT
  end

  test "the billing email is left out when it is the payer's own" do
    configure

    announce(billing_email: "jane@acme-robotics.example")

    assert_not_includes @slack.posted_messages.sole[:text], "Billing email"
  end

  test "a Marketplace subscription says AWS pays" do
    configure
    @company.update!(stripe_customer_id: nil, billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE)

    announce

    assert_includes @slack.posted_messages.sole[:text], "*Payer:* AWS Marketplace\n"
  end

  test "posts nothing where the feedback channel is not configured" do
    configure(channel: "")

    announce

    assert_no_enqueued_jobs
  end
end
