# frozen_string_literal: true

class SessionLaunchRelay
  # How long a claim is somebody's to finish. Claiming commits before the
  # preflight and the Temporal start, so for this long an admission can be
  # `claimed` with no execution behind it yet and still be perfectly healthy —
  # a dispatcher is simply mid-launch. Anything reading launch state has to
  # honour the lease (SessionAdmissionReconciler does), or it reaps live
  # launches; anything past it is fair to take over, because the process that
  # held it is gone.
  CLAIM_LEASE = 2.minutes
  # A launch still failing after this many claims (~20 minutes at the lease
  # cadence) is failed with its last error, which frees its slot; retrying it
  # forever held the slot forever.
  MAX_LAUNCH_ATTEMPTS = 10

  def self.drain(limit: 100)
    SessionAdmissionService.drain!(limit: limit)
    SessionAdmission.occupied.where(launch_state: %w[pending claimed], stop_requested_at: nil)
      .where("claimed_at IS NULL OR claimed_at <= ?", CLAIM_LEASE.ago).order(:id).limit(limit).each do |admission|
      dispatch(admission)
    end
  end

  def self.dispatch(admission)
    claim = SecureRandom.uuid
    session = nil
    start_attempted = false
    exhausted = false
    SessionAdmissionService.transaction do
      admission.reload.lock!
      return if admission.released_at || admission.stop_requested_at
      return if admission.launch_state == "acknowledged"
      return if admission.claimed_at && admission.claimed_at > CLAIM_LEASE.ago
      session = admission.terminal_session
      SessionAdmissionService.ensure_run_active!(session)
      exhausted = admission.launch_attempts >= MAX_LAUNCH_ATTEMPTS
      unless exhausted
        admission.update!(launch_state: "claimed", claimed_at: Time.current, claim_token: claim,
                          launch_attempts: admission.launch_attempts + 1)
      end
    end
    return abandon(admission, session) if exhausted

    SessionService.revalidate_admission!(session, refresh_tokens: true)
    start_attempted = true
    result = TemporalService.start_workflow(
      TemporalWorkflowRegistry.container_workflow_v2,
      { session_id: session.id, admission_id: admission.id, permit_token: admission.permit_token, manifest: session.strategy.build_manifest },
      id: session.workflow_id, execution_timeout: TerminalSession::WORKFLOW_TIMEOUT, reject_duplicate: true
    )
    raise result[:error].to_s unless result[:ok]

    SessionAdmissionService.transaction do
      admission.reload.lock!
      next if admission.released_at || admission.claim_token != claim
      admission.update!(launch_state: "acknowledged")
      session.update!(temporal_workflow_id: session.workflow_id, temporal_run_id: result[:run_id])
    end
  rescue SessionAdmissionService::Stopped, *SessionService::PREFLIGHT_REFUSALS => e
    admission.update!(last_error: e.message)
    if session && !start_attempted
      quota_held = e.is_a?(AgentCredential::QuotaHeld)
      refused = SessionAdmissionService.transaction do
        admission.reload.lock!
        next false unless admission.claim_token == claim

        admission.update!(launch_state: "pending", claimed_at: nil)
        # The refusal has to reach the session too. Only the admission carried
        # it, and nothing on the board reads that — a step refused at the gate
        # showed up as a bare "cancelled" with an empty error, so the run's
        # owner had no way to learn that a connection needed reconnecting.
        Sessions::Lifecycle.cancel(session, error_message: e.message) unless quota_held
        true
      end
      # Failed, not cancelled: a cancelled step session cancels its whole run
      # (WorkflowExecutionWorkflowV2), and a quota stop is the run's to hand to the
      # team's next member. After the commit, so the run it wakes reads the failure.
      Sessions::Lifecycle.fail_if(session, error_message: e.message) if refused && quota_held
    end
  rescue StandardError => e
    admission.update!(last_error: "#{e.class}: #{e.message}")
    Rails.logger.warn("[SessionLaunchRelay] Admission #{admission.id}: #{e.message}")
  end

  # Fails the session with the reason it could not start; its slot is released
  # the way any stopped launch's is (SessionAdmissionReconciler, once the claim
  # lease is past and no execution exists).
  def self.abandon(admission, session)
    reason = "Could not start after #{MAX_LAUNCH_ATTEMPTS} attempts: #{admission.last_error.presence || 'no error recorded'}"
    Sessions::Lifecycle.fail(session, error_message: reason)
    Rails.logger.error("[SessionLaunchRelay] Admission #{admission.id} abandoned: #{reason}")
  end
end
