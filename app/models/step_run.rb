# frozen_string_literal: true

class StepRun < ApplicationRecord
  extend Enumerize
  # The runner this step run launches on, frozen when it is created (DESIGN.md §3.3):
  # the step's own runner, else the run's. Null is hosted.
  include RunnerReference

  belongs_to :workflow_run, counter_cache: true
  belongs_to :step
  belongs_to :terminal_session, optional: true
  belongs_to :workflow_version, class_name: "EntityVersion", optional: true

  has_many :sub_step_runs, dependent: :destroy
  has_many :produced_workflow_run_assets, class_name: "WorkflowRunAsset", foreign_key: :produced_by_step_run_id,
                                         dependent: :nullify, inverse_of: :produced_by_step_run

  enumerize :state, in: %i[pending running waiting_input suspended completed failed skipped cancelled], default: :pending,
                    predicates: true, scope: true

  broadcasts_to :workflow_run, on: :update
  after_update :resolve_awaiting_decision, if: -> { saved_change_to_state? && state.in?(ENDED_STATES) }

  scope :ordered, -> { joins(:step).order("steps.position ASC") }

  # A step that has not ended: waiting to start, running, waiting for input, or
  # suspended with its session until someone restores it (Sessions::Suspension).
  UNFINISHED_STATES = %w[pending running waiting_input suspended].freeze
  scope :unfinished, -> { where(state: UNFINISHED_STATES) }
  ENDED_STATES = %w[completed failed skipped cancelled].freeze
  # Completed or skipped: nothing left for the agent to do on it.
  scope :done, -> { where(state: %w[completed skipped]) }

  HISTORY_ERROR_LIMIT = 2_000

  # What WorkflowService#fail_active_step_runs writes on the steps a failed run leaves
  # behind.
  FAILED_IN_FLIGHT = "Run failed while this step was in flight"
  NOT_REACHED = "The run failed before this step started"
  # Written by WorkflowExecutionWorkflow as a literal: workflow code loads no models,
  # and changing the text there needs a Temporal patch for recorded histories.
  SKIPPED_AFTER_FAILURE = "Skipped after failure (on_failure: skip)"

  # A retry is a new step run of the same step. It carries the tally — which
  # attempt it is and what the earlier ones failed with — so get_step_run can
  # tell an agent or a person more than "failed".
  def self.next_attempt!(workflow_run:, step:)
    earlier = workflow_run.step_runs.where(step: step).order(:id).to_a
    # The retry runs where the attempt before it did, whatever the step names now.
    workflow_run.step_runs.create!(step: step, state: :pending, retry_count: earlier.size,
                                   runner_id: earlier.empty? ? runner_id_for(workflow_run, step) : earlier.last.runner_id,
                                   error_history: earlier.filter_map(&:history_entry))
  end

  # Where a step run of this step starts: the step's own runner, else the run's.
  def self.runner_id_for(workflow_run, step)
    step.runner_id || workflow_run.runner_id
  end

  # RunnerReference: the run's own project, the way WorkflowRun reads it.
  def runner_project = workflow_run&.project

  # The tenant columns the run already holds, so a list that renders the badge loads no project.
  def runner_tenant_ids = [ workflow_run&.workflow&.company_id, workflow_run&.project_id ]

  # Where the runner of this step run is changed, for a refusal's message: on the
  # step when the step names it, otherwise on the workflow (or in the launch).
  def runner_pick_from
    runner_id.present? && runner_id != workflow_run.runner_id ? "on the step" : "on the workflow"
  end

  def history_entry
    return if error_message.blank?

    { "step_run_id" => id, "state" => state.to_s, "error_category" => error_category,
      "error" => error_message.truncate(HISTORY_ERROR_LIMIT), "at" => (completed_at || updated_at)&.iso8601 }.compact
  end

  # From the step's session leaving the admission queue to the step's end. The
  # step is marked running before its session is even created, so its own
  # started_at includes the wait for a slot.
  def execution_seconds
    started = terminal_session&.started_at
    return unless started && completed_at

    seconds = (completed_at - started).round
    seconds unless seconds.negative?
  end

  def mark_running!
    update!(state: :running, started_at: Time.current, error_message: nil)
  end

  def mark_waiting!
    update!(state: :waiting_input)
  end

  def mark_suspended!
    update!(state: :suspended)
  end

  # The sessions this step ran in, newest first: its current one and the suspended
  # ones each Restore continued (TerminalSession#restored_from_session).
  def session_history
    sessions = []
    session = terminal_session
    while session && sessions.size < 50
      sessions << session
      session = session.restored_from_session
    end
    sessions
  end

  def mark_completed!
    update!(state: :completed, completed_at: Time.current)
  end

  def mark_failed!(message = nil, error_category: nil)
    update!(state: :failed, completed_at: Time.current, error_message: message,
            error_category: error_category&.to_s)
  end

  # The step failed and its `on_failure: skip` let the run go on without it.
  def skipped_after_failure?
    skipped? && skip_reason == SKIPPED_AFTER_FAILURE
  end

  def mark_skipped!(reason = nil)
    update!(state: :skipped, completed_at: Time.current, skip_reason: reason)
  end

  # `reason` is what the session died of, when something diagnosed it — a spend
  # limit, a lost node. A cancelled step with an empty error_message reads as "someone
  # clicked cancel", which is exactly the wrong thing to tell a user whose account is
  # out of credit.
  def mark_cancelled!(reason = nil)
    update!(state: :cancelled, completed_at: Time.current,
            error_message: reason.presence || error_message)
  end

  # An ended step no longer waits for anyone. The person who decided is named by
  # WorkflowService, which resolves before it changes the state.
  def resolve_awaiting_decision
    Notifications.resolve("step.awaiting_decision", subject: self)
  end

  def create_sub_step_runs!
    step.sub_steps.active.each do |sub_step|
      sub_step_runs.find_or_create_by!(sub_step: sub_step) do |ssr|
        ssr.state = :pending
      end
    end
  end

  def retryable?
    failed?
  end

  def retry_count
    self[:retry_count].to_i
  end
end
