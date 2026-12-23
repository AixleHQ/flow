# frozen_string_literal: true

module WorkflowRunStateMachine
  extend ActiveSupport::Concern

  included do
    include AASM

    aasm column: :state, whiny_persistence: true, no_direct_assignment: true do
      state :pending, initial: true
      state :running
      state :paused
      state :completed
      state :failed
      state :cancelled

      event :start do
        transitions from: :pending, to: :running, after: %i[on_started announce_running]
      end

      event :pause do
        transitions from: :running, to: :paused
      end

      event :resume do
        transitions from: :paused, to: :running, after: :resolve_login_pause
      end

      event :complete, after: :record_budget_spend do
        transitions from: %i[running paused], to: :completed, after: %i[on_completed announce_completed notify_completed]
      end

      event :fail, after: :record_budget_spend do
        transitions from: %i[running paused], to: :failed, after: %i[on_completed announce_failed notify_failed]
      end

      # A run that never ran, so it never starts: its runner cannot take it
      # (WorkflowService.fail_on_runner_refusal), or its execution crashed before
      # it could mark the run running (WorkflowRun#fail_with_reason!).
      event :fail_before_start, after: :record_budget_spend do
        transitions from: :pending, to: :failed, after: %i[on_completed announce_failed notify_failed]
      end

      event :cancel, after: :record_budget_spend do
        transitions from: %i[pending running paused], to: :cancelled, after: %i[on_cancelled announce_cancelled resolve_open_actions]
      end
    end

    prepend LockedEvents
  end

  # A run that has ended keeps the outcome it got first: a cancel that loaded the run
  # before it completed must not overwrite it. The row lock rereads the state, so a
  # late event returns false and runs none of its callbacks; a move the table lacks on a
  # run that has not ended is a bug and still raises AASM::InvalidTransition.
  module LockedEvents
    %i[start pause resume complete fail fail_before_start cancel].each do |event|
      define_method(:"#{event}!") do |*args, **kwargs|
        with_lock do
          if ended? && !aasm.may_fire_event?(event)
            false
          else
            super(*args, **kwargs)
          end
        end
      end
    end
  end

  private

  def on_started
    update_column(:started_at, Time.current)
  end

  def on_completed
    update_column(:completed_at, Time.current)
  end

  def on_cancelled
    update_column(:completed_at, Time.current)
  end

  # On the transition rather than in WorkflowService.fail, because that is not
  # the only way a run ends up failed — the stale-run sweeper fails the record straight
  # (`WorkflowRun#fail_with_reason!`), and a run reaped as stale is precisely the kind of
  # failure nobody is watching for.
  def announce_running = announce_transition("running")
  def announce_completed = announce_transition("completed")
  def announce_failed = announce_transition("failed")
  def announce_cancelled = announce_transition("cancelled")

  # Every run that ends tells its owner, whoever ended it; the kind depends on who started it
  # (docs/design/notifications.md, D6).
  def notify_completed = notify_ended(source.to_s == "trigger" ? "run.finished.trigger" : "run.finished.mine")
  def notify_failed = notify_ended(source.to_s == "trigger" ? "run.failed.trigger" : "run.failed.mine")

  def notify_ended(kind)
    resolve_open_actions
    Notifications.publish(kind, subject: self, project: project)
  end

  # Runs after the new state is written (an event's own `after`, not a transition's), so the
  # recompute sees this run as ended; the run's end and the stored spend commit together.
  def record_budget_spend = TaskBudgets::SpendRecorder.record_run!(self)

  def resolve_login_pause
    Notifications.resolve("run.paused_on_login", subject: self, resolution: "resumed")
  end

  def resolve_open_actions
    Notifications.resolve("run.paused_on_login", subject: self)
    Notifications.resolve("step.awaiting_decision", subject: step_runs.to_a)
  end

  # The shared run-transition seam (Triggers::ORIGIN_REPORTERS): one job per
  # dispatch that started this run.
  def announce_transition(transition)
    TriggerDispatch.where(workflow_run_id: id).pluck(:id).each do |dispatch_id|
      Triggers.announce(dispatch_id, transition)
    end
  rescue StandardError => e
    Rails.logger.error("[WorkflowRun] Failed to announce #{transition} for run ##{id}: #{e.message}")
  end
end
