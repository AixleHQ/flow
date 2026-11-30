# frozen_string_literal: true

# A session whose project is deleted is detached and marked here; the daily purge
# (Sessions::DetachedPurge) destroys it with its logs once its runtime is released.
class AddPurgeRequestedAtToTerminalSessions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :terminal_sessions, :purge_requested_at, :datetime, if_not_exists: true
    add_index :terminal_sessions, :purge_requested_at, where: "purge_requested_at IS NOT NULL",
                                                       algorithm: :concurrently, if_not_exists: true
  end
end
