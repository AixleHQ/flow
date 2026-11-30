# Tool usage in the task Analytics tab (#293)

Status: proposed. Phase 1 (platform tools) is the implementation of this design; phase 2
(agent built-in tools and other MCP servers) is specified here and built in a later task.

## 1. Overview

The Analytics tab of a board task (`TaskDetailSidebar`, tab `statistics`) shows cost, tokens,
time, waits and a per-workflow breakdown. It does not show which tools the agents used.
Almost nothing records a tool call today:

- `Tools::MCPRequestHandler` logs only failures, to the Rails log.
- `tool_results` exists only for container tools, and holds their output (kept for
  `tool_results.retention_days`).
- `pull_request_operations` and `tracker_operations` record only their own tools.
- An agent's built-in tools (shell, file reads and edits) appear only in each runtime's own
  telemetry, which `UsageStatistics::Accumulator` reduces to tokens and cost.

This design adds a per-session tool counter, filled on the MCP request path, and a table in
the Analytics tab: for each tool, calls, errors and total duration, for each stage and for the
whole task. A stage is the workflow of a run and, within it, the step. That is the axis of
`workflowBreakdowns`.

No argument and no result of a call is stored.

## 2. Approach

### 2.1 Storage: per-session counters, not event rows

| | Event rows | Per-session counters (chosen) |
| --- | --- | --- |
| Row count | one per call; a long agent session makes thousands | one per session and tool; bounded by the tools a session can call |
| Retention | needs a prune job and a policy | none: rows go with the session (`ON DELETE CASCADE`) |
| Write | insert | one upsert that increments (the `UsageStatistics::Accumulator` pattern) |
| Read | aggregate over many rows | aggregate over a few rows per step |
| Lost | nothing | the time and order of single calls (only first and last call time kept) |

The description asks for calls, errors and duration per tool and stage. Nothing in it needs
a single call, so counters win. The write never reads the row back: it is
`INSERT … ON CONFLICT (terminal_session_id, source, tool_name) DO UPDATE SET calls = calls +
EXCLUDED.calls …`, so PostgreSQL serialises concurrent calls on the unique index and no code
reads, changes and writes back a growing array. (`Accumulator` still appends to
`usage_statistics.events_data` with `||` inside SQL; this design has no array column at all.)

**Expected volume.** A session holds at most one row per tool it is entitled to (or is refused), a subset of the
platform's registered tools. The table grows with the number of sessions times that, a small fraction of
`terminal_sessions`' growth, and is removed with them. No separate retention job.

### 2.2 Where a call is recorded

Every platform tool call reaches the session endpoint through `MCPController#handle` →
`Tools::MCPRequestHandler#call`, which builds a stateless `MCP::Server` per request. The tool
bodies are defined in three places in the handler:

- `define_tool` (registry and custom tools, through `CallExecutor.execute`),
- `publishable_builder_tool` (the Builder toolset),
- `define_unavailable_tool` (a tool the session is entitled to but whose integration is
  disconnected; it answers with the remedy as an in-band error).

A call the gem never hands to a block is a protocol error. The one that matters is a name
outside the session's entitlement (`tool not found`).

**Chosen: record in the three tool bodies, and detect refusals by peeking at the body.**

- A new service, `SessionToolStats::Recorder` (`app/services/session_tool_stats/recorder.rb`),
  is called from the bodies. `Recorder.track(session:, tool_name:) { … }` times the block with
  `Process.clock_gettime(Process::CLOCK_MONOTONIC)` and records the outcome:
  - `succeeded`: the block returned and the result's `exit_code` is `0`;
  - `failed`: the block raised (the exception is re-raised after recording, so the existing
    `rescue StandardError` in the body still answers), or `exit_code` is not `0`, or the tool
    is entitled but disconnected (`define_unavailable_tool`).
- `MCPRequestHandler#call` records `refused` for each `tools/call` whose name is not among the
  tools the request served and is not the disconnected remedy target. The handler already
  peeks at the body for `disconnected_call_target`; the peek is generalised to return every
  `tools/call` name in the body (a single message or a batch array).
- Container tools (`execution_mode.container?`) return `exit_code: 0` with an `execution_id`
  when they are dispatched. Their call is recorded as `succeeded` at dispatch, with the
  dispatch duration. The container run's own result stays in `tool_results`. This is stated
  in the tab's help text.

Alternatives considered:

