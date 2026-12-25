# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261223130753_record_stripe_receipts_of_partly_billed_hours")

class RecordStripeReceiptsOfPartlyBilledHoursTest < ActiveSupport::TestCase
  setup do
    @hour = Time.utc(2026, 11, 11, 15)
    @payer = customer(since: @hour - 5.days)
    @later = customer(since: @hour + 5.days)
  end

  def customer(since:)
    create(:company).tap do |company|
      company.update!(stripe_customer_id: "cus_#{company.id}")
      company.update_column(:billing_provider_since, since)
    end
  end

  def report(counts, at: @hour)
    CapacityMeterReport.create!(provider: "stripe", period_start: at, quantity_seconds: 7_200, state: "reported",
                                breakdown: { @payer.id.to_s => 3_600, @later.id.to_s => 3_600 },
                                external_id: "stripe:#{at.iso8601}:#{counts}", reported_at: at + 65.minutes)
  end

  def migrate
    RecordStripeReceiptsOfPartlyBilledHours.new.tap { |m| m.suppress_messages { m.up } }
  end

  test "an hour Stripe took for some companies names those that had a customer when it was sent" do
    row = report("sent=1:already=0:unbilled=1")

    migrate

    assert_equal({ @payer.id.to_s => "capacity:#{@payer.id}:#{@hour.to_i}" }, row.reload.receipts)
  end

  test "an hour sent for nobody, for everybody, or that does not add up is left alone" do
    rows = [ report("sent=0:already=0:unbilled=2"),
             report("sent=2:already=0:unbilled=0", at: @hour + 1.hour),
             report("sent=2:already=0:unbilled=1", at: @hour + 2.hours) ]

    migrate

    assert_equal [ {}, {}, {} ], rows.map { |row| row.reload.receipts }
  end
end
