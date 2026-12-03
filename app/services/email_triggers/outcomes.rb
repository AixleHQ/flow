# frozen_string_literal: true

module EmailTriggers
  # What became of each accepted email under Recent emails, read from its
  # event's dispatches (docs/design/email-triggers.md §3): it started a run, or
  # a follow-up run took it up; it arrived while a run worked on the thread; no
  # trigger's filter matched it; or its run did not start.
  module Outcomes
    Outcome = Struct.new(:status, :workflow_run_id)

    module_function

    # Keyed by EmailMessage id; an email that was dropped or sent has none.
    def call(messages)
      accepted = messages.select { |message| message.inbound? && message.status == "accepted" && message.trigger_event_id }
      dispatches = TriggerDispatch.where(trigger_event_id: accepted.map(&:trigger_event_id)).to_a
      followed_up = TriggerDispatch.where(id: dispatches.filter_map { |dispatch| dispatch.detail.to_h["into"] }).index_by(&:id)
      by_event = dispatches.group_by(&:trigger_event_id)
      accepted.to_h { |message| [ message.id, outcome(by_event.fetch(message.trigger_event_id, []), followed_up) ] }
    end

    def outcome(dispatches, followed_up)
      return Outcome.new("filtered") if dispatches.empty?

      run_id = dispatches.lazy.filter_map { |dispatch| dispatch.workflow_run_id || followed_up[dispatch.detail.to_h["into"]]&.workflow_run_id }.first
      return Outcome.new("started", run_id) if run_id
      return Outcome.new("joined") if dispatches.any? { |dispatch| joined?(dispatch) }

      Outcome.new("not_started")
    end

    def joined?(dispatch)
      dispatch.status == "matched" ||
        [ TriggerSupport::SKIP_IN_PROGRESS, TriggerSupport::COALESCED ].include?(dispatch.detail.to_h["reason"])
    end
  end
end
