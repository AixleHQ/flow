# frozen_string_literal: true

require "test_helper"

class Feedback::WorkersChangeAnnouncementTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @slack = stub_slack_client!
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    Settings.stubs(:feedback).returns(Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK"))
    @company = paying(name: "Acme <!channel>", workers: 5, stripe_customer_id: "cus_acme")
    @owner = create(:user, name: "Jane Doe", email: "jane@acme.example")
  end

  def paying(workers:, **attributes)
    create(:company, **attributes).tap { |company| SessionConcurrencyLimit.set!(scope: company, max_sessions: workers) }
  end

  def announce(company = @company, from: 3, to: 5, by: @owner, as: nil)
    Feedback::WorkersChangeAnnouncement.later(company, from: from, to: to, by: by, as: as)
    perform_enqueued_jobs
  end

  test "posts the change, who made it, and what every paying company runs now" do
    paying(workers: 10, billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE)
    paying(workers: 1, billing_state: "trialing")
    paying(workers: 2, managed_by_aixle: true)
    paying(workers: 9)

    announce

    assert_equal <<~TEXT.chomp, @slack.posted_messages.sole[:text]
      *👷 Workers changed: Acme &lt;!channel&gt;*
      *Workers:* 3 → 5
      *Changed by:* Jane Doe (jane@acme.example)
      *Payer:* Card (Stripe)
      *Tenant ID:* #{@company.id}
      *All paying workers:* 15 across 2 companies
    TEXT
  end

  test "an operator impersonating a member is named with them" do
    operator = create(:user, :super_admin, name: "Olga Ops", email: "olga@ops.example")

    announce(by: operator, as: @owner)

    assert_includes @slack.posted_messages.sole[:text],
                    "*Changed by:* Olga Ops (olga@ops.example), as Jane Doe (jane@acme.example)\n"
  end

  test "a company that pays nobody is not posted" do
    trial = paying(workers: 1, billing_state: "trialing")
    managed = paying(workers: 2, managed_by_aixle: true)
    never_charged = paying(workers: 4)

    [ trial, managed, never_charged ].each { |company| announce(company) }

    assert_empty @slack.posted_messages
  end

  test "an unchanged number is not posted" do
    announce(from: 5, to: 5)

    assert_empty @slack.posted_messages
  end

  test "nothing is posted outside the hosted product" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))

    announce

    assert_empty @slack.posted_messages
  end

  test "posts nothing and reads nothing where the feedback channel is not configured" do
    Settings.stubs(:feedback).returns(Hashie::Mash.new(slack_bot_token: "", slack_channel_id: ""))

    assert_no_queries_match(/session_concurrency_limits/) { announce }
    assert_no_enqueued_jobs
  end
end
