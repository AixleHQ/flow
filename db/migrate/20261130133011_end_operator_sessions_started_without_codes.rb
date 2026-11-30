# frozen_string_literal: true

# From this release an operator signs in at /admin/login only, with a password and
# authentication codes (AD-19), and an impersonation passes /admin's gate on the
# strength of the operator session that started it. Every operator session and
# impersonation alive now began on a password alone, so they end here; the
# operator signs in at /admin/login again.
class EndOperatorSessionsStartedWithoutCodes < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      UPDATE user_sessions SET revoked_at = now()
      WHERE revoked_at IS NULL
        AND (impersonator_id IS NOT NULL
             OR user_id IN (SELECT id FROM users WHERE super_admin))
    SQL
  end

  def down
    # Nothing to restore: an ended session stays ended.
  end
end
