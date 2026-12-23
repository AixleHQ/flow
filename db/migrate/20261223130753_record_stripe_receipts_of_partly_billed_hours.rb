# frozen_string_literal: true

# From now on the meter writes which companies Stripe took an hour for into the
# row's receipts. An earlier row says only how many (`sent`, `already`,
# `unbilled` in external_id): enough where that is all of them or none, not
# where it is some. Those are the companies that had a Stripe customer when the
# row was sent, and billing_provider_since is when a company got one. A row
# where that does not add up to the count it carries is left without receipts,
# which reads as not billed.
class RecordStripeReceiptsOfPartlyBilledHours < ActiveRecord::Migration[8.1]
  class MigrationReport < ActiveRecord::Base
    self.table_name = "capacity_meter_reports"
  end

  class MigrationCompany < ActiveRecord::Base
    self.table_name = "companies"
  end

  COUNTS = /:sent=(\d+):already=(\d+):unbilled=(\d+)\z/

  def up
    partly = partly_billed
    written = partly.count { |report, accepted| write_receipts(report, accepted) }
    say "#{written} of #{partly.size} partly billed Stripe hours given their receipts"
  end

  def down; end

  private

  def partly_billed
    MigrationReport.where(provider: "stripe", state: "reported").where("receipts = '{}'")
                   .where.not("external_id LIKE '%:unbilled=0'").order(:period_start)
                   .filter_map do |report|
      sent, already, = report.external_id.to_s.match(COUNTS)&.captures&.map(&:to_i)
      [ report, sent + already ] if sent && (sent + already).positive?
    end
  end

  def write_receipts(report, accepted)
    billed = MigrationCompany.where(id: report.breakdown.keys).where.not(stripe_customer_id: nil)
                             .where("billing_provider_since IS NULL OR billing_provider_since <= ?", report.reported_at)
                             .order(:id).pluck(:id)
    return false unless billed.size == accepted

    report.update_columns(receipts: billed.to_h { |id| [ id.to_s, "capacity:#{id}:#{report.period_start.to_i}" ] })
  end
end
