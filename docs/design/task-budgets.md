# Task budgets: cap what a task may spend

**Status:** proposed (task #320), design round 2 (round 1 and the Challenge are decided in the task's comments).
**Audience:** the developer who implements #320 once this document is merged.
**Related:** [session-tool-usage-analytics.md](./session-tool-usage-analytics.md) (the task Analytics tab), [worker-priorities.md](./worker-priorities.md) and [session-admission-queue/](./session-admission-queue/) (worker admission), [../architecture/feature-flags.md](../architecture/feature-flags.md), [../user-guide/runtimes.md](../user-guide/runtimes.md) (which runtimes meter credits, not tokens).

## 1. Overview

A task's runs can keep spending time, money and tokens with nobody watching. A **task budget** is a set of entries. Each entry caps one measure (time, cost, tokens, runs), over all of the task's runs or over the runs one column's workflow started. When an entry is used up (spent >= limit), no new run it covers starts. A run that has started is never stopped. A person raises the budget, corrects the task or cancels it, then starts the run again: nothing restarts by itself.

| Question | Decision |
| --- | --- |
| Defaults | Inherited, not copied. A project total and column budgets live in `task_budget_defaults`. A task overrides one with a row in `task_budget_entries` (another limit, or no limit) and adds entries of its own. §3.2 |
| Is spend stored? | The **launch check** computes the one task's spend fresh from `workflow_runs`, `step_runs` and `usage_statistics`. The **card** reads a per-task cache of *settled* runs plus a small live query. §3.1, §3.6 |
| Where is the check? | `WorkflowService.enqueue`, the one place every run of a task is created. §3.3 |
| Worker admission | Unchanged and independent. §3.4 |
| "Used up" | Computed: spent >= limit. No stop marker, no cutoff date: a budget counts the task's whole history. §3.5 |
| After a limit is raised | Nothing restarts. The refusal works as every other refused launch. §3.5 |
| Tokens and credit runtimes | The tokens measure stays. A run whose runtime reports no tokens adds 0 tokens, so a tokens entry under-counts until the runtime reports them. §3.1 |
| Feature flag | `task_budgets`, scope `company`, `client: true`. Gates the UI and enforcement. The card's `budget` attribute has no flag condition. §3.7 |

## 2. Today (what the design builds on)

- **Every run of a task is created by `WorkflowService.enqueue`** (`app/services/workflow_service.rb`). The callers: the run drawer (`Web::Company::Projects::WorkflowRunsController#create`, via `start`), the MCP tool `PersonalTools::TriggerWorkflow`, `TriggerEngine.fire_workflow` (column auto and manual triggers, tracker, webhook, pull request, email, schedule, chat triggers), and `WorkflowService.retry_closed_run` (a retry of a run). `enqueue` already *refuses* a run by returning an unsaved run with `errors` (deleted workflow, runner, credentials, mode, data flow). Each caller already shows such an error: the controller as an alert, `TriggerEngine` as a skipped `TriggerDispatch` with the reason, and `comment_on_refused_column_launch` as a system comment on the card for a column trigger.
- **A column's workflow** is `board_column.column_workflow_binding.workflow_id` (`ColumnWorkflowBinding`, one per column).
- **Task statistics** (`TaskStatisticsService`, behind `Api::V1::Projects::Board::Task::StatisticsController`) already sums over `WorkflowRun.where(board_task_id:)`: cost and tokens from `usage_statistics` joined through `step_runs.terminal_session_id`, time as `completed_at - execution_started_at` of *finished* runs (`WorkflowRun::EXECUTION_SECONDS_SQL`, scope `timed`).
- **A session's usage is only mirrored onto `terminal_sessions` (`cost_cents`, `total_tokens`) when it ends** (`TerminalSession#assign_usage_totals`). While it runs, the live numbers are in `usage_statistics`, which `UsageStatistics::Accumulator` updates. `WorkflowRun.with_total_cost_cents` already reads `usage_statistics` for the sessions of a run's step runs, counting each session once.
- **Worker admission** (`SessionAdmissionService`, `SessionAdmissionOrder`, `docs/design/worker-priorities.md`) queues a `TerminalSession` of a run that already exists and starts it when a worker is free. It decides *when* a session runs, never *whether*.
- The board already batches per-card data for a page of tasks (`WorkflowRun.recent_by_task(task_ids, limit:)`, `BoardColumn.with_tasks_count`).

## 3. Approach

### 3.1 What spend is

A task's spend is a sum over rows that exist already: the task's `workflow_runs`, their `step_runs` and the sessions' `usage_statistics`.

**Reuse of task statistics.** `TaskStatisticsService` is not reused as a class: it also builds gates, per-workflow breakdowns and tool usage, it counts only finished runs for time, and it cannot filter by workflow or by a start date. The budget reuses its *definitions*: the same tables, `UsageStatistic::TOTAL_TOKENS_SUM_SQL`, `WorkflowRun::EXECUTION_SECONDS_SQL`'s expression, and the "session counted once" subquery of `with_total_cost_cents`. The one new query is a named scope on the model that returns one row per workflow of the task:

```ruby
# app/models/workflow_run.rb
scope :budget_spend_by_workflow, ->(task) { ... }  # => rows: workflow_id, runs, seconds, cost_cents, tokens
```

`TaskBudgets::Spend` (`app/services/task_budgets/spend.rb`) calls it and derives both scopes of an entry from the same rows: a **total** entry sums every row; a **column** entry sums the rows whose `workflow_id` is the column's workflow (`column_workflow_binding.workflow_id`). A column with no workflow binding covers nothing, so its entry never fires and the UI offers column entries only for columns that have a workflow.

How each measure is taken (over all of the task's runs, however old):

| Measure | Unit stored | Definition |
| --- | --- | --- |
| `runs` | runs | `COUNT(*)` of the runs, in any state. A run still `pending` counts, so two starts in a row cannot both slip under "1 run". |
| `time` | seconds | Per run: `GREATEST(0, COALESCE(completed_at, CASE WHEN state IN ('pending','running','paused') THEN NOW() END) - execution_started_at)`, summed; a run that has not left the admission queue (`execution_started_at` null) is 0. This is the expression of the `duration_seconds` ransacker in `WorkflowRun`, so a live run counts up to now, and time spent waiting for a worker is not spent budget. It agrees with the Analytics tab's `totalDurationSeconds` for finished runs. |
| `cost` | cents | `SUM(usage_statistics.cost_cents)` over the distinct sessions of the runs' step runs, live sessions included. |
| `tokens` | tokens | Input + output + cache read + cache write (`UsageStatistic::TOTAL_TOKENS_SUM_SQL`), same sessions. |

**A run that is still going counts as what it has used so far** (its time up to now, its sessions' usage so far). So a run in progress can push an entry over its limit before it ends, and the next run is then refused. The run in progress itself is not touched.


**Tokens and runtimes that meter credits.** `kiro_cli` and `copilot_cli` report credits, not tokens (`docs/user-guide/runtimes.md`), so their sessions have no token counts in `usage_statistics` today and add 0 to a tokens entry. The measure is kept because the tokens will be counted for them later, and nothing changes in the budget when they are: the sum picks them up. The UI help text for a tokens entry says it counts only the runs whose runtime reports tokens. No conversion from credits is made.

**Two readers of the same query.** The query above is the single definition of spend. It is read in two ways (§3.6): fresh for the launch check, and split into a cached settled part and a live part for the card.

### 3.2 Entries and inheritance

An entry is `(measure, column or none, limit)`. A "total" entry has no column. **Defaults** are entries of the project (total) and of its board's columns, in `task_budget_defaults`. A task's own rows are in `task_budget_entries`. The **effective entries of a task** are resolved on read by `TaskBudgets::Effective.for(task)` (and `.preload(tasks)` for a page):

| Task row for `(column, measure)` | Default for `(column, measure)` | Effective entry |
| --- | --- | --- |
| none | yes | the default (inherited) |
| none | no | none |
| limit | any | the task's limit (an override, or an entry of its own) |
| `limit_value` null | any | none: "no limit for this task" |

A change to a default applies at once to every task without a row for that entry, because nothing is copied. Each effective entry carries `source`: `inherited`, `overridden` or `own`, so the UI shows what a task changed. A column default applies to the tasks of the board the column is on, whatever column a task sits in now (an entry counts that column's workflow runs). A null-limit row is valid only while a default for the same `(column, measure)` exists (validated on write); if the default is deleted later the row simply has no effect.

A measure with no effective entry is not capped. A column with no workflow binding covers nothing, so its entry never fires, and the UI offers column entries only for columns that have a workflow.

### 3.3 Where the check sits

In `WorkflowService.enqueue`, right after the "workflow has been deleted" error and before any credential or runner validation, so a budget refusal is not confused with another one and no work is done for a run that will not start:

```ruby
if task && Feature.enabled?(:task_budgets, company: task.company) &&
   (stop = TaskBudgets::Gate.stop_for(task: task, workflow: workflow))
  run.errors.add(:base, stop.message)   # "Task budget used up: QA time, 30 min of 30 min. QA agent did not start."
  return run
end
```

`TaskBudgets::Gate.stop_for` resolves the effective entries; if there are none it returns at once, with no query on `workflow_runs`. Otherwise it computes **that one task's spend fresh** (§3.6) and returns the first entry (total entries first, then column entries covering `workflow`) whose `spent >= limit`. It covers every launch route in §2 (they all call `enqueue`), a retry of a closed run (`retry_closed_run` creates a new run), and does not check a run with no task.

The refusal names the workflow that did not start and the used-up entry. It reaches the person through the channel each route already has: the system comment for a column trigger (`comment_on_refused_column_launch`), the alert in the run drawer, the tool error over MCP, a skipped `TriggerDispatch` for other triggers. No new channel and no stop marker.

It does **not** cover `retry_step_in_place`, `approve_step` and `skip_step`: they continue a run that has started ("only new runs are stopped"). A later step's session of a started run is never refused.

**Soft cap.** Two simultaneous starts can both read "under the limit". A running run keeps spending after the check. Locking the task would serialize every start for a limit that is soft anyway. Accepted.

### 3.4 Relation to worker admission

Admission is the wrong place and is left unchanged:

- It sees only sessions of runs that exist. Refusing there would leave a started run with a session that never starts, which breaks "a run that has already started runs to the end".
- It is a SaaS-only capacity mechanism (`Deployment.saas?`, see `worker-priorities.md` §2), while budgets apply in every deployment.
- A refused run creates no `WorkflowRun`, no `StepRun` and no session, so it never enters the admission queue and takes no worker.

A run created before the budget ran out and still waiting in the admission queue is a started run: it counts as 1 for `runs` and 0 for time and cost, and it starts when a worker is free.

### 3.5 A used-up entry, and going on

"Used up" is `TaskBudgetEntry`-independent arithmetic on the effective entry: `spent >= limit`, computed (`TaskBudgets::Status`, one object per effective entry with `used_up?`, `ratio`, `label`). Spend never decreases, so no state is stored. The card shows the used-up entry from the same computation (§5).

After a limit is raised (or the entry deleted, or an override with another limit or no limit added), the next launch passes the check. **Nothing starts by itself**. The person starts the run again, with Run on the task or by moving the card, as after any refused launch.

### 3.6 Spend for the card: what is cached, and when

The card shows the bar and popup for every task on a board page, and with inherited defaults every task of a project that has a default has a budget. Computing every card's spend on each board load is too much, so the card reads a cache. The launch check does not.

**What is cached.** One row per task in `task_budget_spends`: the spend of the task's **settled** runs, split by workflow, as the rows of the §3.1 query. Cached per task and per workflow, not per column: a column's entry is the sum of the rows of its current workflow, so a change of a column's workflow, an entry or a default needs no cache change. A settled run is one that was in a terminal state (`completed`, `failed`, `cancelled`) and had `updated_at <= settled_through` when the row was written. `settled_through` is a timestamp stored on the row, taken before the refresh query runs.

```
task_budget_spends
  board_task_id  bigint pk-unique  FK board_tasks, on_delete cascade
  by_workflow    jsonb not null     { "<workflow_id>": { "runs": n, "seconds": n, "cost_cents": n, "tokens": n } }
  settled_through datetime not null
  created_at, updated_at
```

The jsonb is a derived document that is always replaced whole and read whole. Its keys are snake_case (`implementation-patterns.md`). It is a cache: it can be deleted at any time and is rebuilt.

**What is live.** The runs the cache does not cover: runs not in a terminal state, or with `updated_at > settled_through`. They are few (a task has a handful at a time), and are read for a page in **one batched query** (`WorkflowRun.budget_live_spend(tasks)`: the §3.1 query restricted by `state IN ('pending','running','paused') OR updated_at > settled_through`, joined to the cache row, using the `state` and `board_task_id` indexes). It computes a live run's time up to now and its sessions' usage so far, from `usage_statistics`. So **usage reported by a running session reaches the card at the next board load or card refresh with no write to the cache**, and the hot usage upsert (`UsageStatistics::Accumulator`) is untouched. A card's spend is `cached settled + live`, per workflow, then summed per entry scope. The two sets are disjoint by construction, so nothing counts twice, and a run that ended after `settled_through` moves from live to settled only when the cache is refreshed, with no change in total.

**When the cache is refreshed.** `TaskBudgets::RefreshSpendJob` (one task, idempotent) calls `TaskBudgets::SpendCache.refresh!(task)`: if the task has effective entries, it runs the §3.1 query over its terminal runs and replaces the row; if it has none, it deletes the row. It is enqueued after commit (never inside the run's or session's transaction) from:

| Event | Effect on cache | Where |
| --- | --- | --- |
| Run created or start (`execution_started_at` set) | None. The run is live; the live query counts it. | |
| Usage reported by a session | None. Live query. | |
| A run ends (state becomes terminal) | Refresh | `WorkflowRun` `after_commit`, when `saved_change_to_state?` to a terminal state. The implementer greps for writers of `workflow_runs.state` that skip callbacks (`update_all`) and routes them through the model, per the `update_all` rule in `implementation-patterns.md`. |
| A session ends (final usage, `terminal_sessions` totals mirrored) | Refresh for the session's run's task | `Sessions::Lifecycle#schedule_effects`, the after-commit effects, next to `notify_run` |
| Entry added, changed or deleted; default changed | None. Effective entries are resolved on every read (small tables, one query per page), and the cache is by workflow. | |
| Column's workflow changed | None (cached by workflow). | |
| Task deleted | Row cascades. | FK |
| No row yet for a task that has effective entries (task from before this shipped, or first entry added) | The page computes that task's spend fresh (the §3.1 query over all its runs), once per request, and enqueues the refresh job. | `TaskBudgets::Spend.preload` |

Between a run ending and the job running, the run is live (its `updated_at` is after `settled_through`), so the total is right at every moment. What can lag is **cost and tokens a runtime reports after its session ended** (the session-end refresh is the last event the design hooks): they appear at the next refresh.

**A running run's time without recomputing everything.** The payload carries, per entry, the spend as of `asOf` (the server time of the read) and `ticking`: the number of runs in the entry's scope that are not terminal and have started (`execution_started_at` not null; a paused run counts, D8). The frontend shows `spent + (now - asOf) * ticking` for a time entry and recomputes nothing else. Cost, tokens and runs do not tick: they refresh at the next board load or the existing card refresh (`broadcast_run_list_update`). The bar's used-up state is decided on the server at each read, and the ticking value only moves the bar between reads.

**Does the launch check read the cache? No: it computes the one task's spend fresh** (the same query over every run of that one task, all measures, no cache). Reasons: the check is what enforces the limit, so it should not be as stale as a cache that is refreshed after commit by a job (a retry loop starts runs seconds apart); it runs once per launch and only for tasks with effective entries, a bounded cost, unlike a board load that runs it for every card; and a fresh read keeps one source of truth for refusal, so a cache bug can show a wrong bar but cannot let a run through or refuse one wrongly.

### 3.7 Feature flag

```yaml
task_budgets:
  description: Task budgets — budget settings, entries on a task, the bar and popup on the card, and the refusal of runs when an entry is used up (docs/design/task-budgets.md).
  owner: "@AixleHQ/board"
  kind: release
  scope: company
  default: false
  client: true
  remove_by: 2027-04-30
```

- **UI.** The frontend reads `features.taskBudgets` (`FeaturesResource`) and hides the budget card in project settings, the budget field of a column in board settings, the entries of the task, and the bar and popup of the card.
- **Enforcement.** `WorkflowService.enqueue` checks the flag first (§3.3). With it off, no budget refuses a run, even if entries exist. The flag is read once per launch.
- **Payload.** The card's `budget` attribute has **no flag condition** (decided): the frontend hides it. A company with the flag off and no entries or defaults costs one empty defaults query per board page and no spend query. The write endpoints for entries and defaults do not read the flag: with it off nothing in the UI calls them.
- The cache job (§3.6) does not read the flag, so turning the flag on needs no rebuild.

## 4. Data model

One migration (version from the clock, never typed: `bin/rails generate migration`).

```
task_budget_defaults            -- the project total and the column budgets
  id
  project_id        bigint  not null  FK projects, on_delete cascade
  board_column_id   bigint  null      FK board_columns, on_delete cascade   (null = project total)
  measure           string  not null  enumerize: time | cost | tokens | runs
  limit_value       bigint  not null  check > 0
  created_at, updated_at
  unique (project_id, measure) where board_column_id is null
  unique (board_column_id, measure) where board_column_id is not null

task_budget_entries             -- a task's overrides and own entries
  id
  board_task_id     bigint  not null  FK board_tasks, on_delete cascade
  board_column_id   bigint  null      FK board_columns, on_delete cascade   (null = whole task)
  measure           string  not null  enumerize: time | cost | tokens | runs
  limit_value       bigint  null      check null or > 0   (null = no limit for this task)
  created_at, updated_at
  unique (board_task_id, measure) where board_column_id is null
  unique (board_task_id, board_column_id, measure) where board_column_id is not null

task_budget_spends              -- the card's cache (§3.6)
```

- Units of `limit_value`: seconds, cents, tokens, runs. The UI converts. Integers only, so a limit compares to the integer spend with no rounding.
- Defaults are rows, not a column on `projects`, a `projects.settings` key or a column on `board_columns`: four measures with one limit each, one shape for the project and the columns, and a task's row overrides the default row with the same `(column, measure)`. "A column has no budget by default" is no rows. No `board_tasks` column is added and no row is created when a task is created, so every creation path is unaffected.
- Models: `TaskBudgetDefault`, `TaskBudgetEntry` (`enumerize :measure, predicates: true`), `TaskBudgetSpend`. `board_column_id` validated with `tenant_ids: { model: BoardColumn }`, and to belong to the task's (or project's) board. `BoardTask has_many :task_budget_entries, dependent: :destroy`; `Project has_many :task_budget_defaults, dependent: :destroy`. Unit conversion and labels ("QA time") are the models' (`#label`, `#format_amount`).

## 5. API and interface changes

All keys camelCase on the wire, resources are Alba, types generated (`bin/rails typelizer:generate`, `ts:routes`), nothing generated is edited by hand.

**Entries of a task** (the shape of `statistics`/`gates`: `scope module: :task` in `config/routes/web.rb`):

| Route | Action |
| --- | --- |
| `GET  /api/v1/projects/:project_id/board/tasks/:task_id/budget_entries` | the **effective** entries, with `spent`, `limitValue`, `source`, `usedUp` |
| `POST …/budget_entries` | add an own entry, or an override of an inherited one: `{ measure, boardColumnId?, limitValue }` where `limitValue: null` means "no limit for this task" |
| `PATCH …/budget_entries/:id` | change the limit of a task row (`:id` is the task row's id; an inherited entry has none, so the client POSTs) |
| `DELETE …/budget_entries/:id` | delete the task row: an override goes back to inheriting, an own entry disappears |

`Api::V1::Projects::Board::Task::BudgetEntriesController < Task::ApplicationController`, with `BudgetEntriesPolicy` as the `StatisticsPolicy` pair: `index?` is `project_accessible?`, writes are `project_writable?` ("anyone who can edit the task", as `ColumnsPolicy`). It calls `TaskBudgets::Entries` (`create!`, `update!`, `destroy!`); a refusal is a named error (`TaskBudgets::Entries::Invalid`, for example no limit with no default to override) mapped to 422 `{ errors: [...] }` as in `columns_controller#destroy`. `BudgetEntryResource`: `{ id, measure, boardColumnId, columnName, limitValue, spent, label, source, usedUp }`.

**Project default total** is a card in project settings, saved with **Save changes**: `Web::Company::Projects::SettingsController#update` takes a `task_budgets` param group next to `concurrency`, applied in the same transaction by `TaskBudgets::Defaults.replace!(project:, column: nil, entries:)`; `settings_project_props` gets `taskBudgets`. Authorization is the page's `SettingsPolicy`.

**Column budgets** are saved with the column: `Api::V1::Projects::Board::ColumnsController#update` (and `create`) accept `budget: [{ measure, limitValue }]` and call `TaskBudgets::Defaults.replace!(project:, column:, entries:)`. `BoardColumnResource` gets `budget` (`[]` by default); the column row in `BoardSettingsDialog` shows it compactly ("No budget", or "Time 30 min, Runs 3"), and only for a column with a workflow binding.

**Card.** `BoardTaskResource` gets `budget` (no flag condition): `null` when the task has no effective entry, else

```
{ asOf, nearest: { label, spent, limit, ratio } , usedUp: { label, workflowName? } | null,
  entries: [{ label, measure, spent, limit, source, usedUp, ticking }] }
```

`nearest` is the entry with the largest `spent / limit` (ratio capped at 1); `usedUp` is the first used-up entry from the same computation. It is `BoardTask#budget_status`, fed for a page by one batched call `TaskBudgets::Spend.preload(tasks)` (effective entries, cache rows and the live query, three queries per page; the model keeps the result in a writer on the instance, the shape of `WorkflowRun.recent_by_task`), never one query per card. The two callers that build cards (`tasks_controller`, `boards_controller`) call it next to `recent_by_task`. The frontend: `BudgetBar` and `BudgetPopup` next to `LatestRunTile` in `app/frontend/pages/Projects/Board/`, used by `SortableTaskCard` and `TaskDetailSidebar` (which also gets the entries editor), a `useTickingSpend` hook for the time entries, all behind `features.taskBudgets`.

## 6. Edge cases and risks

- **Soft cap.** Overshoot by in-flight runs and by simultaneous starts (§3.3). The limit stops the *next* run; it is not a ceiling on spend.
- **Whole history counts.** An entry added to an old task counts everything it ever spent, so it can be used up on creation, and a project default added later can make many existing tasks refuse their next run at once. That is the decided behavior. The settings text says it.
- **A default changes under tasks.** It applies at once to every task without an override. A task that is refused after a lowered default sees the used-up entry marked `inherited`.
- **Cost is delayed**, and tokens are 0 for credit-metering runtimes (§3.1). The UI help text says both.
- **Shared workflow between columns.** Two columns with the same workflow each have their own entry. A run is covered by both and counts toward both. A manual launch of the workflow from elsewhere counts for the column, because a column's runs are the column's workflow's.
- **A column's workflow changes.** Its entries then count the *new* workflow's runs. The cache needs nothing (§3.6).
- **Column deleted.** `ON DELETE CASCADE` removes its default rows and task rows. A column that holds tasks cannot be destroyed.
- **A run in `pending` counts as a run**, as does a failed one.
- **Cache cost on first load.** Tasks with entries but no cache row are computed fresh once per request, and the job fills the row. After shipping a default on a large project the first board load runs up to a page of per-task queries. Bounded by the page size.
- **Cache drift.** A writer of run state that skips callbacks would not enqueue a refresh; the live rule (`updated_at > settled_through`) limits the harm to cost/tokens reported late. The refresh is idempotent and the cache can be deleted at any time.
- **Flag off, entries present.** No refusal and no UI. The card payload still carries `budget` (hidden by the frontend).
- **Time uses wall clock** from the run's real start; a pause waiting for a person counts, as the existing run duration does.
- **Public repository.** Nothing in this document, the tests or the PR carries production identifiers.

## 7. Decisions and assumptions

| # | Decision | Source |
| --- | --- | --- |
| D1 | The launch check computes the one task's spend fresh. The card reads a per-task cache of settled runs, plus a live query. (Revisits round 1's "computed on read, not stored".) | Challenge decision (point 4) and round 2 comment; §3.6 |
| D2 | The check is in `WorkflowService.enqueue`; a started run's steps are not checked. | Accepted; code (§2) |
| D3 | Worker admission is unchanged and independent. | Decision 139763 |
| D4 | Defaults are inherited and overridden (another limit, or no limit), tasks may add own entries; a default change applies at once; nothing is copied. | Decisions 139777, 140774 |
| D5 | After a limit is raised nothing restarts; the person starts the run again. | Decision 139777 |
| D6 | Soft cap; "used up" is computed (spent >= limit); a budget counts the whole history. | Decision 139763 |
| D7 | A column's entry counts the runs of the workflow bound to the column now, wherever started. | Accepted |
| D8 | Time is from the run's real start to its end, a live run up to now, a pause counts. | Accepted |
| D9 | `runs` counts every run in any state. | Accepted |
| D10 | Permissions as for editing the task; defaults in project and board settings. | Accepted |
| D11 | Defaults are rows in their own table, overridden by a task's row with the same `(column, measure)`. | Decision 139777 (reworked) |
| D12 | The flag gates the UI and enforcement; the card's `budget` has no flag condition. | Decisions 139763, 140774 |
| D13 | The tokens measure stays; runs from runtimes that report no tokens add 0. | Decision 140774 |
| D14 | The cache is per task and workflow, settled runs only, refreshed by a job after a run or session ends; live runs are always computed at read; the time of a live run ticks on the client. | Challenge decision (point 4) asks for these; §3.6 |
| D15 | The Challenge's five simplifications are not taken. | Decision 139777/140765 |

No question blocks the design.

## 8. Implementation steps

One pull request for the task, each step ending with its tests passing.

1. **Migration and models.** The three tables (§4), models, associations, validations, factories with sequences. The flag in `config/feature_flags.yml`.
2. **Effective entries.** `TaskBudgets::Effective` (`for`, `preload`), `TaskBudgets::Status`.
3. **Spend.** `WorkflowRun.budget_spend_by_workflow` (the §3.1 query) and `WorkflowRun.budget_live_spend`; `TaskBudgets::Spend` (`fresh(task)` for the gate, `preload(tasks)` for the card).
4. **Gate.** `TaskBudgets::Gate.stop_for` and the call in `WorkflowService.enqueue` (flag first).
5. **Cache.** `TaskBudgets::SpendCache.refresh!`, `RefreshSpendJob`, the `WorkflowRun` and `Sessions::Lifecycle#schedule_effects` hooks; route state writers that skip callbacks through the model.
6. **Services.** `TaskBudgets::Entries`, `TaskBudgets::Defaults`.
7. **Controllers, policies, routes, resources.** §5; regenerate types and routes.
8. **Frontend.** `BudgetBar`, `BudgetPopup`, `useTickingSpend`, entries editor, project settings card, column field; all behind `features.taskBudgets`.
9. **Docs, same PR** (`AGENTS.md`): user guide and its portal mirror, `CHANGELOG.md` entry under **Boards** (check `docs/product/changelog-product-areas.md`), and this document's status line (`Built <date> (#PR)`).

## 9. Testing approach

Follow `docs/testing.md`; no fixtures, factories with sequences, no `any_instance`.

- Model tests for `TaskBudgetEntry`, `TaskBudgetDefault`, `TaskBudgetSpend`: validations (positive or null limit, uniqueness with a null column, tenant column, null limit needs a default).
- `test/services/task_budgets/effective_test.rb`: inherited, overridden, no limit for this task, own entry, a default changed after the task exists, a default deleted under a null row.
- `test/services/task_budgets/spend_test.rb`: each measure; a live run counted up to now; a session counted once; a run with no token reports adds 0 tokens; column entry by workflow; two columns on one workflow; cache plus live equals fresh (a run ending after `settled_through`, no double count); a missing row falls back to fresh.
- `test/services/task_budgets/gate_test.rb` and `test/services/workflow_service_test.rb`: a used-up total and column entry refuse; another column's does not; no task is not checked; a started run's later step is not refused; the flag off never refuses; a raised limit lets the next launch pass; the message names the entry and the workflow. `trigger_engine_test.rb`: a refused column trigger posts the system comment, the dispatch is `skipped`.
- `test/services/task_budgets/spend_cache_test.rb` and job test: refresh on run end and session end (callbacks fire after commit), delete when no entries.
- Controller tests for `BudgetEntriesController`, `SettingsController` (all-or-nothing with the concurrency group), `ColumnsController` and the card payload (no extra query per card: assert the query count for a page): role, tenant, camelCase.
- `test/config/feature_flags_registry_test.rb` passes with the new flag.
- Vitest: `BudgetBar` (entry nearest its limit), `BudgetPopup` (absolute values), `useTickingSpend`, entries editor (override, no limit, reset), nothing rendered with the flag off.

## 10. Deferred questions

- **Stopping a running run, or refusing a later step of a started run.** Out of scope: only new runs are stopped.
- **Budgets across tasks, and notifications near a limit.** Not requested.
- **Counting credits for credit-metering runtimes as tokens.** Waits for those runtimes to report tokens (D13).
- **Restarting a refused launch after a raise.** Decided against (D5).
- **A one-off backfill of cache rows** after shipping. The lazy fill (§3.6) is enough until a large project shows otherwise.