- **The gem's instrumentation callback** (`MCP::Configuration#instrumentation_callback`).
  It would cover every outcome without a peek, but it is configured on the gem's
  configuration object, was not checked here against the 1.11 source, and would tie the recorder to gem internals
  (this repo's comments already track a handshake change in 1.2.0). The implementation does
  not rely on it. If the
  developer finds in a spike that it is stable for 1.11, the recorder's interface does not
  change: only the call sites move.
- **A Rack middleware or `append_info_to_payload`.** It sees the request, not the outcome of
  one call inside a batch, and `append_info_to_payload` runs in an `ensure` after the tool
  has run (`MCPController#rpc_log_fields` says why it must not raise).
- **Reading the log stream.** Not durable, no tenant boundary.

**Not counted:** a call the gem rejects before a body runs for invalid arguments (JSON-RPC
`-32602`). The arguments are the agent's mistake, the tool never ran, and the gem gives no
hook that carries the name without relying on its internals. Documented in the tab's help
text.

### 2.3 Cost on the request path and failure of the write

- **Cost.** One statement per call, on a unique index, after the tool has finished. A tool
  call already costs several queries (session lookup, entitlement, tool build); the increment
  is one more round trip, expected well under 1 ms against the database. Tool calls of one
  session are mostly sequential, so row-lock contention on the same counter is rare; parallel
  calls of the same tool queue on the row lock for the length of one statement.
- **Inline, not a job.** Enqueuing a Solid Queue job is also a database write, so a job adds a
  write, a worker round trip and a loss window without removing the cost from the request.
- **Failure.** `Recorder` rescues `StandardError` around the whole write, logs a warning
  (`[SessionToolStats] …`, class and message only) and returns. It runs after the result is
  known and never changes it: a failed write cannot fail, retry or delay-beyond-one-statement
  a tool call. This follows `BestEffortBroadcast` (loss acceptable, logged, swallowed). A
  statement timeout on the write is set with `SET LOCAL statement_timeout` inside a
  `transaction(requires_new: true)` of two seconds so a stuck lock cannot hold the request.
- The raw `exec_update` clears the query cache afterwards, as `Accumulator#record` does.
- Counts are therefore a best-effort lower bound under a database fault. The acceptance test
  ("counts equal the calls made") holds when writes succeed.

### 2.4 Which runtimes and tools (description point 2)

**Platform tools are required and are the whole of phase 1.** They are served by our endpoint,
so the server sees every call, with the same shape for every runtime.

For agent built-in tools and other MCP servers the platform depends on each runtime's
telemetry. `docs/design/agent-telemetry.md` lists what each runtime sends. That stream exists
only for a session with **full telemetry** (`TerminalSession#full_telemetry?`: the project is
exported to Aixle Insights). So phase 2 covers those sessions only.

| Runtime | Names tool calls? | Source | Proposal |
| --- | --- | --- | --- |
| Claude Code | yes: `claude_code.tool_result` log event with `tool_name`, `success`, `duration_ms`; documented in its monitoring page. User-configured MCP tools show as `mcp_tool` unless `OTEL_LOG_TOOL_DETAILS=1`, which Flow sets with full telemetry; then `tool_parameters` carries `mcp_server_name` and `mcp_tool_name` | OTLP logs | include: built-in tools and other MCP servers |
| Gemini CLI | yes: `gemini_cli.tool_call` log event with `function_name`, `success`, `duration_ms`, `tool_type` (`native` or `mcp`), `mcp_server_name`; documented in its telemetry page | OTLP logs | include |
| Cursor CLI | yes: `preToolUse` / `postToolUse` / `postToolUseFailure` hook events carry tool, duration and failure; verified live 2026-11-13 (`agent-telemetry.md` §3) | hook log records | include |
| Kiro CLI | `PreToolUse` / `PostToolUse` hook events carry the tool name, but its tool hooks were not seen live (the account had no quota) | hook log records | exclude until verified live |
| Antigravity CLI | `PreToolUse` / `PostToolUse` carry the tool name and error; the event name moves into the payload from 1.5.4 | hook log records | exclude: the format is still changing |
| Codex CLI | its tool-event names and fields were not confirmed against a public reference for the pinned version while writing this design | OTLP logs | exclude until confirmed against the pin |
| Copilot CLI | spans without a documented, stable tool-call convention | traces | exclude |
| Grok | exports nothing Flow can read (MITM log only) | none | exclude |

Rules for phase 2, fixed here so it needs no new decision:

- **No double counting.** The platform's tools are counted server-side only. Runtime events
  naming an `aixle-tools` call, and Claude Code's literal `mcp_tool` without details, are
  dropped.
- **No content.** Ingestion reads the tool name, the server name, the success flag and the
  duration, and discards the rest of the record before anything is written (arguments and
  results are in those events).
- **Same table.** `source` = `runtime` rows go in the same table with a new `mcp_server`
  column (`''` for built-in tools). The unique index then includes it. Phase 1 therefore
  creates the table with `source` and leaves `mcp_server` to the phase 2 migration.
- **Cardinality.** A runtime-supplied name is client-controlled. Phase 2 caps a session at 200
  distinct `(source, mcp_server, tool_name)` rows and counts the rest under `(other)`.
- **Switch.** Phase 2 does not change the `full_telemetry?` switch. A task whose sessions
  have no full telemetry shows platform tools only, and the tab says so.

## 3. Data Model Changes

New table `session_tool_stats`, one row per session, source and tool (migration timestamp at
implementation time; model `SessionToolStat`, files named as the other models):

| Column | Type | Notes |
| --- | --- | --- |
| `terminal_session_id` | bigint, not null | FK to `terminal_sessions`, `on_delete: :cascade` |
| `step_run_id` | bigint, null | FK to `step_runs`, `on_delete: :nullify`; stamped on insert from `session.owning_step_run` |
| `source` | string, not null, default `platform` | enumerize: `platform` now, `runtime` in phase 2 |
| `tool_name` | string, not null | name from the session's tool set, or `(unknown)` for a refusal (below) |
| `calls` | integer, not null, default 0 | every recorded call: `succeeded + failed + refused` |
| `errors` | integer, not null, default 0 | `failed` calls |
| `refused` | integer, not null, default 0 | calls to a tool outside the session's entitlement |
| `duration_ms` | bigint, not null, default 0 | sum of the measured durations; a refusal adds 0 |
| `first_called_at`, `last_called_at` | datetime, not null | set to `NOW()` on insert; `last_called_at` updated by the upsert |
| `created_at`, `updated_at` | datetime | as every table |

Indexes: unique `(terminal_session_id, source, tool_name)` (the upsert target);
`(step_run_id)` (the aggregation join).

- `step_run_id` is stamped at write time, not derived by joining `step_runs.terminal_session_id`
  at read time, because a step that retries or restores its session gets a new session, and the
  join on the current session would drop the earlier ones' calls. `owning_step_run` also covers
  a workflow-step session whose `step_run` association is not set yet (it reads
  `metadata["step_run_id"]`). It is resolved once per call; the `DO UPDATE` leaves the stored value alone.
- A session has no tenant column of its own to add: the table is reached only through a
  `TerminalSession` or a task's step runs, and the read path starts at `board_task_id`.
  Writes only come from the authenticated session of the request.
- Name safety for refusals: the name comes from the client. It is stored only when
  `Tools::Registry.fetch(name)` knows it (a platform tool the session is not entitled to) and
  otherwise as `(unknown)`, so a client cannot create unbounded rows or write free text.
- Validations that the model would hold (`calls >= 0`) hold by construction, as for
  `Accumulator`; the model keeps the `belongs_to` and `enumerize` and documents that writes go
  through `Recorder`.

## 4. API / Interface Changes

Same endpoint as today: `GET …/board/tasks/:id/statistics`
(`Api::V1::Projects::Board::Task::StatisticsController#show`) and the `task_statistics` Inertia
prop in `BoardTaskDetail`. Both call `TaskStatisticsService`, so one change serves both.

`TaskStatisticsService::Result` gains `tool_usage`, built by a new private method (or a small
`TaskStatistics::ToolUsage` service if the file grows, following the service-per-concern rule):

- One grouped query: `session_tool_stats` → `step_runs` → `workflow_runs` (`board_task_id` of
  the task) → `workflows`, `steps`; `GROUP BY workflows.id, workflows.name, steps.id,
  steps.name, tool_name`, summing `calls`, `errors`, `refused`, `duration_ms`. Ordered by
  workflow, then step position, then calls descending.
- The task totals are summed in Ruby from those rows (a few dozen); the database is read once.
- Query written as a named scope on `SessionToolStat` (`for_board_task(task)`), per the
  "query with a domain meaning" rule.

`TaskStatisticsResource` gains (camelCase through Alba; typelize string as the other
attributes):

```
toolUsage: {
  totals:    ToolRow[]
  workflows: Array<{ workflowId, workflowName, tools: ToolRow[],
                     steps: Array<{ stepId, stepName, tools: ToolRow[] }> }>
}
ToolRow = { toolName: string; calls: number; errors: number; refused: number; durationMs: number }
```

`app/frontend/types/generated/TaskStatistics.ts` is regenerated by Typelizer, and the test
factory `app/frontend/test/factories/taskStatistics.ts` gets a `toolUsage` default (empty
arrays).

**Sessions outside a run.** A `TerminalSession` has no link to a board task except through
`step_runs` → `workflow_runs.board_task_id` (checked: `BoardContextResolver`,
`TaskStatisticsService` and `TaskFilterable` all go through the run). A session without a run
is therefore not attributable to any task, and the task's "own row" for such sessions would
always be empty. See Decision D4; the response has no such row in this design.

## 5. Implementation Steps

1. **Migration and model.** `db/migrate/…_create_session_tool_stats.rb`; `app/models/session_tool_stat.rb`
   (`belongs_to :terminal_session`, `belongs_to :step_run, optional: true`, `enumerize :source`,
   scope `for_board_task`). `has_many :session_tool_stats, dependent: nil` is not needed on
   `TerminalSession`; the foreign key cascades. Update `db/schema.rb`.
2. **Recorder.** `app/services/session_tool_stats/recorder.rb`: `record(terminal_session:,
   tool_name:, outcome:, duration_ms:)` builds one upsert as in `UsageStatistics::Accumulator`
   (`sanitize_sql_array`, `exec_update`, `clear_query_cache`), and `track(terminal_session:,
   tool_name:) { … }` for the call sites. Named parameters only; no request object. A
   `Recorder::OUTCOMES` list and the rescue-and-log described in §2.3.
3. **Call sites.** In `Tools::MCPRequestHandler`: wrap `CallExecutor.execute` in `define_tool`,
   `BuilderToolset.execute` in `publishable_builder_tool`, and record `failed` in
   `define_unavailable_tool`. Generalise `disconnected_call_target`'s peek into `tool_call_names(request)`
   (handles a Hash and an Array body) and record `refused` in `#call` for names not served and
   not the remedy target. Keep each body's existing `rescue` and its result unchanged.
4. **Statistics.** `TaskStatisticsService` (`tool_usage`), `TaskStatisticsResource`, regenerate
   the TS types, update `taskStatistics.ts` factory.
5. **Tab.** `TaskDetailSidebar.tsx`, panel `statistics`: a section "Tools" after "Breakdown by
   Workflow", using the same Mantine table style as the workflow breakdown table (line ~2092).
   The table shows the task's total rows first (tool, calls, errors, duration); below it one
   collapsible block per workflow (`Accordion`) with its tool rows and one sub-block per step.
   Duration is formatted with the helper the workflow table uses. Hidden when `totals` is
   empty, with the empty state "No tool calls recorded." Help text: container tools count at
   dispatch; calls rejected for invalid arguments are not counted; counting began with this
   release. If the file is already large, the section goes in a co-located component
   (`TaskToolUsage.tsx`) next to the sidebar.
6. **Docs.** `docs/index.md` entry (this PR); at implementation, a `CHANGELOG.md` entry
   (`feat(analytics): …`) and a line in `docs/design/agent-telemetry.md` that platform tools are
   counted from the endpoint.

## 6. Testing Approach

Following `test/` mirroring the app and FactoryBot (no fixtures, sequences, no hardcoded
values):

- `test/services/session_tool_stats/recorder_test.rb`: one call creates the row; further
  calls increment `calls`, `errors`, `duration_ms` and leave `step_run_id` and
  `first_called_at` unchanged; outcomes map to the right columns; a write that raises is
  rescued and logged, and `track` still returns the block's value or re-raises the block's
  own exception; an unknown refused name lands on `(unknown)`; concurrency: N threads
  increment one row and the total is N (the `Accumulator` test is the model).
- `test/services/tools/mcp_request_handler_test.rb` (or the existing handler tests): a
  `tools/call` through the handler records one succeeded call; a tool returning a non-zero
  exit code records one error; a disconnected tool records an error; a name outside the
  entitlement records a refusal; a batch body with two calls records two; **the counters
  equal the calls made** (the acceptance test); a request whose recording is stubbed to raise
  still returns the tool's response; a `tools/list` records nothing.
- No-content test: after a call with arguments and a result containing a marker string, no
  column of `session_tool_stats` contains it (the table has no free-text column other than
  `tool_name`, and the test asserts `tool_name` is the registered name).
- `test/services/task_statistics_service_test.rb`: totals and per-workflow, per-step rows for a
  task with two workflows and a retried step (two sessions, one step); another task's rows do
  not appear; a task without rows gets empty arrays.
- Controller/resource: the statistics endpoint JSON has `toolUsage` in camelCase.
- Frontend: `TaskDetailSidebar` test renders the totals and one workflow/step block from the
  factory, and hides the section when empty.
- CI includes the generated-types check (Typelizer) and the schema dump.

## 7. Edge Cases & Risks

- **A write failure undercounts silently.** Accepted (§2.3); the warning log is the signal. A
  counter of failed writes is not added.
- **Parallel tool calls from one session** contend on one row for the length of a statement.
- **Container tools** count at dispatch, so a container tool that later fails still counts as
  succeeded. Their final state stays in `tool_results`.
- **Long calls.** Duration is wall time inside the handler, including waiting on an external
  API. It is not CPU time and not the runtime's own time.
- **History starts at release.** Sessions before the release have no rows. The tab says so; no
  backfill (nothing to backfill from).
- **A step run deleted later** nullifies `step_run_id`; those calls leave the task's tables. Task and
  run deletion is rare and removes the history the tab shows anyway.
- **Personal MCP** (`PersonalMCPRequestHandler`, user tokens and OAuth grants) has no session
  and no task and is out of scope.
- **Restored/suspended sessions** are new `TerminalSession`s that point to the same step run, so
  both sets of counters add up under the step.
- **Rolling deploys.** Old pods do not record; a task running during a deploy undercounts by
  those calls.
- **Project export to Insights is not affected:** nothing here changes the telemetry switch or
  the relay.
- **Privacy.** Only the tool name, counts, time and a step reference are stored. The tool
  name is a registered platform name. Names of custom tools are project-defined and may be
  descriptive, but they already show in the project UI.

## 8. Decisions & Assumptions

| # | Decision | Source |
| --- | --- | --- |
| D1 | Per-session counters with an incrementing upsert; no event rows; rows removed with the session | Task point 4; `UsageStatistics::Accumulator` header |
| D2 | Record inline, best-effort, never failing the call | Alex's comment on the task: the call never fails because recording failed |
| D3 | Record in the tool bodies and detect refusals from the body peek; the gem's instrumentation callback is not relied on | `Tools::MCPRequestHandler` (existing peek, per-request server) |
| D4 | A session outside a run cannot be attributed to a task today, so the task's tool table has no "own row" for it. Rows for such sessions are still recorded with `step_run_id` null, so a future task-to-session link can show them without a migration. **The reviewer should confirm this reading of the description** | Code: no session–task link outside `step_runs`/`workflow_runs` |
| D5 | `step_run_id` is stamped at write time | Retried and restored steps get new sessions |
| D6 | Phase 1 = platform tools. Phase 2 (Claude Code, Gemini CLI, Cursor; full-telemetry sessions only) is a separate task | `agent-telemetry.md`; runtimes' public telemetry docs |
| D7 | Kiro, Antigravity, Codex, Copilot and Grok are left out for now | Not verified live, still changing, not confirmed for the pinned version, no documented convention, or no export |
| D8 | "Refused" is its own column, counted in `calls`, not in `errors` | Task point 1 lists three outcomes |
| D9 | Counters are labelled by tool name only; no per-server or per-user split | Task point 3 |
| D10 | Container tools count at dispatch | `CallExecutor.execute` returns at dispatch |
| A1 | The table follows the tab's existing access: whoever can read task statistics reads tool usage | The statistics endpoint's current authorization |

## 9. Deferred Questions

- **Phase 2 build** (runtime ingestion, `mcp_server` column, the 200-row cap), after phase 1 is
  in use.
- **Verification of Kiro's tool hooks, Codex's tool events and Antigravity's stable hook
  format** against the pinned versions.
- **Linking a non-run session to a task** (needed for D4's "own row"), if non-run sessions
  should ever count on a task.
- **Per-project or per-company tool reports** (the table already carries what they need).
- **Per-call history** (time series, arguments): deliberately not stored.
