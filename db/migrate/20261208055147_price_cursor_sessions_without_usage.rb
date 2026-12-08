# frozen_string_literal: true

# Prices the Cursor sessions the old matching left without usage, from what Cursor billed,
# in the background (Cursor::BackfillUsageJob): it reads Cursor with each session's own
# login. Delayed so the new release's workers, not the old ones still rolling out, take it.
# Goes, with the job, after the next release.
class PriceCursorSessionsWithoutUsage < ActiveRecord::Migration[8.1]
  SINCE = 60.days
  ROLLOUT = 15.minutes

  def up
    Cursor::BackfillUsageJob.set(wait: ROLLOUT).perform_later(SINCE.ago.iso8601)
  end

  def down; end
end
