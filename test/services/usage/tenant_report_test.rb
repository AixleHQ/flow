# frozen_string_literal: true

require "test_helper"

class Usage::TenantReportTest < ActiveSupport::TestCase
  setup do
    @day = Time.utc(2026, 10, 14)
    @acme = create(:company, name: "Acme")
    @globex = create(:company, name: "Globex")
  end

  def hour(company, at, **attributes)
    CompanyUsageHour.create!(company: company, period_start: at, billing_class: "paying",
                             computed_at: at + 70.minutes, **attributes)
  end

  test "a day sums its hours, keeps the extremes, and takes the billing class of its last hour" do
    hour(@acme, @day + 9.hours, offered_seconds: 3_600, occupied_seconds: 1_800, limit_min: 1, limit_max: 1,
                                peak_workers: 1, sessions_admitted: 2, wait_seconds_total: 30, wait_seconds_max: 20,
                                sessions_succeeded: 2, billing_class: "trial")
    hour(@acme, @day + 10.hours, offered_seconds: 7_200, occupied_seconds: 3_600, limit_min: 2, limit_max: 3,
                                 peak_workers: 3, sessions_admitted: 1, wait_seconds_total: 90, wait_seconds_max: 90,
                                 sessions_failed: 1, billing_class: "paying")

    day = Usage::TenantReport.new(now: @day + 1.day).to_h[:days].sole

    assert_equal "2026-10-14", day[:day]
    assert_equal 2, day[:hours]
    assert_equal 10_800, day[:offered_seconds]
    assert_equal 5_400, day[:occupied_seconds]
    assert_equal 1, day[:limit_min]
    assert_equal 3, day[:limit_max]
    assert_equal 3, day[:peak_workers]
    assert_equal 3, day[:sessions_admitted]
    assert_equal 120, day[:wait_seconds_total]
    assert_equal 90, day[:wait_seconds_max]
    assert_equal 2, day[:sessions_succeeded]
    assert_equal 1, day[:sessions_failed]
    assert_equal "paying", day[:billing_class]
  end

  test "days are split at UTC midnight, per company, with the tenants they belong to" do
    hour(@acme, @day + 23.hours)
    hour(@acme, @day + 1.day)
    hour(@globex, @day + 1.day + 5.hours)

    report = Usage::TenantReport.new(now: @day + 2.days).to_h

    assert_equal [ [ @acme.id, "2026-10-14" ], [ @acme.id, "2026-10-15" ], [ @globex.id, "2026-10-15" ] ],
                 report[:days].map { |day| [ day[:company_id], day[:day] ] }
    assert_equal [ { id: @acme.id, name: "Acme" }, { id: @globex.id, name: "Globex" } ],
                 report[:tenants].map { |tenant| tenant.slice(:id, :name) }
    assert_equal "2026-10-15T06:00:00Z", report[:measured_through]
  end

  test "each tenant carries when its account was created, in UTC" do
    @acme.update_column(:created_at, Time.utc(2026, 3, 9, 22, 15))
    hour(@acme, @day + 9.hours)

    tenant = Usage::TenantReport.new(now: @day + 1.day).to_h[:tenants].sole

    assert_equal "2026-03-09T22:15:00Z", tenant[:created_at]
  end

  test "each tenant carries its account status, account type and billing method as they stand" do
    hour(@acme, @day + 9.hours)
    @acme.update!(billing_state: "blocked", billing_block_reason: "payment_failed")

    tenant = Usage::TenantReport.new(now: @day + 1.day).to_h[:tenants].sole

    assert_equal({ account_status: "locked_nonpayment", account_type: "paid", billing_method: nil },
                 tenant.slice(:account_status, :account_type, :billing_method))
  end

  test "the platform's size counts what is live: active companies, their active members and projects" do
    owner = create(:user, company: @acme)
    create(:user, company: @acme, membership_state: "revoked")
    create(:user, company: @acme).update_column(:deleted_at, Time.current)
    create(:user, company: @globex)
    create(:project, company: @acme, owner: owner)
    create(:project, company: @acme, owner: owner, state: :archived)
    create(:agency_attachment, company: @acme)
    create(:agency_attachment, company: @globex)
    @globex.suspend!

    snapshot = Usage::TenantReport.new(now: @day).to_h[:snapshot]

    assert_equal({ companies: 1, members: 1, projects: 1, agency_clients: 1 }, snapshot.except(:segments))
  end

  test "the platform's companies are counted per segment too, with the agency clients among them" do
    @globex.update!(account_segment: "internal")
    create(:company, account_segment: "partner")
    create(:company, account_segment: "partner").suspend!
    create(:agency_attachment, company: @acme)

    segments = Usage::TenantReport.new(now: @day).to_h[:snapshot][:segments]

    assert_equal({ "customer" => { companies: 1, agency_clients: 1 },
                   "internal" => { companies: 1, agency_clients: 0 },
                   "partner" => { companies: 1, agency_clients: 0 } }, segments)
  end

  test "history older than the report carries is left out" do
    hour(@acme, @day - Usage::TenantReport::HISTORY - 1.day)

    report = Usage::TenantReport.new(now: @day).to_h

    assert_empty report[:days]
    assert_empty report[:tenants]
  end

  test "an agency's report holds only its clients, for the days they were attached, and none of our billing" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @acme, starts_at: @day + 10.hours)
    hour(@acme, @day - 1.day + 9.hours)
    hour(@acme, @day + 11.hours)
    hour(@globex, @day + 11.hours)

    report = Usage::TenantReport.new(now: @day + 1.day, agency: agency).to_h

    assert_equal [ [ @acme.id, "2026-10-14" ] ], report[:days].map { |day| [ day[:company_id], day[:day] ] }
    tenant = report[:tenants].sole
    assert_equal @acme.id, tenant[:id]
    assert_nil tenant[:account_type]
    assert_nil tenant[:billing_method]
    assert_not tenant.key?(:channel)
    assert_not report[:snapshot].key?(:segments)
  end

  test "an agency is not told which of its clients are our own accounts or partners" do
    agency = create(:agency)
    @acme.update!(account_segment: "partner")
    create(:agency_attachment, agency: agency, company: @acme, starts_at: @day)
    hour(@acme, @day + 11.hours)

    tenant = Usage::TenantReport.new(now: @day + 1.day, agency: agency).to_h[:tenants].sole

    assert_equal "active_customer", tenant[:account_status]
    assert_nil tenant[:account_segment]
  end

  test "an agency's report carries the cost of the sessions its own people ran in each client while attached" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @acme, starts_at: @day)
    consultant = create(:user)
    create(:company_membership, company: @acme, user: consultant, agency: agency)
    direct = create(:user, company: @acme)
    session = ->(user, at, cents) do
      run = create(:terminal_session, user: user, company_id: @acme.id, created_at: at)
      UsageStatistic.create!(terminal_session: run, cost_cents: cents)
    end
    session.call(consultant, @day + 9.hours, 120)
    session.call(consultant, @day + 15.hours, 30)
    session.call(consultant, @day - 1.day, 500)
    session.call(direct, @day + 9.hours, 900)

    report = Usage::TenantReport.new(now: @day + 1.day, agency: agency).to_h

    assert_equal [ { company_id: @acme.id, day: "2026-10-14", cost_cents: 150 } ], report[:agency_costs]
    assert_not Usage::TenantReport.new(now: @day + 1.day).to_h.key?(:agency_costs)
  end

  test "where we host, a day carries what each provider accepted and the hours given away, by the hour" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    Settings.stubs(:pricing).returns(Hashie::Mash.new(queue_hourly_rate: 8))
    @acme.update!(stripe_customer_id: "cus_acme")
    initech = create(:company, name: "Initech")
    carried = create(:company, name: "Carried")
    hour(@acme, @day + 9.hours, offered_seconds: 3_600, billing_class: "trial")
    hour(@acme, @day + 10.hours, offered_seconds: 3_600)
    hour(@acme, @day + 11.hours, offered_seconds: 3_600)
    hour(@globex, @day + 9.hours, offered_seconds: 7_200, billing_class: "no_customer")
    hour(@globex, @day + 10.hours, offered_seconds: 7_200)
    hour(@globex, @day + 11.hours, offered_seconds: 7_200)
    hour(@globex, @day + 12.hours, offered_seconds: 7_200)
    hour(initech, @day + 10.hours, offered_seconds: 3_600, billing_class: "no_customer")
    hour(carried, @day + 10.hours, occupied_seconds: 1_800, unlimited_seconds: 3_600, billing_class: "managed")
    license = create(:marketplace_license, :active, company: @globex)
    ledger = ->(provider, at, breakdown, state: "reported", external_id: nil, receipts: {}) do
      CapacityMeterReport.create!(provider: provider, period_start: at, quantity_seconds: breakdown.values.sum,
                                  breakdown: breakdown.transform_keys { |company| company.id.to_s },
                                  external_id: external_id, state: state, receipts: receipts)
    end
    ledger.call("stripe", @day + 9.hours, { @acme => 1_200 }, external_id: "stripe:9:sent=1:already=0:unbilled=0")
    ledger.call("stripe", @day + 10.hours, { @acme => 2_400, initech => 3_600 },
                receipts: { @acme.id.to_s => "capacity:acme:10" })
    ledger.call("stripe", @day + 11.hours, { @acme => 3_600 }, state: "failed")
    ledger.call("stripe", @day + 12.hours, { @acme => 600, initech => 3_600 }, state: "failed",
                receipts: { @acme.id.to_s => "capacity:acme:12" })
    ledger.call("aws_marketplace_saas", @day + 9.hours, { @globex => 1_800 },
                receipts: { license.license_arn => "record-9" })
    ledger.call("aws_marketplace_saas", @day + 10.hours, { @globex => 7_200 },
                receipts: { license.license_arn => "record-10" })
    ledger.call("aws_marketplace_saas", @day + 11.hours, { @globex => 7_200 },
                receipts: { license.license_arn => Billing::Meter::AwsMarketplaceSaas::DISPUTED })
    ledger.call("aws_marketplace_saas", @day + 12.hours, { @globex => 3_600, initech => 3_600 }, state: "failed",
                receipts: { license.license_arn => "record-12" })

    report = Usage::TenantReport.new(now: @day + 1.day).to_h
    days = report[:days].index_by { |day| day[:company_id] }
    billing = ->(company) do
      days[company.id].slice(:billed_stripe_seconds, :billed_aws_seconds, :trial_seconds, :managed_seconds)
    end

    assert_equal({ worker_hour_rate: 8.0 }, report[:pricing])
    assert_equal({ billed_stripe_seconds: 4_200, billed_aws_seconds: 0, trial_seconds: 3_600, managed_seconds: 0 },
                 billing.call(@acme))
    assert_equal "paying", days[@acme.id][:billing_class]
    assert_equal({ billed_stripe_seconds: 0, billed_aws_seconds: 12_600, trial_seconds: 0, managed_seconds: 0 },
                 billing.call(@globex))
    assert_equal({ billed_stripe_seconds: 0, billed_aws_seconds: 0, trial_seconds: 0, managed_seconds: 0 },
                 billing.call(initech))
    assert_equal({ billed_stripe_seconds: 0, billed_aws_seconds: 0, trial_seconds: 0, managed_seconds: 1_800 },
                 billing.call(carried))
  end

  test "an hour sent before the company had a Stripe customer stays unbilled once it has one" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    hour(@acme, @day + 9.hours, offered_seconds: 3_600, billing_class: "trial")
    CapacityMeterReport.create!(provider: "stripe", period_start: @day + 9.hours, quantity_seconds: 3_000,
                                breakdown: { @acme.id.to_s => 3_000 }, state: "reported",
                                external_id: "stripe:9:sent=0:already=0:unbilled=1")
    @acme.update!(stripe_customer_id: "cus_acme")

    day = Usage::TenantReport.new(now: @day + 1.day).to_h[:days].sole

    assert_equal 0, day[:billed_stripe_seconds]
    assert_equal 3_600, day[:trial_seconds]
  end

  test "the trial part of the hours around a first payment is trial, not unbilled" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    CompanyBillingStateChange.where(company: @acme).delete_all
    CompanyBillingStateChange.record!(company_id: @acme.id, billing_state: "trialing", occurred_at: @day - 5.days)
    CompanyBillingStateChange.record!(company_id: @acme.id, billing_state: "active", occurred_at: @day + 10.hours + 5.minutes)
    hour(@acme, @day + 8.hours, offered_seconds: 3_600, billing_class: "trial")
    hour(@acme, @day + 9.hours, offered_seconds: 3_600)
    hour(@acme, @day + 10.hours, offered_seconds: 3_600)
    hour(@acme, @day + 11.hours, offered_seconds: 3_600)

    day = Usage::TenantReport.new(now: @day + 1.day).to_h[:days].sole

    assert_equal 7_500, day[:trial_seconds]
  end

  test "what we bill is in neither a self-hosted report nor an agency's" do
    hour(@acme, @day + 10.hours, offered_seconds: 3_600)
    CapacityMeterReport.create!(provider: "stripe", period_start: @day + 10.hours, quantity_seconds: 3_600,
                                breakdown: { @acme.id.to_s => 3_600 }, state: "reported")
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @acme, starts_at: @day)
    billing_keys = %i[billed_stripe_seconds billed_aws_seconds trial_seconds managed_seconds]

    self_hosted = Usage::TenantReport.new(now: @day + 1.day).to_h
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    agencys = Usage::TenantReport.new(now: @day + 1.day, agency: agency).to_h

    [ self_hosted, agencys ].each do |report|
      assert_not report.key?(:pricing)
      assert_empty report[:days].sole.slice(*billing_keys)
    end
  end

  test "our report names the agency each tenant came through" do
    agency = create(:agency, name: "Northwind Partners")
    create(:agency_attachment, agency: agency, company: @acme)
    hour(@acme, @day + 9.hours)
    hour(@globex, @day + 9.hours)

    tenants = Usage::TenantReport.new(now: @day + 1.day).to_h[:tenants].index_by { |tenant| tenant[:id] }

    assert_equal "Northwind Partners", tenants[@acme.id][:channel]
    assert_nil tenants[@globex.id][:channel]
  end
end
