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

  def ended?
    state.to_s.in?(StepRun::ENDED_STATES)
  end

  # A retried PrepareStepActivity finds its step already running.
  def mark_running!
    locked_transition(:start, unless_in: :running) do
      self.started_at = Time.current
      self.error_message = nil
    end
  end

  def mark_suspended!
    locked_transition(:suspend)
  end

  def mark_resumed!
    locked_transition(:resume)
  end

  def mark_completed!
    locked_transition(:complete) { self.completed_at = Time.current }
  end

  def mark_failed!(message = nil, error_category: nil)
    locked_transition(:fail) do
      assign_attributes(completed_at: Time.current, error_message: message, error_category: error_category&.to_s)
    end
  end

  def mark_skipped!(reason = nil)
    locked_transition(:skip) { assign_attributes(completed_at: Time.current, skip_reason: reason) }
  end

  # `reason` is what the session died of, when something diagnosed it — a spend
  # limit, a lost node. A cancelled step with an empty error_message reads as "someone
  # clicked cancel", which is exactly the wrong thing to tell a user whose account is
  # out of credit.
  def mark_cancelled!(reason = nil)
    locked_transition(:cancel) { assign_attributes(completed_at: Time.current, error_message: reason.presence || error_message) }
  end

  private

  # An ended step keeps the verdict it got first: a run cancelled while its step was
  # being completed stays cancelled. The state is read under the row lock, so a caller
  # holding a copy loaded before the other verdict still sees it. A mark that comes too
  # late returns false and changes nothing; a move the table lacks on a step that has
  # not ended is a bug and raises AASM::InvalidTransition.
  def locked_transition(event, unless_in: nil)
    with_lock do
      if aasm.current_state == unless_in || (ended? && !aasm.may_fire_event?(event))
        false
      else
        yield if block_given? && aasm.may_fire_event?(event)
        aasm.fire!(event)
      end
    end
  end
end
