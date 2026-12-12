# frozen_string_literal: true

require "test_helper"

# The signature is the whole of the authentication here: the URL appears in
# Stripe's dashboard and in delivery logs, so it grants nothing on its own. These
# sign real bodies and let the real adapter verify them — the one path that must
# not be faked.
class Webhooks::StripeTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper
  include ActiveJob::TestHelper

  SECRET = "whsec_test_secret"

  setup do
    Settings.stubs(:stripe).returns(
      Hashie::Mash.new(secret_key: "sk_test", price_id: "price_test", webhook_secret: SECRET)
    )
    @company = create(:company, :trialing, stripe_customer_id: "cus_acme")
  end

  def deliver(type, object, secret: SECRET, signed: true, created: nil)
    event = { id: "evt_#{SecureRandom.hex(4)}", type: type, data: { object: object } }
    event[:created] = created.to_i if created
    payload = event.to_json
    headers = {}
    headers["Stripe-Signature"] = signature_for(payload, secret) if signed
    post stripe_webhook_path, params: payload, headers: headers.merge("CONTENT_TYPE" => "application/json")
  end

  def signature_for(payload, secret, timestamp: Time.current.to_i)
    digest = OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp}.#{payload}")
    "t=#{timestamp},v1=#{digest}"
  end

  # Shaped as the API version our endpoints run on: the period is on the item.
  def subscription_object(id: "sub_1", status: "active", period_start: 10.days.ago, period_end: 20.days.from_now,
                          **over)
    { object: "subscription", id: id, customer: "cus_acme", status: status,
      cancel_at_period_end: false, cancel_at: nil,
      items: { object: "list", data: [ { object: "subscription_item", current_period_start: period_start.to_i,
                                         current_period_end: period_end.to_i } ] } }.merge(over)
  end

  # Since API 2025-03-31 an invoice names its subscription under `parent`.
  def invoice_object(subscription: "sub_1", **over)
    { object: "invoice", id: "in_1", customer: "cus_acme", status: "open",
      hosted_invoice_url: "https://invoice.stripe.test/i/in_1",
      parent: { type: "subscription_details", subscription_details: { subscription: subscription } } }.merge(over)
  end

  def checkout_object(**over)
    { object: "checkout.session", customer: "cus_acme", subscription: "sub_1",
      metadata: { company_id: @company.id.to_s } }.merge(over)
  end

  # ── The signature ─────────────────────────────────────────────────────────

  test "an unsigned body changes nothing" do
    deliver("checkout.session.completed", checkout_object, signed: false)

    assert_response :bad_request
    assert @company.reload.billing_trialing?
  end

  test "a body signed with somebody else's secret changes nothing" do
    deliver("checkout.session.completed", checkout_object, secret: "whsec_not_ours")

    assert_response :bad_request
    assert @company.reload.billing_trialing?
  end

  # ── What the events do ────────────────────────────────────────────────────

  test "a completed checkout is reported to whoever signed the company up" do
    enable_analytics!
    owner = create(:user, company: @company, membership_role: "admin")
    @company.update!(created_by: owner)

    deliver("checkout.session.completed", checkout_object)

    event = analytics_events.find { |queued| queued["event"] == "subscription_activated" }
    assert_equal owner.id.to_s, event["distinct_id"]
    assert_equal "integration", event["properties"]["via"]
    assert_not event["properties"].key?("actor_user_id")
  end

  test "a completed checkout names the person who opened it as the actor" do
    enable_analytics!
    owner = create(:user, company: @company, membership_role: "admin")
    payer = create(:user, company: @company, membership_role: "admin")
    @company.update!(created_by: owner)

    deliver("checkout.session.completed",
            checkout_object(metadata: { company_id: @company.id.to_s, user_id: payer.id.to_s }))

    event = analytics_events.find { |queued| queued["event"] == "subscription_activated" }
    assert_equal owner.id.to_s, event["distinct_id"]
    assert_equal payer.id, event["properties"]["actor_user_id"]
  end

  test "a completed checkout reports nothing for a company with analytics off" do
    enable_analytics!
    @company.update!(created_by: create(:user, company: @company, membership_role: "admin"), analytics_enabled: false)

    deliver("checkout.session.completed", checkout_object)

    assert_empty analytics_events
  end

  test "a completed checkout is what makes a company paying" do
    deliver("checkout.session.completed", checkout_object)

    assert_response :ok
    assert @company.reload.billing_active?
    assert_equal "sub_1", @company.stripe_subscription_id
  end

  test "a completed checkout tells the feedback channel who opened it and the email typed on Stripe's page" do
    slack = stub_slack_client!
    Settings.stubs(:feedback).returns(Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK"))
    payer = create(:user, name: "Jane Doe", email: "jane@acme.example")

    perform_enqueued_jobs do
      deliver("checkout.session.completed",
              checkout_object(metadata: { company_id: @company.id.to_s, user_id: payer.id.to_s },
                              customer_details: { email: "finance@acme.example" }))
    end

    text = slack.posted_messages.sole[:text]
    assert_includes text, "*💳 New paying customer: #{@company.name}*"
    assert_includes text, "*Paid by:* Jane Doe (jane@acme.example)"
    assert_includes text, "*Billing email:* finance@acme.example"
  end

  # The narrow race the guards in front of Checkout leave open: a card entered
  # while no licence was bound, and a Marketplace subscription applied before
  # Stripe said the card had gone through. Adopting it would leave a live
  # subscription on each side, one of them with nobody to cancel it.
  test "a card that arrives for a workspace AWS now bills is cancelled, not adopted" do
    create(:marketplace_license, :active, company: @company)
    @company.update!(billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE)
    # A real client with one method replaced: the controller verifies the
    # webhook signature through this same object, so a bare mock would refuse
    # the request before reaching what is being tested.
    client = Billing::StripeClient.new
    client.expects(:cancel_subscription).with(subscription_id: "sub_1", reason: nil, comment: nil)
    Billing::StripeClient.stubs(:new).returns(client)

    deliver("checkout.session.completed", checkout_object)

    assert_response :ok
    assert_nil @company.reload.stripe_subscription_id, "it is not the company's subscription"
    assert_equal Company::BILLING_PROVIDER_AWS_MARKETPLACE, @company.billing_provider
  end

  # The card a workspace left behind goes on reporting. Its subscription is
  # cancelled and its last invoice is collected, and both arrive as events about
  # a company that is now AWS's -- where `stripe_subscription_id` is nil, which
  # #current_subscription? reads as "any subscription is the current one".
  # Nothing Stripe says about a subscription AWS replaced may stop the
  # workspace AWS is being paid for.
  # `accept!` clears `stripe_subscription_id`, which #current_subscription?
  # reads as "any subscription is the current one" -- so every one of these
  # events reaches the company unless something else turns it away.
  def handed_over_to_aws
    create(:marketplace_license, :active, company: @company)
    @company.update!(billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE,
                     billing_state: "active", billing_block_reason: nil,
                     stripe_subscription_id: nil)
  end

  test "the end of the subscription a Marketplace workspace left does not stop it" do
    handed_over_to_aws

    deliver("customer.subscription.deleted", subscription_object(status: "canceled", ended_at: Time.current.to_i))

    assert_response :ok
    assert @company.reload.billing_active?, "stopped by the end of a subscription it had already left"
  end

  # The debt is real and Stripe collects it; it simply buys nothing here. It is
  # not recorded on the company either -- `billing_unpaid_invoice_url` is
  # cleared on every save of a company that is not blocked, so an active
  # workspace cannot hold one -- and the handover already wrote the invoice onto
  # a BillingCancellation.
  test "a declined final invoice from the card it left does not stop it" do
    handed_over_to_aws

    deliver("invoice.payment_failed", invoice_object)

    assert_response :ok
    @company.reload
    assert @company.billing_active?, "stopped by an invoice for capacity AWS no longer bills"
    assert_equal "aws_marketplace", @company.billing_provider
  end

  test "a past_due subscription does not stop a Marketplace workspace either" do
    handed_over_to_aws

    deliver("customer.subscription.updated", subscription_object(status: "past_due"))

    assert_response :ok
    assert @company.reload.billing_active?
  end

  # The guards above read the licence, and the licence ends. What outlives it
  # is the handover's record of the subscription it stopped: a late event
  # about that subscription is about a card the workspace left, however long
  # ago the Marketplace subscription that replaced it has itself ended.
  def card_left_behind(subscription_id: "sub_old")
    create(:marketplace_license, :ended, company: @company)
    create(:billing_cancellation, company: @company, settlement_state: "failed", stripe_subscription_id: subscription_id)
    @company.update!(billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE,
                     billing_state: "active", billing_block_reason: nil, stripe_subscription_id: nil)
  end

  test "a late failed invoice for the card a handover stopped does not stop the workspace, even once AWS has finished" do
    card_left_behind

    deliver("invoice.payment_failed", invoice_object(subscription: "sub_old"))
    deliver("customer.subscription.deleted", subscription_object(id: "sub_old", status: "canceled"))

    assert_response :ok
    assert @company.reload.billing_active?
  end

  # The settlement job gave up before Stripe answered, so the card is still
  # running. Adopting it would make the card the payer again behind the
  # workspace's back; it is stopped instead, as the handover meant to.
  test "the card a handover failed to stop is stopped when Stripe next mentions it, not adopted" do
    card_left_behind
    client = Billing::StripeClient.new
    client.expects(:cancel_subscription).with(subscription_id: "sub_old", reason: nil, comment: nil)
    Billing::StripeClient.stubs(:new).returns(client)

    deliver("customer.subscription.updated", subscription_object(id: "sub_old", status: "active"))

    assert_response :ok
    @company.reload
    assert_nil @company.stripe_subscription_id
    assert_equal Company::BILLING_PROVIDER_AWS_MARKETPLACE, @company.billing_provider
  end

  # Leaving AWS Marketplace keeps the Stripe customer -- Checkout reuses it --
  # so the id never changes and the callback that watches it never fires. The
  # payer has to move here instead, or the workspace falls between the two
  # meters: Stripe skips it for being AWS's, AWS skips it for having no live
  # licence, and nobody bills a workspace that is running.
  test "a card taken out after a Marketplace subscription ended makes Stripe the payer" do
    create(:marketplace_license, :ended, company: @company)
    @company.update!(billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE)

    deliver("checkout.session.completed", checkout_object)

    assert_response :ok
    @company.reload
    assert_equal Company::BILLING_PROVIDER_STRIPE, @company.billing_provider
    assert_equal "sub_1", @company.stripe_subscription_id
    assert @company.billing_active?
    assert @company.billing_provider_since.present?, "and the hour of the switch splits between them"
  end

  test "a company blocked for spending its allowance starts again on payment" do
    @company.update!(billing_state: "blocked")

    deliver("checkout.session.completed", checkout_object)

    assert @company.reload.billing_active?
  end

  test "a cancelled subscription stops the company" do
    @company.update!(billing_state: "active")

    deliver("customer.subscription.deleted", { object: "subscription", customer: "cus_acme", status: "canceled" })

    assert @company.reload.billing_blocked?
  end

  # `past_due` and `invoice.payment_failed` arrive together in no promised
  # order. Both stop the company, so delivery order cannot flip it back on.
  test "a past-due subscription stops the company for an unpaid invoice" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1")

    deliver("customer.subscription.updated", subscription_object(status: "past_due"))

    assert @company.reload.billing_blocked?
    assert_equal "payment_failed", @company.billing_status
  end

  test "an unpaid subscription stops the company" do
    @company.update!(billing_state: "active")

    deliver("customer.subscription.updated", { object: "subscription", customer: "cus_acme", status: "unpaid",
                                               id: "sub_1" })

    assert @company.reload.billing_blocked?
  end

  # ── The billing period and a scheduled cancellation ──────────────────────

  test "a new subscription records its billing period, read from the item as current API versions put it" do
    starts = Time.zone.parse("2026-10-01 00:00:00")
    ends = Time.zone.parse("2026-11-01 00:00:00")

    deliver("customer.subscription.created", subscription_object(period_start: starts, period_end: ends))

    @company.reload
    assert @company.billing_active?
    assert_equal "sub_1", @company.stripe_subscription_id
    assert_equal starts, @company.billing_period_starts_at
    assert_equal ends, @company.billing_period_ends_at
  end

  test "a cancellation scheduled in Stripe shows as one, and keeps the company running" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1")
    ends = 12.days.from_now.change(usec: 0)

    deliver("customer.subscription.updated",
            subscription_object(period_end: ends, cancel_at_period_end: true, cancel_at: ends.to_i))

    @company.reload
    assert @company.billing_active?
    assert_equal "cancelling", @company.billing_status
    assert_equal ends, @company.billing_cancels_at
  end

  test "a resumed subscription is no longer cancelling" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1", billing_cancels_at: 3.days.from_now)

    deliver("customer.subscription.updated", subscription_object)

    assert_equal "active", @company.reload.billing_status
  end

  # Checkout leaves a subscription `incomplete` for a moment before it is paid.
  # That is not a stop.
  test "an incomplete subscription leaves a trialing company alone" do
    deliver("customer.subscription.created", subscription_object(status: "incomplete"))

    assert @company.reload.billing_trialing?
  end

  test "a subscription that ends stops the company as canceled, on the date it ended" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1", billing_cancels_at: 1.day.ago)
    ended = 1.minute.ago.change(usec: 0)

    deliver("customer.subscription.deleted", subscription_object(status: "canceled", ended_at: ended.to_i))

    @company.reload
    assert_equal "canceled", @company.billing_status
    assert_equal ended, @company.billing_cancels_at
  end

  # A customer who cancelled and came back has two subscriptions behind them. A
  # late event for the old one must not stop the company paying on the new one.
  test "a late end of an earlier subscription does not stop a company that is paying again" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_new")

    deliver("customer.subscription.deleted", subscription_object(id: "sub_old", status: "canceled"))
    deliver("invoice.payment_failed", invoice_object(subscription: "sub_old"))

    assert_equal "active", @company.reload.billing_status
  end

  # ── Delivery order ───────────────────────────────────────────────────────

  # Stripe retries a failed delivery for days and promises no order. An update
  # from before the end, arriving after it, must not start the company again.
  test "an update older than the end of the subscription does not bring it back" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1")

    deliver("customer.subscription.deleted", subscription_object(status: "canceled"), created: 1.minute.ago)
    deliver("customer.subscription.updated", subscription_object(cancel_at_period_end: true), created: 1.day.ago)

    assert_equal "canceled", @company.reload.billing_status
  end

  test "an update older than a failed payment does not lift the stop" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1")

    deliver("invoice.payment_failed", invoice_object, created: 1.minute.ago)
    deliver("customer.subscription.updated", subscription_object, created: 1.hour.ago)

    assert_equal "payment_failed", @company.reload.billing_status
  end

  # `past_due` and `invoice.payment_failed` are created together; both apply.
  test "events created in the same second all apply" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1")
    at = 1.minute.ago

    deliver("invoice.payment_failed", invoice_object, created: at)
    deliver("customer.subscription.updated", subscription_object(status: "past_due"), created: at)

    @company.reload
    assert_equal "payment_failed", @company.billing_status
    assert_equal "https://invoice.stripe.test/i/in_1", @company.billing_unpaid_invoice_url
  end

  # ── Failed payments ──────────────────────────────────────────────────────

  test "a failed payment stops the company and keeps the invoice to pay" do
    @company.update!(billing_state: "active", stripe_subscription_id: "sub_1")

    deliver("invoice.payment_failed", invoice_object)

    @company.reload
    assert_equal "payment_failed", @company.billing_status
    assert_equal "https://invoice.stripe.test/i/in_1", @company.billing_unpaid_invoice_url
  end

  test "paying the invoice starts the company again" do
    @company.update!(billing_state: "blocked", billing_block_reason: "payment_failed", stripe_subscription_id: "sub_1",
                     billing_unpaid_invoice_url: "https://invoice.stripe.test/i/in_1")

    deliver("invoice.paid", invoice_object(status: "paid"))

    @company.reload
    assert_equal "active", @company.billing_status
    assert_nil @company.billing_unpaid_invoice_url
  end

  # Nothing brings back a subscription that has ended; the declined final
  # invoice is kept to pay, and Stripe's retries do not mail anyone again.
  test "a declined final invoice is kept to pay, and paying it restores nothing" do
    @company.update!(billing_state: "blocked", billing_block_reason: "canceled", stripe_subscription_id: "sub_1")
    create(:user, :onboarding_completed, company: @company, membership_role: "owner")
    create(:user, :onboarding_completed, company: @company, membership_role: "admin")

    assert_enqueued_emails 1 do
      deliver("invoice.payment_failed", invoice_object)
      deliver("invoice.payment_failed", invoice_object)
    end
    @company.reload
    assert_equal "canceled", @company.billing_status
    assert_equal "https://invoice.stripe.test/i/in_1", @company.billing_unpaid_invoice_url

    deliver("invoice.paid", invoice_object(status: "paid"))
    @company.reload
    assert_equal "canceled", @company.billing_status
    assert_nil @company.billing_unpaid_invoice_url
  end

  # ── What it does not do ───────────────────────────────────────────────────

  # Stripe retries a non-2xx for three days. An event we do not handle will not
  # become one, so it is acknowledged rather than retried.
  test "an event nobody handles is acknowledged" do
    deliver("customer.created", { object: "customer", id: "cus_acme" })

    assert_response :ok
    assert @company.reload.billing_trialing?
  end

  test "an event naming a customer we do not hold is acknowledged and ignored" do
    deliver("checkout.session.completed", { object: "checkout.session", customer: "cus_someone_else",
                                            subscription: "sub_x", metadata: {} })

    assert_response :ok
    assert @company.reload.billing_trialing?
  end

  # A customer made by hand in the dashboard has no id on our side yet; the
  # session still names the company.
  test "a session without a known customer falls back to the company it names" do
    @company.update!(stripe_customer_id: nil)

    deliver("checkout.session.completed", checkout_object(customer: "cus_fresh"))

    assert @company.reload.billing_active?
    assert_equal "cus_fresh", @company.stripe_customer_id
  end
end
