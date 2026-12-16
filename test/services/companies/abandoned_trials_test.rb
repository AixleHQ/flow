# frozen_string_literal: true

require "test_helper"

class Companies::AbandonedTrialsTest < ActiveSupport::TestCase
  NOW = Time.zone.parse("2026-12-17 05:15")

  setup do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
  end

  def stopped(days_ago, reason: "allowance", **attributes)
    travel_to(NOW - days_ago.days) do
      create(:company, :billing_blocked, billing_block_reason: reason, **attributes)
    end
  end

  def sweep(mark:) = travel_to(NOW) { Companies::AbandonedTrials.call(mark:) }

  test "names the customers stopped for ninety days who never paid, and marks them only when told to" do
    expired = stopped(91)
    unconfirmed = stopped(120, reason: "awaiting_subscription")
    recent = stopped(89)
    canceled = stopped(200, reason: "canceled")
    unpaid = stopped(200, reason: "payment_failed")
    paid_once = stopped(200, first_paid_at: NOW - 1.year)
    internal = stopped(200, account_segment: "internal")
    partner = stopped(200, account_segment: "partner")
    suspended = stopped(200, state: "suspended")
    trialing = travel_to(NOW - 200.days) { create(:company, :trialing) }

    report = sweep(mark: false)

    assert_equal [ expired.id, unconfirmed.id ].sort, report.would_mark.sort
    assert_empty report.marked
    assert_equal %w[active], Company.where(id: [ expired, unconfirmed ]).distinct.pluck(:state)

    result = sweep(mark: true)

    assert_equal [ expired.id, unconfirmed.id ].sort, result.marked.sort
    assert_equal %w[pending_deletion pending_deletion], [ expired, unconfirmed ].map { |c| c.reload.state }
    [ recent, canceled, unpaid, paid_once, internal, partner, trialing ].each do |company|
      assert_equal "active", company.reload.state, company.name
    end
    assert_equal "suspended", suspended.reload.state
  end

  test "counts from the last change of billing state, not from when the company was made" do
    company = travel_to(NOW - 1.year) { create(:company, :trialing) }
    travel_to(NOW - 30.days) { company.update!(billing_state: "blocked", billing_block_reason: "allowance") }

    assert_empty sweep(mark: false).would_mark
  end

  test "a company older than the billing log stopped when its trial ran out" do
    company = stopped(10, trial_started_at: NOW - 120.days, trial_hours: 14 * 24)
    CompanyBillingStateChange.where(company_id: company.id).delete_all

    assert_equal [ company.id ], sweep(mark: false).would_mark

    company.update_columns(trial_started_at: NOW - 100.days)
    assert_empty sweep(mark: false).would_mark
  end

  test "a company restored from deletion gets ninety days again from the day it came back" do
    company = stopped(200)
    travel_to(NOW - 30.days) do
      company.schedule_deletion
      company.save!
      company.activate!
    end

    assert_empty sweep(mark: false).would_mark

    travel_to(NOW + 61.days) do
      assert_equal [ company.id ], Companies::AbandonedTrials.call(mark: false).would_mark
    end
  end

  test "marks nothing on a self-hosted deployment, where nobody runs a trial" do
    stopped(200)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))

    assert_empty sweep(mark: true).marked
  end
end
