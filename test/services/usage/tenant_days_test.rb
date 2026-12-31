# frozen_string_literal: true

require "test_helper"

class Usage::TenantDaysTest < ActiveSupport::TestCase
  setup do
    @day = Time.utc(2026, 10, 14)
    @acme = create(:company, name: "Acme")
  end

  def hour(company, at, **attributes)
    CompanyUsageHour.create!(company: company, period_start: at, billing_class: "paying",
                             computed_at: at + 70.minutes, **attributes)
  end

  def first_hours(hours, agency: nil)
    Usage::TenantDays.first_hours(@day.to_date, hours, agency: agency).to_h
  end

  test "the first hours of a day leave out the rest of it and the days around it" do
    hour(@acme, @day - 1.hour, sessions_succeeded: 100)
    hour(@acme, @day, sessions_succeeded: 1, peak_workers: 1)
    hour(@acme, @day + 17.hours, sessions_succeeded: 2, peak_workers: 2, billing_class: "trial")
    hour(@acme, @day + 18.hours, sessions_succeeded: 40, peak_workers: 9)

    day = first_hours(18)[:days].sole

    assert_equal [ @acme.id, "2026-10-14", 2 ], day.values_at(:company_id, :day, :hours)
    assert_equal [ 3, 2, "trial" ], day.values_at(:sessions_succeeded, :peak_workers, :billing_class)
  end

  test "where we host, only what was billed and given away in those hours counts" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    { 8 => "trial", 9 => "paying", 18 => "paying", 19 => "managed" }.each do |at, billing_class|
      hour(@acme, @day + at.hours, offered_seconds: 3_600, billing_class: billing_class)
    end
    [ 9, 18 ].each do |at|
      CapacityMeterReport.create!(provider: "stripe", period_start: @day + at.hours, quantity_seconds: 3_600,
                                  state: "reported", breakdown: { @acme.id.to_s => 3_600 },
                                  receipts: { @acme.id.to_s => "capacity:acme:#{at}" })
    end

    day = first_hours(18)[:days].sole

    assert_equal({ billed_stripe_seconds: 3_600, trial_seconds: 3_600, managed_seconds: 0 },
                 day.slice(:billed_stripe_seconds, :trial_seconds, :managed_seconds))
  end

  test "an agency gets its clients alone, with what its own people's sessions cost in those hours" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @acme, starts_at: @day)
    consultant = create(:user)
    create(:company_membership, company: @acme, user: consultant, agency: agency)
    { 9 => 120, 20 => 700 }.each do |at, cents|
      run = create(:terminal_session, user: consultant, company_id: @acme.id, created_at: @day + at.hours)
      UsageStatistic.create!(terminal_session: run, cost_cents: cents)
    end
    hour(@acme, @day + 9.hours)
    hour(create(:company), @day + 9.hours)

    cut = first_hours(18, agency: agency)

    assert_equal [ @acme.id ], cut[:days].pluck(:company_id)
    assert_equal [ { company_id: @acme.id, day: "2026-10-14", cost_cents: 120 } ], cut[:agency_costs]
    assert_not first_hours(18).key?(:agency_costs)
  end
end
