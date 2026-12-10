# frozen_string_literal: true

require "test_helper"

# Stopping a subscription at once, and taking back one scheduled for the end of a
# period before cancelling became immediate. Stripe is the fake; what is asserted
# is what the company row, the cancellation record and the outbox of mail say
# afterwards.
class Web::Company::BillingCancellationsTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper

  setup do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @client = FakeStripeClient.new
    Billing::StripeClient.stubs(:new).returns(@client)
    @company = create(:company, :subscribed)
    @period_end = 20.days.from_now.change(usec: 0)
    @client.add_subscription(id: @company.stripe_subscription_id, period_end: @period_end)
    @owner = create(:user, :onboarding_completed, company: @company, membership_role: "owner",
                    password: AuthHelper::TEST_PASSWORD)
    @other_owner = create(:user, :onboarding_completed, company: @company, membership_role: "owner")
    create(:user, :onboarding_completed, company: @company, membership_role: "admin")
    create(:user, :onboarding_completed, company: @company, membership_role: "employee")
    sign_in_as(@owner)
  end

  # Capacity is billed for every hour it is offered, so running out the period
  # would bill workers the company no longer wants.
  test "an owner cancels the subscription, and the company stops at once" do
    freeze_time
    post company_billing_cancellation_path, params: { reason: "too_expensive", comment: "Budget cut" }

    assert_redirected_to company_settings_billing_path
    assert_match(/cancelled/, flash[:notice])
    update = @client.subscription_updates.sole
    assert_equal "canceled", update[:status]
    assert_equal({ feedback: "too_expensive", comment: "Budget cut" }, update[:cancellation_details])

    @company.reload
    assert_equal "canceled", @company.billing_status
    assert_equal Time.current, @company.billing_cancels_at

    cancellation = @company.billing_cancellations.sole
    assert_equal @owner, cancellation.user
    assert_equal "too_expensive", cancellation.reason
    assert_equal "Budget cut", cancellation.comment
    # What the Billing tab lists it under later: the subscription's active
    # period, and the period its final invoice covers.
    assert_equal Time.zone.at(@client.subscriptions.fetch(@company.stripe_subscription_id)[:start_date]),
                 cancellation.started_at
    assert_equal @company.billing_period_starts_at, cancellation.period_started_at
  end

  # Stopped, the company is offered nothing, so the hour under way has to be
  # measured first or it is never billed.
  test "what Stripe has not been sent is measured before the company stops, and settled after" do
    CompanyCapacityChange.record!(company_id: @company.id, max_sessions: 2, occurred_at: 1.day.ago)
    hour = (Time.current + 1.hour).beginning_of_hour

    travel_to hour + 20.minutes do
      assert_enqueued_with(job: Billing::SettleCancellationJob) do
        post company_billing_cancellation_path, params: { reason: "unused" }
      end
    end

    assert_match(/final invoice/, flash[:notice])
    cancellation = @company.billing_cancellations.sole
    assert_equal "settling", cancellation.settlement_state
    assert_equal "in_final_#{@company.stripe_subscription_id}", cancellation.final_invoice_id
    assert_equal({ hour - 1.hour => 2 * 3600, hour => 2 * 20 * 60 }, cancellation.final_usage_by_hour)
    assert_equal 2 * 20 * 60, CompanyCapacityUsage.find_by!(company: @company, period_start: hour).quantity_seconds
  end

  test "every owner hears of it, and nobody else" do
    assert_enqueued_emails 2 do
      post company_billing_cancellation_path, params: { reason: "unused" }
    end
  end

  test "the reason is optional" do
    post company_billing_cancellation_path

    assert_nil @company.billing_cancellations.sole.reason
    assert_not @client.subscription_updates.sole[:cancellation_details].values.any?(&:present?)
  end

  test "pressing it twice cancels once and mails once" do
    post company_billing_cancellation_path, params: { reason: "unused" }

    assert_enqueued_emails 0 do
      post company_billing_cancellation_path, params: { reason: "unused" }
    end
    assert_redirected_to company_settings_billing_path
    assert_equal 1, @company.billing_cancellations.count
    assert_equal 1, @client.subscription_updates.size
  end

  # Stripe does not deliver in order.
  test "an update from before the cancellation that arrives after it does not start the company again" do
    post company_billing_cancellation_path
    running = @client.subscriptions[@company.stripe_subscription_id]
                     .merge(status: "active", ended_at: nil, customer: @company.stripe_customer_id)
    event = { id: "evt_late", type: "customer.subscription.updated", created: 1.minute.ago.to_i,
              data: { object: running } }

    post stripe_webhook_path, params: event.to_json,
                              headers: { "CONTENT_TYPE" => "application/json", "Stripe-Signature" => "t=1,v1=fake" }

    assert_response :ok
    assert_equal "canceled", @company.reload.billing_status
  end

  test "a reason that is not on the list is refused" do
    post company_billing_cancellation_path, params: { reason: "because" }

    assert_match(/listed reasons/, flash[:alert])
    assert_empty @client.subscription_updates
  end

  # A company on its free allowance has no card and nothing to cancel.
  test "a trialing company has nothing to cancel" do
    @company.update!(billing_state: "trialing", stripe_subscription_id: nil)

    post company_billing_cancellation_path

    assert_match(/paying workspace/, flash[:alert])
    assert_empty @company.billing_cancellations
  end

  test "when Stripe cannot be reached nothing changes and the owner is told" do
    @client.failure = "APIConnectionError: could not reach Stripe"

    assert_enqueued_emails 0 do
      post company_billing_cancellation_path, params: { reason: "unused" }
    end

    assert_match(/Nothing has changed/, flash[:alert])
    @company.reload
    assert_equal "active", @company.billing_status
    assert_empty @company.billing_cancellations
  end

  test "a cancellation scheduled for the period's end can still be taken back before the date" do
    @client.subscriptions[@company.stripe_subscription_id].merge!(cancel_at_period_end: true, cancel_at: @period_end.to_i)
    @company.update!(billing_cancels_at: @period_end)
    @company.billing_cancellations.create!(user: @owner, reason: "unused", cancels_at: @period_end)

    delete company_billing_cancellation_path

    assert_redirected_to company_settings_billing_path
    assert_equal false, @client.subscriptions[@company.stripe_subscription_id][:cancel_at_period_end] # rubocop:disable Minitest/RefuteFalse
    @company.reload
    assert_equal "active", @company.billing_status
    assert_nil @company.billing_cancels_at
    assert_not_nil @company.billing_cancellations.sole.resumed_at, "the reason is kept, marked as taken back"
  end

  test "taking back a cancellation that was never made changes nothing" do
    delete company_billing_cancellation_path

    assert_redirected_to company_settings_billing_path
    assert_empty @client.subscription_updates
  end

  test "outside the hosted product nothing is cancelled or resumed" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::AWS_MARKETPLACE))

    post company_billing_cancellation_path, params: { reason: "unused" }
    assert_redirected_to company_settings_path
    assert_match(/not available/, flash[:alert])

    delete company_billing_cancellation_path
    assert_redirected_to company_settings_path

    assert_empty @client.subscription_updates
    assert_empty @company.billing_cancellations
  end
end
