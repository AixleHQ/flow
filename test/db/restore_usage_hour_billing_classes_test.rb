# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261218140526_restore_usage_hour_billing_classes")

class RestoreUsageHourBillingClassesTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @midnight = Time.utc(2026, 11, 11)
  end

  def migrate
    RestoreUsageHourBillingClasses.new.tap { |m| m.suppress_messages { m.up } }
  end

  def hour(at, billing_class, computed_at: at + 3.hours + 10.minutes, company: @company)
    CompanyUsageHour.create!(company: company, period_start: at, billing_class: billing_class, computed_at: computed_at)
  end

  test "the hours before a trial converted go back to trial, the class they closed with" do
    before = [ hour(@midnight - 2.hours, "trial"), hour(@midnight - 1.hour, "trial") ]
    recomputed = [ hour(@midnight, "paying"), hour(@midnight + 1.hour, "paying") ]
    converted = hour(@midnight + 2.hours, "paying")

    migrate

    assert_equal %w[trial trial], before.map { |row| row.reload.billing_class }
    assert_equal %w[trial trial], recomputed.map { |row| row.reload.billing_class }
    assert_equal "paying", converted.reload.billing_class
  end

  test "history the first run wrote all at once, and an unlimited hour, are left as they are" do
    first_run = hour(@midnight - 5.days, "paying", computed_at: @midnight - 1.day)
    hour(@midnight - 2.hours, "trial")
    unlimited = hour(@midnight, "unlimited")
    hour(@midnight + 1.hour, "paying")

    migrate

    assert_equal "paying", first_run.reload.billing_class
    assert_equal "unlimited", unlimited.reload.billing_class
  end

  test "each company is read on its own" do
    other = create(:company)
    hour(@midnight - 2.hours, "trial")
    theirs = hour(@midnight, "paying", company: other)

    migrate

    assert_equal "paying", theirs.reload.billing_class
  end
end
