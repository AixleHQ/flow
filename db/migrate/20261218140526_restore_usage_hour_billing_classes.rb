# frozen_string_literal: true

# Until now each scheduled rollup run measured its last three hours again and
# rewrote their billing class with the company as it then was, so the hours
# just before a change of state (a trial converting, a subscription ending, a
# company made managed) carry the class that came after. A row's class is the
# company's state at its computed_at, so the class an hour had when it closed
# is the one on the row computed first after the hour's end.
#
# Only rows written by the hourly schedule (computed one to four hours after
# their hour) are read or changed: the first run wrote all earlier history at
# once, and says nothing about the state at those hours. `unlimited` depends on
# the hour's own limit, not on the company, so it is left alone.
class RestoreUsageHourBillingClasses < ActiveRecord::Migration[8.1]
  class MigrationUsageHour < ActiveRecord::Base
    self.table_name = "company_usage_hours"
  end

  SCHEDULED = "computed_at - period_start BETWEEN interval '1 hour' AND interval '4 hours 15 minutes'"

  def up
    moves = Hash.new { |hash, key| hash[key] = [] }
    MigrationUsageHour.where(SCHEDULED).distinct.pluck(:company_id).each do |company_id|
      rows = MigrationUsageHour.where(SCHEDULED).where(company_id: company_id).order(:computed_at, :period_start)
                               .pluck(:id, :period_start, :computed_at, :billing_class)
      computed = rows.map { |row| row[2] }
      rows.each do |id, period_start, _computed_at, billing_class|
        index = computed.bsearch_index { |at| at >= period_start + 1.hour }
        closing = rows[index][3] if index
        next if closing.nil? || closing == billing_class || [ closing, billing_class ].include?("unlimited")

        moves[closing] << id
      end
    end

    moves.each { |billing_class, ids| MigrationUsageHour.where(id: ids).update_all(billing_class: billing_class) }
    say "#{moves.values.sum(&:size)} usage hours given the billing class they closed with"
  end

  def down; end
end
