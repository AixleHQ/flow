# frozen_string_literal: true

class BoardTaskResource < ApplicationResource
  # Gates shown per task in `ci_gates`. A task normally has one or two; the cap is
  # only there so a card that was re-run all day cannot bloat the board payload.
  CI_GATE_LIMIT = 5

  # Shared shape of both gate collections below. Nested keys are camelized for the
  # web client (see `ApplicationResource#to_h`), so they are written camelCase here;
  # the agent-facing `snake_keys` payload keeps the Ruby spelling below.
  GATE_TYPE = "Array<{ id: number; gateType: string; status: string; ciStatus: string; " \
              "conclusion: string | null; " \
              "metadata: Record<string, unknown> & { repoFullName?: string; prNumber?: number; runId?: number }; " \
              "source: Record<string, unknown>; ageSeconds: number; expiresAt: string | null; " \
              "expired: boolean; diagnosticReason: string | null; createdAt: string; " \
              "resolvedAt: string | null; onPass: string | null; onFail: string | null }>"

  # One gate as the board and the agent tools see it. `age_seconds`/`expires_at`
  # make a wait legible (how long, and how much longer), `source` names the
  # repository and run/check the gate is bound to, and `diagnostic_reason` says why
  # a stale gate gave up.
  #
  # `column_names` (board column id => name, from `route_column_names`) names the
  # gate's route without a query per gate.
  def self.gate_payload(gate, now: Time.current, column_names: nil)
    {
      id: gate.id,
      gate_type: gate.gate_type.to_s,
      status: gate.status.to_s,
      ci_status: gate.ci_status,
      conclusion: gate.conclusion,
      metadata: gate.metadata,
      source: gate.source,
      age_seconds: gate.age_seconds(now),
      expires_at: gate.expires_at&.iso8601,
      expired: gate.expired?(now),
      diagnostic_reason: gate.diagnostic_reason,
      created_at: gate.created_at.iso8601,
      resolved_at: gate.resolved_at&.iso8601,
      on_pass: route_name(gate, :on_pass_column, column_names),
      on_fail: route_name(gate, :on_fail_column, column_names)
    }
  end

  def self.route_name(gate, association, column_names)
    id = gate.public_send(:"#{association}_id")
    return nil unless id

    column_names ? column_names[id] : gate.public_send(association)&.name
  end

  # Expects the tasks' gates loaded. Costs no query while no gate is routed.
  def self.route_column_names(tasks)
    ids = tasks.flat_map(&:gates).flat_map { |gate| [ gate.on_pass_column_id, gate.on_fail_column_id ] }.compact.uniq
    ids.empty? ? {} : BoardColumn.where(id: ids).pluck(:id, :name).to_h
  end

  # How many of a task's runs a card shows, newest first.
  RECENT_RUNS = 5

  attributes :id, :number, :title

  # `params[:without_description]` leaves it out (null): a card never shows it, and on a
  # board of long agent-written stories it was half of every reload. The task drawer
  # reads it from TaskDetailResource.
  typelize "string | null"
  attribute :description do |task|
    task.description unless params[:without_description]
  end

  attributes :task_type, :priority,
             :assignee_id, :assignee_team_id, :board_column_id, :position,
             :parent_task_id, :tags, :created_at, :updated_at

  typelize "string | null"
  attribute :assignee_name do |task|
    task.assignee&.name
  end

  typelize "string | null"
  attribute :assignee_team_name do |task|
    task.assignee_team&.name
  end

  typelize :boolean
  attribute :archived do |task|
    task.archived?
  end

  typelize :number
  attribute :comments_count do |task|
    task.has_attribute?(:comments_count) ? task[:comments_count].to_i : task.task_comments.size
  end

  typelize :number
  attribute :children_count do |task|
    task.has_attribute?(:children_count) ? task[:children_count].to_i : task.child_tasks.size
  end

  typelize :number
  attribute :assets_count do |task|
    task.has_attribute?(:assets_count) ? task[:assets_count].to_i : task.task_assets.size
  end

  typelize "Array<{ id: number; state: string; createdAt: string; durationSeconds?: number | null; errorMessage?: string | null; " \
           "wait?: { cause: string | null; position: number; workers: number | null; projectMax: number | null } | null }>"
  # A list caller passes `params[:recent_runs]` (WorkflowRun.recent_by_task) so a page
  # loads RECENT_RUNS runs per card instead of each task's whole run history.
  attribute :recent_workflow_runs do |task|
    runs = if params[:recent_runs]
      params[:recent_runs].fetch(task.id, [])
    else
      task.workflow_runs.sort_by(&:created_at).last(RECENT_RUNS).reverse
    end
    waiting = params[:waiting_runs] || WorkflowRun.waiting_for_slot_ids(runs.map(&:id))
    waits = params[:run_waits] || {}
    runs.map do |run|
      { id: run.id, state: run.displayed_state(waiting.include?(run.id)), created_at: run.created_at.iso8601,
        duration_seconds: run.execution_seconds, error_message: run.failure_reason&.humanize, wait: waits[run.id] }
    end
  end

  BUDGET_ENTRY_TYPE = "{ label: string; measure: \"time\" | \"cost\" | \"tokens\" | \"runs\"; spent: number; limit: number; " \
                      "amounts: string; ratio: number; source: \"inherited\" | \"overridden\" | \"own\"; usedUp: boolean }"

  # Null when the task has no effective limit. The frontend hides it unless
  # `features.taskBudgets` is on.
  typelize "{ nearest: #{BUDGET_ENTRY_TYPE}; usedUp: { label: string; workflowName: string | null } | null; entries: Array<#{BUDGET_ENTRY_TYPE}> } | null"
  attribute :budget do |task|
    task.budget_status
  end

  typelize GATE_TYPE
  attribute :pending_gates do |task|
    gates = if task.association(:gates).loaded?
      task.gates.select(&:pending?)
    else
      task.pending_gates
    end

    gates.map { |gate| BoardTaskResource.gate_payload(gate, column_names: params[:column_names]) }
  end

  # The task's CI story, newest first: what is still pending, what passed, what
  # failed, and what went stale because no provider verdict could be obtained.
  # `pending_gates` alone cannot say any of that — a gate leaves it the moment it
  # stops blocking, which is exactly when the outcome becomes interesting.
  typelize GATE_TYPE
  attribute :ci_gates do |task|
    task.gates
        .select(&:ci?)
        .sort_by(&:created_at)
        .reverse
        .first(CI_GATE_LIMIT)
        .map { |gate| BoardTaskResource.gate_payload(gate, column_names: params[:column_names]) }
  end
end
