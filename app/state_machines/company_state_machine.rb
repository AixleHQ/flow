# frozen_string_literal: true

module CompanyStateMachine
  extend ActiveSupport::Concern

  included do
    include AASM
    include StateEventConcern

    aasm :state do
      state :active, initial: true
      state :suspended
      state :archived
      # Nobody can enter it, and it is destroyed once Company#deletion_due_at
      # passes (Companies::Purge). Restored with `activate` until then.
      state :pending_deletion

      event :suspend do
        transitions from: :active, to: :suspended
      end

      event :activate do
        transitions from: %i[suspended archived pending_deletion], to: :active
      end

      event :archive do
        transitions from: %i[active suspended], to: :archived
      end

      event :schedule_deletion do
        transitions from: %i[active suspended archived], to: :pending_deletion
      end
    end
  end
end
