# frozen_string_literal: true

module Triggers
  # One run per subject per workflow at a time, for sources whose events keep
  # arriving about the same thing: a pull request, an email thread. An event
  # arriving while a run works on its subject is skipped with `skip_reason`, and
  # when that run ends the events skipped meanwhile start one more run, for the
  # latest of them (docs/design/pull-request-triggers.md §6.2).
  module SubjectRuns
    module_function

    # Locks the workflow and subject, so two events arriving together agree on
    # which one starts.
    def in_progress?(workflow_id:, source:, subject:)
      lock!(workflow_id, source, subject)
      active_runs(workflow_id, source, subject).exists?
    end

    # The dispatch to fire for what was skipped while `run` worked on the
    # subject, or nil.
    def follow_up_dispatch(run, source:, subject:, skip_reason:, coalesced:)
      ActiveRecord::Base.transaction do
        lock!(run.workflow_id, source, subject)
        next if active_runs(run.workflow_id, source, subject).exists?

        skipped = skipped_while(run, source, subject, skip_reason).order(:updated_at, :id).to_a
        latest = skipped.pop
        next unless latest

        skipped.each { |dispatch| dispatch.update!(detail: { "reason" => coalesced, "into" => latest.id }) }
        latest.update!(status: "matched", detail: { "follows_run" => run.id, "events" => skipped.size + 1 })
        latest
      end
    end

    def active_runs(workflow_id, source, subject)
      TriggerDispatch.joins(:trigger_event, :workflow_run)
                     .where(status: "started", trigger_events: { subject: subject, source: source },
                            workflow_runs: { workflow_id: workflow_id })
                     .merge(WorkflowRun.active)
    end

    # Skipped once the run's first session started (else since it was created).
    # What arrived before, the run read with the rest. A dispatch skipped again
    # after a follow-up lost a race is re-stamped, so the run that beat it takes it up.
    def skipped_while(run, source, subject, skip_reason)
      TriggerDispatch.joins(:trigger_event, :trigger_binding)
                     .where(status: "skipped", trigger_events: { subject: subject, source: source },
                            trigger_bindings: { workflow_id: run.workflow_id })
                     .where("trigger_dispatches.detail ->> 'reason' = ?", skip_reason)
                     .where(trigger_dispatches: { updated_at: (run.execution_started_at || run.created_at).. })
    end

    def lock!(workflow_id, source, subject)
      ActiveRecord::Base.connection.execute(
        ActiveRecord::Base.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))",
                                                "#{source}-runs:#{workflow_id}:#{subject}" ])
      )
    end
  end
end
