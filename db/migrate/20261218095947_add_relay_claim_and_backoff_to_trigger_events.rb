# frozen_string_literal: true

class AddRelayClaimAndBackoffToTriggerEvents < ActiveRecord::Migration[8.1]
  def change
    add_column :trigger_events, :relay_claimed_at, :datetime
    add_column :trigger_events, :next_attempt_at, :datetime
  end
end
