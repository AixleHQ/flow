# frozen_string_literal: true

module InternalTools
  class SessionList < Base
    include Concerns::SessionScope
    include Tools::SessionListSupport

    STATE_FILTERS = {
      "active" => %w[not_started queued running ready finishing],
      "finished" => %w[finished],
      "failed" => %w[failed],
      "all" => nil
    }.freeze

    tool do
      display_name "Session List"
      description "List the other agent sessions running in this project — what else is working " \
                  "right now, which workflow run and step each one belongs to, and what it has " \
                  "cost so far. One page at a time; active sessions, newest first, unless you ask " \
                  "otherwise: for a period's sessions pass state `all` with created_from / " \
                  "created_until, and page on while `has_more` is true. Pair with session_log to " \
                  "find out whether one of them is working or wedged. Scoped to this session's " \
                  "own project. A row with `viewable` false is a session its owner keeps private: " \
                  "it is counted, its error is left out, and session_log cannot read it."
      tags :session_supervision
      read_only
      param :state, type: :string, description: "Which sessions to list (default active).",
                    enum: STATE_FILTERS.keys
      Tools::SessionListSupport.declare_params(self, "sessions")
    end

    def execute
      state = (params[:state].presence || "active").to_s
      refusal = list_param_refusal(state: [ state, STATE_FILTERS.keys ])
      return error(refusal) if refusal

      sessions = filtered(state)
      sort = requested_sort
      page = sessions.includes(:user, :session_admission)
                     .order(sort.order(sort.column(TerminalSession)), created_at: :desc, id: :desc)
                     .limit(requested_limit).offset(requested_offset).to_a

      viewable = viewable_ids(page, supervision_owner)

      success({
        state: state,
        project_id: session.project_id,
        count: page.size,
        **page_fields(total: sessions.count, rows: page, sort: sort),
        sessions: page.map { |record| row(record, viewable: viewable.include?(record.id)) }
      }.to_json)
    end

    private

    def filtered(state)
      scope = supervision_scope.work_sessions
                               .created_from(params[:created_from]).created_until(params[:created_until])
      scope = scope.where(state: STATE_FILTERS.fetch(state)) if STATE_FILTERS.fetch(state)
      scope
    end

    # `metadata` is deliberately not returned wholesale — it carries prompts and
    # context blobs. Only the workflow linkage is useful for finding a run.
    def row(record, viewable:)
      metadata = record.metadata || {}
      {
        id: record.id,
        state: record.state,
        queued_at: record.queued_at,
        wait_reason: record.session_admission&.wait_reason,
        session_type: record.session_type,
        agent_type: record.agent_type,
        mode: record.mode,
        self: record.id == session.id,
        viewable: viewable,
        owner: record.user&.email,
        workflow_run_id: metadata["workflow_run_id"],
        step_run_id: metadata["step_run_id"],
        step_name: metadata["step_name"],
        created_at: record.created_at,
        started_at: record.started_at,
        ready_at: record.ready_at,
        finished_at: record.finished_at,
        error_message: (record.error_message if viewable),
        total_tokens: record.total_tokens,
        cost_cents: record.cost_cents
      }
    end
  end
end
