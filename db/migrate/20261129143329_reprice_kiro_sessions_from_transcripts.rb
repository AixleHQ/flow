# frozen_string_literal: true

# Kiro sessions the CLI ran on its GenerateAssistantResponse API were priced from the
# account's credit counter, which books every other session on the account too. Their
# stored transcripts say what each one cost, and KiroCreditsRepricingJob reads them back.
#
# The reading is the job's, not this migration's: every pod runs migrations at boot, and
# thousands of storage reads would keep one past its startup probe, where the kill rolls
# the migration back for the next pod to start over. The wait lets the rollout replace
# the jobs pods that do not have the job class yet. The job is queued only when there is
# something to price, so on an empty database this loads no app class.
class RepriceKiroSessionsFromTranscripts < ActiveRecord::Migration[8.1]
  def up
    priced_by_counter = select_value(<<~SQL.squish)
      SELECT 1 FROM usage_statistics
      WHERE events_data @> '[{"source": "get_usage_limits_delta"}]'::jsonb
      LIMIT 1
    SQL
    return if priced_by_counter.nil?

    KiroCreditsRepricingJob.set(wait: 15.minutes).perform_later
    say "queued KiroCreditsRepricingJob"
  end

  def down
    # The figures it replaces were wrong; there is nothing to restore.
  end
end
