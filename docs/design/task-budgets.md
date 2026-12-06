# Task budgets: cap what a task may spend

**Status:** proposed (task #320), design round 1.
**Audience:** the developer who implements #320 once this document is merged.
**Related:** [session-tool-usage-analytics.md](./session-tool-usage-analytics.md) (the task Analytics tab), [worker-priorities.md](./worker-priorities.md) and [session-admission-queue/](./session-admission-queue/) (worker admission), [../architecture/feature-flags.md](../architecture/feature-flags.md).

## 1. Overview

A task's runs can keep spending time, money and tokens with nobody watching. A **task budget** is a set of entries on a task. Each entry caps one measure (time, cost, tokens, runs), over all of the task's runs or over the runs one column's workflow started. When an entry is used up, no new run it covers starts. A run that has started is never stopped. A person raises the budget, corrects the task or cancels it.

Summary of the choices:

| Question | Decision |
| --- | --- |
| Is spend stored? | No. Computed from `workflow_runs`, `step_runs` and `usage_statistics` when needed, with one grouped query per task. §3.1 |
| Where is the check? | `WorkflowService.enqueue`, the one place every run of a task is created. §3.3 |
| Relation to worker admission | None. Admission holds back *sessions of runs that already started*; the budget stops *runs*, before any session exists. §3.4 |
| Entries | Table `task_budget_entries`. Defaults: table `task_budget_defaults` (project total and column budgets). §4 |
| Defaults reach a task | Copied when the task row is created (a `BoardTask` `after_create`), so every creation path gets them. §3.5 |
| Tasks that exist at ship time | No entries, no spend counted from before the ship. §3.6 |
| A stopped run | The entry that refused it keeps a stop marker; the card shows it. A raised or removed entry restarts a stopped *column auto-trigger*; other starts are made again by the person. §3.7 |
| Feature flag | `task_budgets`, scope `company`, `client: true`. Hides UI only. §3.8 |

## 2. Today (what the design builds on)

- **Every run of a task is created by `WorkflowService.enqueue`** (`app/services/workflow_service.rb`). The callers: the run drawer (`Web::Company::Projects::WorkflowRunsController#create`, via `start`), the MCP tool `PersonalTools::TriggerWorkflow`, `TriggerEngine.fire_workflow` (column auto and manual triggers, tracker, webhook, pull request, email, schedule, chat triggers), and `WorkflowService.retry_closed_run` (a retry of a run). `enqueue` already *refuses* a run by returning an unsaved run with `errors` (deleted workflow, runner, credentials, mode, data flow). Each caller already shows such an error: the controller as an alert, `TriggerEngine` as a skipped `TriggerDispatch` with the reason, and `comment_on_refused_column_launch` as a system comment on the card for a column trigger.
- **A column's workflow** is `board_column.column_workflow_binding.workflow_id` (`ColumnWorkflowBinding`, one per column).
- **Task statistics** (`TaskStatisticsService`, behind `Api::V1::Projects::Board::Task::StatisticsController`) already sums over `WorkflowRun.where(board_task_id:)`: cost and tokens from `usage_statistics` joined through `step_runs.terminal_session_id`, time as `completed_at - execution_started_at` of *finished* runs (`WorkflowRun::EXECUTION_SECONDS_SQL`, scope `timed`).
- **A session's usage is only mirrored onto `terminal_sessions` (`cost_cents`, `total_tokens`) when it ends** (`TerminalSession#assign_usage_totals`). While it runs, the live numbers are in `usage_statistics`, which `UsageStatistics::Accumulator` updates. `WorkflowRun.with_total_cost_cents` already reads `usage_statistics` for the sessions of a run's step runs, counting each session once.
- **Worker admission** (`SessionAdmissionService`, `SessionAdmissionOrder`, `docs/design/worker-priorities.md`) queues a `TerminalSession` of a run that already exists and starts it when a worker is free. It decides *when* a session runs, never *whether*.
- **Task creation** goes through `board.board_tasks.create`/`build` in `TaskService.create`, `TriggerEngine#create_subject_task`, `InternalTools::BoardCreateTask` and `Feedback::BoardDestination`. All of them end in `BoardTask` inserts.
- The board already batches per-card data for a page of tasks (`WorkflowRun.recent_by_task(task_ids, limit:)`, `BoardColumn.with_tasks_count`).

## 3. Approach

### 3.1 Spend is computed, not stored

Each measure is a sum over rows that already exist. Alternatives:

| | Computed on read (chosen) | Counters kept on the task, incremented as sessions report |
| --- | --- | --- |
| Correctness | Always equals the underlying rows, including live sessions | A second copy of `usage_statistics` that must be kept equal by every writer; a missed update lets a run through |
| Writes | None | An update on every usage event (the hottest write path in the system) and on every run end |
| Reads | One grouped query per task (per page of cards, batched) | O(1) |
| Failure mode | A slow query for a task with very many runs | Drift that nobody notices |

A task has at most a few hundred runs, and both `workflow_runs.board_task_id` and `step_runs.workflow_run_id` are indexed, so the read is cheap. The check runs when a run starts, and the card reads it on board load, not per usage event. If the query ever becomes slow, a counter can be added later behind the same `TaskBudgets::Spend` interface.

**Reuse of task statistics.** `TaskStatisticsService` is not reused as a class: it also builds gates, per-workflow breakdowns and tool usage, it counts only finished runs for time, and it cannot filter by workflow or by a start date. The budget reuses its *definitions*: the same tables, `UsageStatistic::TOTAL_TOKENS_SUM_SQL`, `WorkflowRun::EXECUTION_SECONDS_SQL`'s expression, and the "session counted once" subquery of `with_total_cost_cents`. The one new query is a named scope on the model that returns one row per workflow of the task:

```ruby
# app/models/workflow_run.rb
scope :budget_spend_by_workflow, ->(task) { ... }  # => rows: workflow_id, runs, seconds, cost_cents, tokens
```

`TaskBudgets::Spend` (`app/services/task_budgets/spend.rb`) calls it and derives both scopes of an entry from the same rows: a **total** entry sums every row; a **column** entry sums the rows whose `workflow_id` is the column's workflow (`column_workflow_binding.workflow_id`). A column with no workflow binding covers nothing, so its entry never fires and the UI offers column entries only for columns that have a workflow.

How each measure is taken (runs counted are those of the task with `workflow_runs.created_at >= board_tasks.budget_counted_from`, §3.6):

| Measure | Unit stored | Definition |
| --- | --- | --- |
| `runs` | runs | `COUNT(*)` of the runs, in any state. A run still `pending` counts, so two starts in a row cannot both slip under "1 run". |
| `time` | seconds | Per run: `GREATEST(0, COALESCE(completed_at, CASE WHEN state IN ('pending','running','paused') THEN NOW() END) - execution_started_at)`, summed; a run that has not left the admission queue (`execution_started_at` null) is 0. This is the expression of the `duration_seconds` ransacker in `WorkflowRun`, so a live run counts up to now, and time spent waiting for a worker is not spent budget. It agrees with the Analytics tab's `totalDurationSeconds` for finished runs. |
| `cost` | cents | `SUM(usage_statistics.cost_cents)` over the distinct sessions of the runs' step runs, live sessions included. |
| `tokens` | tokens | Input + output + cache read + cache write (`UsageStatistic::TOTAL_TOKENS_SUM_SQL`), same sessions. |

**A run that is still going counts as what it has used so far** (its time up to now, its sessions' usage so far). So a run in progress can push an entry over its limit before it ends, and the next run is then refused. The run in progress itself is not touched.

### 3.2 Entries

An entry is `(task, measure, column or none, limit)`. A "total" entry has no column. At most one entry per task, measure and column (two partial unique indexes, because a null column does not collide in a plain unique index). The project default and the column budgets use the same shape (§4), so seeding a task is a copy.

### 3.3 Where the check sits

In `WorkflowService.enqueue`, right after the "workflow has been deleted" error and before any credential or runner validation, so a budget refusal is not hidden behind or confused with another one and no work is done for a run that will not start:

```ruby
if task && (stop = TaskBudgets::Gate.stop_for(task: task, workflow: workflow))
  run.errors.add(:base, stop.message)   # "Task budget used up: QA time, 30 min of 30 min"
  stop.record!(workflow)                 # stop marker on the entry, §3.7
  return run
end
```

`TaskBudgets::Gate.stop_for` loads the task's entries; if none, it returns at once with no query on `workflow_runs`. It returns the first entry (total entries first, then column entries covering `workflow`) whose spend is `>=` its limit. It covers:

- every launch route in §2, because they all call `enqueue`, with the existing refusal reporting;
- a retry of a closed run (`retry_closed_run` → `start`), which is a new run;
- a run with no task (`task: nil`) is never checked.

It does **not** cover `retry_step_in_place` and `approve_step`/`skip_step`: they continue a run that has started ("only new runs are stopped"). A later step's session of a started run is never refused.

Concurrency: two starts of the same task at the same moment can both read "under the limit" and both start. The cap is soft by up to the number of simultaneous starts. Taking a lock on the task to avoid it would serialize every start of a task for a limit that is already soft for time, cost and tokens (a running run overshoots). Accepted; stated in §6.

### 3.4 Relation to worker admission

Admission is the wrong place and is left unchanged:

- It sees only sessions of runs that exist. Refusing there would leave a started run with a session that never starts, which breaks "a run that has already started runs to the end".
- It is a SaaS-only capacity mechanism (`Deployment.saas?`, see `worker-priorities.md` §2), while budgets apply in every deployment.
- A refused run creates no `WorkflowRun`, no `StepRun` and no session, so it never enters the admission queue and takes no worker.

A run created before the budget ran out and still waiting in the admission queue is a started run: it counts as 1 for `runs` and 0 for time and cost, and it starts when a worker is free.

### 3.5 Defaults are copied when the task is created

`BoardTask` gets `after_create :seed_budget_entries`, calling `TaskBudgets::Seeding.call(task: self)`. The model is the one place all four creation paths pass through (`TaskService.create`, `TriggerEngine#create_subject_task`, `InternalTools::BoardCreateTask`, `Feedback::BoardDestination`); a call in `TaskService` would miss the other three. The callback runs in the task's transaction, so a task never exists half-seeded. The service reads the project's `task_budget_defaults` (total rows and the rows of every column of the board) and bulk-inserts them as `task_budget_entries` with `insert_all!` in one statement. With no defaults it does nothing, with no insert.

Later changes to the defaults never touch an existing task, because the entries are copies. A column created after a task does not appear on that task's entries; a person can add one by hand.

### 3.6 Tasks that exist when this ships

- **No entries are created for them.** The description says a *new task* gets the defaults, and that later changes to defaults do not change existing tasks; backfilling would also cap tasks nobody expected to be capped, with spend that "does not count".
- A person can still add entries to an old task. **Spend from before this ships does not count**: `board_tasks.budget_counted_from` (timestamp, not null) bounds the runs that count (`workflow_runs.created_at >= budget_counted_from`). The migration adds it with `default: -> { "CURRENT_TIMESTAMP" }`: PostgreSQL evaluates the default once for the existing rows (the moment of the migration) and again for each new row (its creation). So an existing task counts from the deploy, a new task from its creation. No data migration, no per-task loop. A run created before the deploy and still running at the deploy is not counted.

### 3.7 A stopped run on the card, and going on

**Showing it.** An entry that refuses a launch gets `stopped_at` and `stopped_workflow_id` set (`TaskBudgets::Gate` → `entry.record_stop!`). Because spend never decreases, an entry that has refused stays used up until its limit changes, so no other state is needed. The card shows:

- the progress bar of the entry closest to its limit (largest `spent / limit`; capped at 100%);
- a "stopped" state when any entry has `stopped_at`, naming the entry and the workflow that did not start;
- the popup listing every entry as absolute values ("QA time: 25 min of 30 min", "Total cost: $2.10 of $5.00", "Review Triage runs: 2 of 3").

The refusal is also posted as a system comment by the existing `TriggerEngine#comment_on_refused_column_launch` (column triggers), shown to the person in the alert (run drawer) and returned as a tool error (MCP), because it is an ordinary `run.errors` message. The board needs no new channel.

**Going on.** Raising an entry's limit, or deleting the entry, is made through `TaskBudgets::Entries.update!/destroy!` (the owner of that change, so the controller does not write the columns):

1. The service clears `stopped_at` / `stopped_workflow_id` on a changed limit, or reads them first and then deletes the row.
2. If the entry had a stop marker, and the task still sits in a column with an `auto` column trigger for that same workflow, and no other entry covering that workflow is used up, the service starts the column trigger again (`TaskService` gets `resume_column_trigger(task:, actor:)`, which calls `TriggerEngine.record_column_trigger` like `record_pending_auto_trigger` but ignores the binding's cooldown, because a person's action since the refusal is the reason for the new start; it still honours pending gates).
3. For a stop from another source (the run drawer, MCP tool, a tracker, webhook or retry) nothing starts by itself: that launch had a person or an external event behind it, and the task may have moved on. The person starts it again with the same control as before.

Resuming automatically only the auto-trigger case keeps the board's own promise ("moving a card into the column starts its workflow") and does not re-fire events from outside. The reviewer should confirm this rule (§7, D5).

### 3.8 Feature flag

```yaml
task_budgets:
  description: Task budgets — budget settings, entries on a task, and the bar and popup on the card (docs/design/task-budgets.md).
  owner: "@AixleHQ/board"
  kind: release
  scope: company
  default: false
  client: true
  remove_by: 2027-04-30
```

- The frontend reads `features.taskBudgets` (`FeaturesResource`) and hides: the budget card in project settings, the budget field of the column in board settings, the entries section of the task, the bar and popup of the card.
- Server side, enforcement (`WorkflowService.enqueue`), seeding and the entry/default endpoints do **not** read the flag, as the task says ("the flag does nothing else"). The one exception is a payload cost, not behavior: `BoardTaskResource` computes and sends the `budget` attribute only when `Feature.enabled?(:task_budgets, company: ...)`, so a company with the flag off pays for no spend query on its board. A reviewer who wants strictly "nothing else" can drop that condition at the cost of one grouped query per board load.
- Because enforcement ignores the flag, a company that turns the flag off after setting budgets keeps being capped with no UI to see why. The refusal comment still names the entry. Noted in §6.

## 4. Data model

One migration (version from the clock, never typed: `bin/rails generate migration`).

```
task_budget_defaults            -- the project default and the column budgets
  id
  project_id        bigint  not null  FK projects, on_delete cascade
  board_column_id   bigint  null      FK board_columns, on_delete cascade   (null = project total)
  measure           string  not null  enumerize: time | cost | tokens | runs
  limit_value       bigint  not null  check > 0
  created_at, updated_at
  unique (project_id, measure) where board_column_id is null
  unique (board_column_id, measure) where board_column_id is not null

task_budget_entries             -- a task's own entries
  id
  board_task_id     bigint  not null  FK board_tasks, on_delete cascade
  board_column_id   bigint  null      FK board_columns, on_delete cascade   (null = whole task)
  measure           string  not null  enumerize: time | cost | tokens | runs
  limit_value       bigint  not null  check > 0
  stopped_at        datetime null
  stopped_workflow_id bigint null     FK workflows, on_delete nullify
  created_at, updated_at
  unique (board_task_id, measure) where board_column_id is null
  unique (board_task_id, board_column_id, measure) where board_column_id is not null

board_tasks.budget_counted_from  datetime not null default CURRENT_TIMESTAMP
```

- Units of `limit_value`: seconds, cents, tokens, runs. The UI converts (minutes or hours; dollars). Integers only, so a limit has one definition and compares to the integer spend with no rounding.
- A project's default total budget is **not** a column on `projects` and not in `projects.settings` JSON: four measures with one limit each fit rows, the same shape as the entries they are copied to, and the column budgets need rows anyway. Column budgets are **not** columns on `board_columns` for the same reason ("a column has no budget by default" = no rows).
- Models: `TaskBudgetDefault` and `TaskBudgetEntry` (`enumerize :measure`, `predicates: true`), `limit_value` validated positive integer; `board_column_id` validated with `tenant_ids: { model: BoardColumn }` (the rule exists in `TenantScope`) and, for an entry, to belong to the task's board. `BoardTask has_many :task_budget_entries, dependent: :destroy`; `Project has_many :task_budget_defaults, dependent: :destroy`; `BoardColumn has_many :task_budget_defaults`.
- Model predicates (no comparing literals elsewhere): `TaskBudgetEntry#total?` (no column), `#stopped?`, and `TaskBudgetEntry#used_up?(spend)`. The unit conversion and the label ("QA time") are the model's: `#label`, `#format_amount(value)`.

## 5. API and interface changes

All keys camelCase on the wire, resources are Alba, types generated (`bin/rails typelizer:generate`, `ts:routes`), nothing generated is edited by hand.

**Entries of a task** (the same shape as `statistics`/`gates`: `scope module: :task` in `config/routes/web.rb`):

| Route | Action |
| --- | --- |
| `GET  /api/v1/projects/:project_id/board/tasks/:task_id/budget_entries` | list, with `spent`, `stopped`, `label` |
| `POST …/budget_entries` | create `{ measure, boardColumnId?, limitValue }` |
| `PATCH …/budget_entries/:id` | change `limitValue` |
| `DELETE …/budget_entries/:id` | delete |

`Api::V1::Projects::Board::Task::BudgetEntriesController < Task::ApplicationController`, with `BudgetEntriesPolicy` as the `StatisticsPolicy` pair (`Web::Company::Projects::Board::Task::…` base, `Api::V1::…` subclass): `index?` is `project_accessible?`, the writes are `project_writable?` ("anyone who can edit the task", the same rule as `ColumnsPolicy` and task updates). The controller turns the request into named parameters and calls `TaskBudgets::Entries` (`create!`, `update!`, `destroy!`); a refusal is a named error (`TaskBudgets::Entries::Invalid`) mapped to 422 `{ errors: [...] }` as in `columns_controller#destroy`. `BudgetEntryResource` renders `{ id, measure, boardColumnId, columnName, limitValue, spent, label, stopped, stoppedWorkflowName }`.

**Project default total** is a card on the project settings page, saved with the existing **Save changes**: `Web::Company::Projects::SettingsController#update` gets a `task_budgets` param group next to `concurrency`, applied in the same transaction (all or nothing) by `TaskBudgets::Defaults.replace!(project:, column: nil, entries:)`; `settings_project_props` gets `taskBudgets`. Authorization is the page's existing `SettingsPolicy`.

**Column budgets** are saved with the column: `Api::V1::Projects::Board::ColumnsController#update` (and `create`) accept `budget: [{ measure, limitValue }]` and call `TaskBudgets::Defaults.replace!(project:, column:, entries:)`. `BoardColumnResource` gets `budget` (the rows, `[]` by default); the column row in `BoardSettingsDialog` shows it compactly (one line "No budget", or "Time 30 min, Runs 3"). Only a column with a workflow binding shows the field.

**Card.** `BoardTaskResource` gets `budget`: `{ nearest: { label, spent, limit, ratio } | null, entries: [...], stopped: { label, workflowName } | null }` or `null`. It is a model method `BoardTask#budget_status`, fed for a page of cards by one batched call (`TaskBudgets::Spend.preload(tasks)`, the model keeps the result in a writer on the instance: the same shape as `WorkflowRun.recent_by_task`), not one query per card. Tasks with no entries do not query. The frontend: `BudgetBar` and `BudgetPopup` next to `LatestRunTile` in `app/frontend/pages/Projects/Board/`, used by the card (`SortableTaskCard`) and `TaskDetailSidebar`; an entries editor in `TaskDetailSidebar` (new tab section) using `apiRequest`/`apiMutate` with local loading state.

## 6. Edge cases and risks

- **Soft cap.** Overshoot by in-flight runs (time, cost, tokens grow while they run) and by simultaneous starts (§3.3). The limit stops the *next* run, as the task asks; it is not a ceiling on spend.
- **Cost is delayed.** `usage_statistics` fills as the agent reports usage; an agent runtime that reports late lets one more run in. Stated in the UI help text.
- **Shared workflow between columns.** Two columns with the same workflow each have their own column entry; a run of that workflow is covered by both, and also counts toward both. A manual launch of that workflow from elsewhere counts for the column as well, because the task defines a column's runs by workflow, not by where it was started.
- **A column's workflow changes later.** Its column entries then count the *new* workflow's runs (the old runs stop counting for it). Accepted: the description defines a column's runs as "the ones the column's workflow started"; recording the column on `workflow_runs` was considered and not chosen, to avoid a column on a hot table and a backfill.
- **Column deleted.** `ON DELETE CASCADE` removes its default rows and task entries. `BoardColumn` cannot be destroyed while it holds tasks, so only unused columns are affected.
- **Run in the `pending` state counts as a run.** A run the relay never dispatches still takes one of the task's runs; a failed run counts as well (it spent a start). A person can raise the limit.
- **Query cost.** The check runs on every launch of a task that has entries. Cost is one grouped query joined to `step_runs` and `usage_statistics`; tasks with no entries skip it. If a task with thousands of runs makes it slow, add counters behind `TaskBudgets::Spend`.
- **Flag off but enforcing** (§3.8). Support must know that the flag does not disable budgets.
- **Time measure uses wall clock** (a paused run waiting for a person counts), as the existing run duration does.
- **Resume re-fires only column auto-triggers** (§3.7). A tracker or webhook launch that was refused is not replayed.
- **Public repository.** Nothing in this document, the tests or the PR carries production identifiers.

## 7. Decisions and assumptions

| # | Decision | Source |
| --- | --- | --- |
| D1 | Spend is computed on read, not stored. | Task ("the design says whether…"); §3.1 |
| D2 | The check is in `WorkflowService.enqueue`. | Code: all launch routes end there (§2); the existing refusal reporting |
| D3 | The budget and worker admission are independent; admission is not changed. | Task comment (asks for the relation); `worker-priorities.md` §2 and the SaaS-only scope of admission |
| D4 | Existing tasks get no entries; spend counts from the deploy (`budget_counted_from`). | Task, requirement 1 and 3 |
| D5 | Raising or removing an entry restarts a stopped column auto-trigger only. **Reviewer: confirm.** | Task: "how the task goes on". No rule given; this is the least surprising one |
| D6 | The flag hides UI only; the one exception is that the card's `budget` payload is skipped when the flag is off. **Reviewer: confirm.** | Task, requirement 7 |
| D7 | Column entries match runs by the column's current workflow, not by a column stored on the run. | Task, requirement 2 |
| D8 | Time counts from `execution_started_at` (wall clock, queue wait excluded), live runs up to now. | `duration_seconds` ransacker; Analytics tab |
| D9 | `runs` counts every run created for the task in any state. | Task: "the number of runs" |
| D10 | Anyone with `project_writable?` edits entries; defaults follow the project settings and column editing permissions. | `ColumnsPolicy`; task requirement 4 |
| D11 | Defaults live in rows, not in `projects.settings` or `board_columns` columns. | §4; the implementation patterns' rule for JSONB (`settings` is for free-form, not for rows that are copied) |

No question blocks the design.

## 8. Implementation steps

Each step ends with its tests passing; one pull request for the task.

1. **Migration and models.** `task_budget_defaults`, `task_budget_entries`, `board_tasks.budget_counted_from`; `TaskBudgetDefault`, `TaskBudgetEntry`, associations, validations, predicates (§4). Factories with sequences. Flag in `config/feature_flags.yml`.
2. **Spend.** `WorkflowRun.budget_spend_by_workflow` scope; `TaskBudgets::Spend` (`for(task)`, `preload(tasks)`).
3. **Gate.** `TaskBudgets::Gate.stop_for`, `TaskBudgetEntry#record_stop!`; the call in `WorkflowService.enqueue`; the refusal message.
4. **Seeding.** `TaskBudgets::Seeding`, `BoardTask after_create`.
5. **Entries and defaults services.** `TaskBudgets::Entries`, `TaskBudgets::Defaults`, `TaskService.resume_column_trigger`.
6. **Controllers, policies, routes, resources.** `BudgetEntriesController` + policy, `SettingsController` and `ColumnsController` params, `BoardTaskResource#budget`, `BoardColumnResource#budget`; regenerate types and routes.
7. **Frontend.** `BudgetBar`, `BudgetPopup`, entries editor in `TaskDetailSidebar`, project settings card, column field in `BoardSettingsDialog`; all behind `features.taskBudgets`.
8. **Docs, same PR** (`AGENTS.md` rules): user guide and its portal mirror (`docs/user-guide/` ↔ `app/frontend/pages/Docs/data/pages/`), `CHANGELOG.md` entry under **Boards** (check `docs/product/changelog-product-areas.md` for the area name), and this document's status line (`Built <date> (#PR)`).

## 9. Testing approach

Follow `docs/testing.md`; no fixtures, factories with sequences, no `any_instance`.

- `test/models/task_budget_entry_test.rb`, `task_budget_default_test.rb`: validations (positive limit, uniqueness for null and non-null column, tenant column), predicates.
- `test/models/board_task_test.rb`: seeding on create through each of the four creation paths (service tests for `TriggerEngine#create_subject_task`, `InternalTools::BoardCreateTask`, `Feedback::BoardDestination`), none when no defaults, existing tasks unchanged after a default changes.
- `test/services/task_budgets/spend_test.rb`: each measure; a live run counted up to now; a session counted once; the `budget_counted_from` cutoff; column entry by workflow; two columns on one workflow.
- `test/services/task_budgets/gate_test.rb` and `test/services/workflow_service_test.rb`: a used-up total entry and a used-up column entry refuse; an entry of another column does not; a run with no task is not checked; a started run's later step is not refused; the stop marker is set; the error message names the entry. `test/services/trigger_engine_test.rb`: a refused column auto-trigger posts the system comment and the dispatch is `skipped`.
- `test/services/task_budgets/entries_test.rb`: raising clears the marker and restarts the column auto-trigger (with and without a gate, a task that has moved on, a manual trigger); deleting does the same.
- Controller tests for `BudgetEntriesController`, `SettingsController` (all-or-nothing with the concurrency group), `ColumnsController`: authorization by role, tenant (a column of another project refused), camelCase responses.
- `test/config/feature_flags_registry_test.rb` passes with the new flag.
- Vitest: `BudgetBar` (the entry closest to its limit), `BudgetPopup` (absolute values), entries editor, and that nothing renders with the flag off.
- A system test is not needed: the check is a service-level rule.

## 10. Deferred questions

- **Budgets for a run's own steps, or stopping a running run.** Out of scope: the task says only new runs are stopped.
- **Budgets on a project or company level (a total across tasks), and notifications when an entry nears its limit.** Not requested.
- **Backfilling defaults to existing tasks** (a one-off script or a button "apply defaults"). Not requested; D4 lets a person add entries by hand.
- **Stored counters** (§3.1), until the read query is shown to be slow.
- **A rule to resume other launch sources** (§3.7) after a raise.
- **Refusing a later step of a run that has started** (`retry_step_in_place`). Treated as part of a started run.
