# frozen_string_literal: true

module Sessions
  # When an interactive session is suspended instead of finished, and what happens to it
  # afterwards. Design: docs/design/session-suspend-restore.md.
  #
  # A session is suspended at the end of its exec phase's signal wait (the 23-hour limit)
  # or when its owner, or an admin of its company, presses Suspend. The cleanup activity
  # decides which, takes the checkpoint (Sessions::Checkpoint) and writes `suspended`;
  # Restore starts a new session from it (Sessions::Restore); the expiry sweep finishes it
  # after RESTORE_WINDOW.
  module Suspension
    RESTORE_WINDOW = 30.days
    REMINDER_BEFORE = 3.days
    TIME_LIMIT = ContainerStrategies::AgentSessionStrategy::SIGNAL_TIMEOUT.seconds
    # How close to the limit a cleanup with nothing else asking for an end counts as the
    # limit. Every other way an interactive session ends carries an error or a finish.
    LIMIT_MARGIN = 30.minutes
    REQUESTED_KEY = "suspend_requested_at"
    # Whoever pressed Suspend on a session that is not theirs.
    REQUESTED_BY_KEY = "suspend_requested_by_id"
    ERROR_KEY = "suspend_error"
    EXPIRED_KEY = "suspend_expired"
    REMINDED_KEY = "suspend_reminded_at"

    module_function

    # An interactive workflow step too: its run waits on it by reading the step's current
    # session (WorkflowExecutionWorkflowV2), so a suspended step holds the run until it is
    # restored, and the restored session completes it.
    def supported?(session)
      return false unless session.mode == "interactive" && session.user_id.present?
      # A runner's callback proxy passes no upload to the app, only object storage's own URLs.
      return false if session.runner_id.present? && !Uploads::ContainerTransfer.signs?(SessionCheckpointUploader.storages[:cache])

      session.agent_session? || (session.workflow_step? && session.step_run.present?)
    end

    # Suspend is a company admin's too: the session keeps its files and conversation, and a
    # worker held for someone who is away goes back to the queue. Restore stays its owner's.
    def allowed?(session, user)
      return false if user.nil?

      session.user_id == user.id ||
        user.active_memberships.any? { |membership| membership.company_id == session.company_id && membership.admin? }
    end

    def possible?(session)
      session.container_up? && supported?(session)
    end

    # For a list that says which sessions `viewer` may suspend: `supported?` reads the step
    # of a live interactive one.
    def preload_for(sessions, viewer)
      steps = sessions.select do |session|
        session.workflow_step? && session.mode == "interactive" && session.container_up? && allowed?(session, viewer)
      end
      ActiveRecord::Associations::Preloader.new(records: steps, associations: :step_run).call if steps.any?
    end

    def requested?(session)
      session.metadata.to_h[REQUESTED_KEY].present?
    end

    # Nil when the owner suspended it, or the limit did.
    def requested_by(session)
      id = session.metadata.to_h[REQUESTED_BY_KEY]
      id && User.find_by(id: id)
    end

    def time_limit_reached?(session, now: Time.current)
      session.finishing_at.nil? && session.ready_at.present? && session.ready_at <= now - (TIME_LIMIT - LIMIT_MARGIN)
    end

    # Whether the cleanup that is starting ends the session by suspending it.
    def due?(session, error)
      return false if error.present? || session.cancelled? || session.failed?

      supported?(session) && (requested?(session) || time_limit_reached?(session))
    end

    def reason(session)
      requested?(session) ? "user" : "time_limit"
    end

    # When the live session will be suspended by the limit, for the warning shown before it.
    def suspends_at(session)
      return nil unless supported?(session) && session.ready_at && session.container_up?

      session.ready_at + TIME_LIMIT
    end

    def restorable?(session)
      return false unless session.suspended? && session.session_checkpoint.present?
      return false if session.restore_expires_at&.past?

      !session.workflow_step? || step_waiting_on?(session)
    end

    # The step still waits on this session: it is the step's current one, the step is
    # suspended, and its run has not ended (a Skip or a cancel moves on without it).
    def step_waiting_on?(session)
      step_run = session.step_run
      step_run.present? && step_run.suspended? && !step_run.workflow_run.ended? && !step_run.workflow_run.stopped?
    end

    # A run gets TemporalWorkflowRegistry::RUN_TIMEOUT from its start; a step it waits on
    # cannot be restored after the run has given up.
    def window_end(session, now)
      ends = now + RESTORE_WINDOW
      run = session.workflow_step? ? session.step_run&.workflow_run : nil
      return ends unless run

      [ ends, run.created_at + TemporalWorkflowRegistry::RUN_TIMEOUT.seconds - 12.hours ].min
    end
  end
end
