# frozen_string_literal: true

class StepRunResource < ApplicationResource
  attributes :id, :step_id, :state, :step_note, :error_message, :error_category, :skip_reason,
             :terminal_session_id, :started_at, :completed_at, :runner_id

  # Where the step ran or will run (DESIGN.md §3.3, §11): null is hosted, or, with `runner_id`
  # set, a runner outside the record's tenant, which is never serialized.
  typelize "RunnerBadge | null"
  attribute :runner do |sr|
    (runner = sr.owned_runner) && RunnerBadgeResource.new(runner).to_h
  end

  # The workflow version this step launched with — null for a step that has not
  # launched, or that launched before version history existed.
  typelize "number | null"
  attribute :workflow_version_number do |sr|
    sr.workflow_version&.number
  end

  typelize :string?
  attribute :step_name do |sr|
    sr.step&.name
  end

  typelize :number?
  attribute :step_position do |sr|
    sr.step&.position
  end

  typelize :boolean
  attribute :allow_non_interactive do |sr|
    sr.step&.allow_non_interactive || false
  end

  typelize "number[]"
  attribute :depends_on_step_ids do |sr|
    sr.step&.depends_on_step_ids || []
  end

  typelize "string[]"
  attribute :depends_on_names do |sr|
    map = params[:step_name_map] || {}
    (sr.step&.depends_on_step_ids || []).filter_map { |did| map[did] }
  end

  typelize :string?
  attribute :terminal_session_state do |sr|
    sr.terminal_session&.state
  end

  # The step is marked running before its session is created, so `started_at`
  # includes the wait for a slot; the card times the step from its session's start.
  typelize "string | null"
  attribute :execution_started_at do |sr|
    sr.terminal_session&.started_at
  end

  # The session card inside a run reports the same four numbers the list row
  # does, so a run reads as the sum of its sessions rather than as a black box.
  typelize :string?
  attribute :agent_type do |sr|
    sr.terminal_session&.agent_type
  end

  typelize :number
  attribute :total_tokens do |sr|
    sr.terminal_session&.total_tokens.to_i
  end

  typelize :number
  attribute :cost_cents do |sr|
    sr.terminal_session&.cost_cents.to_i
  end

  typelize :string?
  attribute :initial_prompt do |sr|
    sr.terminal_session&.initial_prompt
  end

  typelize :string?
  attribute :websocket_url do |sr|
    ts = sr.terminal_session
    # Gated on `ready?`, not the looser `active?` — the container only registers
    # its traefik route inside `exec`, which is what flips the session to
    # "ready". Handing out the URL any earlier (e.g. "not_started"/"running")
    # points the terminal at a route that doesn't exist yet and it 404s.
    next nil unless ts&.route_token.present? && ts.ready?
    next nil unless ts.visible_to?(params[:viewer])

    surface = owned_by_viewer?(ts) ? "tty" : "view"
    ContainerTicket.append("#{ContainerAddress.ws_base(ts.route_token)}/t/#{ts.route_token}/#{surface}/ws",
                           user: params[:viewer], session: ts)
  end

  # The terminal is up but its owner keeps live sessions to themselves, so
  # `websocket_url` stays nil for good — not just until the container is ready.
  typelize :boolean
  attribute :live_view_private do |sr|
    ts = sr.terminal_session
    ts&.route_token.present? && ts.ready? && !ts.visible_to?(params[:viewer])
  end

  typelize :string?
  attribute :upload_url do |sr|
    ts = sr.terminal_session
    next nil unless ts&.route_token.present? && ts.ready?
    next nil unless owned_by_viewer?(ts)

    ContainerTicket.append("#{ContainerAddress.http_base(ts.route_token)}/t/#{ts.route_token}/upload",
                           user: params[:viewer], session: ts)
  end

  typelize :string?
  attribute :ide_url do |sr|
    ts = sr.terminal_session
    next nil unless ts&.route_token.present? && ts.ready?
    next nil if ts.mode == "non_interactive"
    # The IDE is a shell in the owner's container; nobody else gets it.
    next nil unless owned_by_viewer?(ts)

    http_base = ContainerAddress.http_base(ts.route_token)
    vscode_params = { folder: "/workspace", skipWelcome: "true" }
    token = ts.metadata&.dig("vscode_token")
    vscode_params[:tkn] = token if token.present?
    vscode_url = "#{http_base}/t/#{ts.route_token}/ide/?#{vscode_params.to_query}"

    ContainerTicket.append("#{http_base}/t/#{ts.route_token}/fs/preload?#{{ to: vscode_url }.to_query}",
                           user: params[:viewer], session: ts)
  end

  # == Suspend and restore (Sessions::Suspension) ==

  # The owner of the step's live interactive session may suspend it, and a company admin.
  typelize :boolean
  attribute :suspendable do |sr|
    ts = sr.terminal_session
    ts.present? && Sessions::Suspension.allowed?(ts, params[:viewer]) && Sessions::Suspension.possible?(ts)
  end

  typelize :boolean
  attribute :session_owned_by_viewer do |sr|
    sr.terminal_session.present? && owned_by_viewer?(sr.terminal_session)
  end

  # A suspended step its session's owner can restore, and until when.
  typelize :boolean
  attribute :restorable do |sr|
    ts = sr.terminal_session
    sr.suspended? && ts.present? && owned_by_viewer?(ts) && Sessions::Suspension.restorable?(ts)
  end

  typelize "string | null"
  attribute :restore_expires_at do |sr|
    sr.suspended? ? sr.terminal_session&.restore_expires_at : nil
  end

  # Every session the step ran in, newest first: more than one once it was suspended
  # and restored.
  typelize "number[]"
  attribute :session_ids do |sr|
    sr.terminal_session&.restored_from_session_id ? sr.session_history.map(&:id) : Array(sr.terminal_session_id)
  end

  typelize "SubStepRun[]"
  attribute :sub_step_runs do |sr|
    sr.sub_step_runs
      .sort_by { |ssr| ssr.sub_step&.position || 0 }
      .map { |ssr| SubStepRunResource.new(ssr).to_h }
  end

  private

  def owned_by_viewer?(session)
    params[:viewer].present? && session.user_id == params[:viewer].id
  end
end
