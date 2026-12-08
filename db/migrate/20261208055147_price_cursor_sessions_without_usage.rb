# frozen_string_literal: true

# Enqueued Cursor::BackfillUsageJob, which priced the Cursor sessions left without usage and
# was removed one release later. A deployment that skipped that release keeps them unpriced.
class PriceCursorSessionsWithoutUsage < ActiveRecord::Migration[8.1]
  def up; end

  def down; end
end
