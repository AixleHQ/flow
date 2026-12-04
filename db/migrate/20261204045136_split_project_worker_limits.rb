# frozen_string_literal: true

# A project's one number did two jobs: a cap and a reservation. It becomes two
# (docs/design/worker-priorities.md §4.1, §6.1): `max_sessions` caps the project
# and takes nothing from the company, `guaranteed_sessions` keeps workers for it.
# Either may be absent on a project row; a company row keeps `max_sessions` only.
#
# Every existing project row keeps meaning what it meant, a reservation of its
# number, so nothing changes on the day of the deploy. `set_before_split` marks
# those rows for a review with the customer.
class SplitProjectWorkerLimits < ActiveRecord::Migration[8.1]
  OLD_CHECK = "max_sessions > 0 AND scope_type IN ('Project', 'Company')"

  NEW_CHECK = <<~SQL.squish
    scope_type IN ('Project', 'Company')
    AND (max_sessions IS NULL OR max_sessions > 0)
    AND (guaranteed_sessions IS NULL OR guaranteed_sessions > 0)
    AND (scope_type = 'Project' OR (max_sessions IS NOT NULL AND guaranteed_sessions IS NULL))
    AND (max_sessions IS NOT NULL OR guaranteed_sessions IS NOT NULL)
    AND (max_sessions IS NULL OR guaranteed_sessions IS NULL OR guaranteed_sessions <= max_sessions)
  SQL

  def up
    add_column :session_concurrency_limits, :guaranteed_sessions, :integer
    add_column :session_concurrency_limits, :set_before_split, :boolean, null: false, default: false
    change_column_null :session_concurrency_limits, :max_sessions, true

    remove_check_constraint :session_concurrency_limits, name: "valid_session_scope_limit"
    add_check_constraint :session_concurrency_limits, NEW_CHECK, name: "valid_session_scope_limit"

    execute <<~SQL.squish
      UPDATE session_concurrency_limits
      SET guaranteed_sessions = max_sessions, set_before_split = TRUE
      WHERE scope_type = 'Project'
    SQL
  end

  # A guarantee-only row has no number of its own to fall back to; it was a
  # floor with no cap, and the old shape cannot say that, so it goes.
  def down
    execute "DELETE FROM session_concurrency_limits WHERE max_sessions IS NULL"

    remove_check_constraint :session_concurrency_limits, name: "valid_session_scope_limit"
    add_check_constraint :session_concurrency_limits, OLD_CHECK, name: "valid_session_scope_limit"

    change_column_null :session_concurrency_limits, :max_sessions, false
    remove_column :session_concurrency_limits, :set_before_split
    remove_column :session_concurrency_limits, :guaranteed_sessions
  end
end
