# frozen_string_literal: true

require "test_helper"

class Usage::BilledSecondsTest < ActiveSupport::TestCase
  setup do
    @day = Time.utc(2026, 10, 14)
    @acme = create(:company)
  end

  def billed(company = @acme)
    Usage::BilledSeconds.new(since: @day - 1.day).by_company_and_day[[ company.id, "2026-10-14" ]]
  end

  def ledger(provider, at, seconds, receipts)
    CapacityMeterReport.create!(provider: provider, period_start: at, quantity_seconds: seconds, state: "reported",
                                breakdown: { @acme.id.to_s => seconds }, receipts: receipts)
  end

  def cancellation(final_usage, state: "settled")
    create(:billing_cancellation, company: @acme, cancels_at: @day + 11.hours, settlement_state: state,
                                  settled_at: @day + 12.hours, final_usage: final_usage.transform_keys(&:iso8601))
  end

  test "a cancelled card's last usage is billed, except the hour the ledger already has" do
    ledger("stripe", @day + 9.hours, 3_600, { @acme.id.to_s => "capacity:acme:9" })
    cancellation({ @day + 9.hours => 3_600, @day + 10.hours => 1_200 })

    assert_equal 4_800, billed[:billed_stripe_seconds]
  end

  test "of two cancellations in one hour the first is what Stripe kept" do
    cancellation({ @day + 10.hours => 600 })
    cancellation({ @day + 10.hours => 1_800 })

    assert_equal 600, billed[:billed_stripe_seconds]
  end

  test "usage Stripe has not confirmed is not billed yet" do
    cancellation({ @day + 10.hours => 1_200 }, state: "settling")
    cancellation({ @day + 11.hours => 1_200 }, state: "failed")

    assert_equal 0, billed[:billed_stripe_seconds]
  end

  test "the last minutes of an AWS licence are billed once per receipt" do
    license = create(:marketplace_license, :ended, company: @acme)
    ledger("aws_marketplace_saas", @day + 9.hours, 3_600, { license.license_arn => "record-9" })
    [ { "record-9" => 60, "record-10" => 20 }, { "record-10" => 20 } ].each_with_index do |receipts, index|
      MarketplaceSubscriptionEvent.create!(event_id: "event-#{index}", detail_type: "License Deprovisioned",
                                           occurred_at: @day + 10.hours + index.minutes,
                                           marketplace_license: license, metered_receipts: receipts)
    end

    assert_equal 4_800, billed[:billed_aws_seconds]
  end
end
