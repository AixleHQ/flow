# frozen_string_literal: true

module StepRunStateMachine
  extend ActiveSupport::Concern

  included do
    include AASM

    # whiny_persistence: a state that fails to save raises instead of returning false
    # unnoticed. no_direct_assignment: `state=` and `update!(state: ...)` raise
    # AASM::NoDirectAssignmentError; a state changes only through the mark_* methods.
    aasm column: :state, whiny_persistence: true, no_direct_assignment: true do
      state :pending, initial: true
      state :running
      state :suspended
      state :completed
      state :failed
      state :skipped
      state :cancelled

      event :start do
        transitions from: :pending, to: :running
      end

      event :suspend do
        transitions from: :running, to: :suspended
      end

      # A restored session, or the end of the restore window, which the run reads off
      # the step's session.
      event :resume do
        transitions from: :suspended, to: :running
      end

      event :complete do
        transitions from: %i[running suspended], to: :completed
      end

      event :fail do
        transitions from: %i[pending running suspended], to: :failed
      end

      # From failed: `on_failure: skip` marks the step failed first.
      event :skip do
        transitions from: %i[pending running suspended failed], to: :skipped
      end

      event :cancel do
        transitions from: %i[pending running suspended], to: :cancelled
      end
    end
  end

  # An ended step keeps the verdict it got first: a run cancelled while its step was
  # being completed stays cancelled. Each mark_* returns false and changes nothing on
  # one, and raises AASM::InvalidTransition for a move the table above does not have.
  def ended?
    state.to_s.in?(StepRun::ENDED_STATES)
  end

  def mark_running!
    return false if ended?

    self.started_at = Time.current
    self.error_message = nil
    start!
  end

  def mark_suspended!
    return false if ended?

    suspend!
  end

  def mark_resumed!
    return false if ended?

    resume!
  end

  def mark_completed!
    return false if ended?

    self.completed_at = Time.current
    complete!
  end

  def mark_failed!(message = nil, error_category: nil)
    return false if ended?

    assign_attributes(completed_at: Time.current, error_message: message, error_category: error_category&.to_s)
    fail!
  end

  def mark_skipped!(reason = nil)
    return false if ended? && !failed?

    assign_attributes(completed_at: Time.current, skip_reason: reason)
    skip!
  end

  # `reason` is what the session died of, when something diagnosed it — a spend
  # limit, a lost node. A cancelled step with an empty error_message reads as "someone
  # clicked cancel", which is exactly the wrong thing to tell a user whose account is
  # out of credit.
  def mark_cancelled!(reason = nil)
    return false if ended?

    assign_attributes(completed_at: Time.current, error_message: reason.presence || error_message)
    cancel!
  end
end
