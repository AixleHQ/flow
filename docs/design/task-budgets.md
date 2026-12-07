# Task budgets: cap what a task may spend

**Status:** Built 2026-12-07 (#1030), from design round 4 (earlier rounds and the Challenge are decided in the task's comments). Departures from the proposal: `ColumnsController#create` takes no `budget` (a new column has no workflow bound yet, so there is nothing to budget); the stored spend is written by two upserts (the two partial unique indexes cannot be one statement).
**Audience:** the developer who implements #320 once this document is merged.
**Related:** [session-tool-usage-analytics.md](./session-tool-usage-analytics.md) (the task Analytics tab), [worker-priorities.md](./worker-priorities.md) and [session-admission-queue/](./session-admission-queue/) (worker admission), [../architecture/feature-flags.md](../architecture/feature-flags.md), [../user-guide/runtimes.md](../user-guide/runtimes.md) (which runtimes meter credits, not tokens).

## 1. Overview

A task's runs can keep spending time, money and tokens with nobody watching. A **task budget** caps one measure (time, cost, tokens, runs) over all of the task's runs, or over the runs of one workflow. When a limit is used up (spent >= limit), no new run it covers starts. A run that has started is never stopped. A person raises the budget, corrects the task or cancels it, then starts the run again: nothing restarts by itself.

| Question | Decision |
| --- | --- |
| What a budget attaches to | A **workflow**, not a column. A column relates to a budget only through the workflow bound to it; the column's budget field in the board settings edits that workflow's budget. A workflow bound to two columns has one budget and one spend. §3.2 |
| Defaults | Inherited, not copied. `task_budget_defaults`: one wide row per `(project, workflow)`, workflow null = the whole task. A task's row in `task_budgets` overrides a measure with another limit or "no limit for this task". §3.2, §4 |
| Is spend stored? | Yes, for the card. `task_budgets` holds a spend per measure (completed runs) for the whole task and for each workflow, written by a job after a run ends. Nothing is computed when the board is read. The launch check does not read it: it computes fresh. §3.1, §3.3, §3.6 |
| Which runs count | **The card** counts completed runs only (terminal state), from the stored rows. **The launch check** counts every run of the task, unfinished ones too, with what they have used so far. §3.1, §3.3 |
| Where is the check? | `WorkflowService.enqueue`, the one place every run of a task is created. It computes the one task's spend fresh, over all its runs, and reads the stored rows only for limits, not spend. §3.3 |
| Worker admission | Unchanged and independent. §3.4 |
| "Used up" | Computed: spent >= limit. No stop marker, no cutoff date. §3.5 |
| After a limit is raised | Nothing restarts. §3.5 |
| Tokens and credit runtimes | The tokens measure stays. A run whose runtime reports no tokens adds 0. §3.1 |
| Feature flag | `task_budgets`, scope `company`, `client: true`. Gates the UI and enforcement. §3.7 |

## 2. Today (what the design builds on)

- **Every run of a task is created by `WorkflowService.enqueue`** (`app/services/workflow_service.rb`). The callers: the run drawer (`Web::Company::Projects::WorkflowRunsController#create`, via `start`), the MCP tool `PersonalTools::TriggerWorkflow`, `TriggerEngine.fire_workflow` (column auto and manual triggers, tracker, webhook, pull request, email, schedule, chat triggers), and `WorkflowService.retry_closed_run` (a retry of a run). `enqueue` already *refuses* a run by returning an unsaved run with `errors` (deleted workflow, runner, credentials, mode, data flow). Each caller already shows such an error: the controller as an alert, `TriggerEngine` as a skipped `TriggerDispatch` with the reason, and `comment_on_refused_column_launch` as a system comment on the card for a column trigger.
- **A column's workflow** is `board_column.column_workflow_binding.workflow_id` (`ColumnWorkflowBinding`, one per column).
- **Task statistics** (`TaskStatisticsService`, behind `Api::V1::Projects::Board::Task::StatisticsController`) already sums over `WorkflowRun.where(board_task_id:)`: cost and tokens from `usage_statistics` joined through `step_runs.terminal_session_id`, time as `completed_at - execution_started_at` of *finished* runs (`WorkflowRun::EXECUTION_SECONDS_SQL`, scope `timed`).
- **A session's usage is only mirrored onto `terminal_sessions` (`cost_cents`, `total_tokens`) when it ends** (`TerminalSession#assign_usage_totals`). While it runs, the live numbers are in `usage_statistics`, which `UsageStatistics::Accumulator` updates. `WorkflowRun.with_total_cost_cents` already reads `usage_statistics` for the sessions of a run's step runs, counting each session once.
- **Worker admission** (`SessionAdmissionService`, `SessionAdmissionOrder`, `docs/design/worker-priorities.md`) queues a `TerminalSession` of a run that already exists and starts it when a worker is free. It decides *when* a session runs, never *whether*.
- The board already batches per-card data for a page of tasks (`WorkflowRun.recent_by_task(task_ids, limit:)`, `BoardColumn.with_tasks_count`).

## 3. Approach

### 3.1 What spend is

A task's spend is a sum over the task's runs, taken from rows that exist already: `workflow_runs`, their `step_runs` and the sessions' `usage_statistics`. Two readers count it differently:

- **The card** shows the sum over **terminal** runs (`completed`, `failed`, `cancelled`), stored in `task_budgets` (§3.6). A lag there is fine.
- **The launch check** (§3.3) computes the sum fresh over **all** the task's runs: terminal runs, plus runs that have not ended, with what they have used so far.

A run usually moves the card to the next column itself, so the next column's run starts before the current one has ended. A check that saw only terminal runs would miss the run still going.

| Measure | Unit | Definition, per terminal run |
| --- | --- | --- |
| `runs` | runs | 1 per run, whatever its state. On the card only terminal runs count; in the launch check a pending, running or paused run counts too. |
| `time` | seconds | `GREATEST(0, completed_at - execution_started_at)`; for a run that has not ended in the launch check, `now - execution_started_at`. A run that never left the admission queue (`execution_started_at` null) is 0. This is the `duration_seconds` expression of `WorkflowRun`, so time waiting for a worker is not spent budget, and a pause waiting for a person counts. It agrees with the Analytics tab's `totalDurationSeconds`. |
| `cost` | cents | `SUM(usage_statistics.cost_cents)` over the distinct sessions of the run's step runs. `usage_statistics` is updated while a session runs, so a run in progress shows what it has used so far. |
| `tokens` | tokens | Input + output + cache read + cache write (`UsageStatistic::TOTAL_TOKENS_SUM_SQL`), same sessions. |

**The card shows completed runs only.** There is no live part and no ticking time on the client. If live spend on the card is needed later, it is a separate task. The launch check is the only reader that counts unfinished runs, so a loop that starts runs in a row is caught as soon as what the running ones have used reaches the limit.

`TaskStatisticsService` is not reused as a class (it builds gates, breakdowns and tool usage, and counts differently). The budget reuses its definitions through two named scopes:

```ruby
# app/models/workflow_run.rb
scope :budget_spend_by_workflow, ->(task) { ... }        # terminal runs of the task => rows: workflow_id, runs, seconds, cost_cents, tokens
scope :budget_spend_by_workflow_live, ->(task) { ... }   # all runs of the task, unfinished ones with usage and time so far => the same rows
```

The job derives both stored rows from the first: the whole-task row sums every returned row; the workflow row is the one for its `workflow_id`. The gate uses the second the same way. The two share the per-run expressions and differ only in the state filter and in the time of a run that has not ended (`COALESCE(completed_at, now())`).

**Tokens and runtimes that meter credits.** `kiro_cli` and `copilot_cli` report credits, not tokens (`docs/user-guide/runtimes.md`), so their sessions add 0 to a tokens limit today. The measure stays because tokens will be counted for them later, and the sum then picks them up with no change. The UI help text says the tokens limit counts only runs whose runtime reports tokens. No conversion from credits.

### 3.2 Budgets, inheritance and the column field

A **limit** is `(workflow or none, measure, value)`. "None" is the whole task. Defaults are in `task_budget_defaults`, a task's own in `task_budgets` (§4). **The effective limit** of a measure for `(task, workflow)`:

| Task row's `<measure>_unlimited` | Task row's `<measure>_budget` | Effective limit |
| --- | --- | --- |
| true | any | none: no limit for this task |
| false | set | the task's value (an override of the default, or an own limit) |
| false | null, or no task row | the default row's `<measure>_budget` for the same `(project, workflow)`; none if there is no default |

The spend is always the task row's `<measure>_spend`; **no row means zero**. `TaskBudgets::Status.for(task)` (and `.preload(tasks)` for a page) returns the entries: one per `(workflow, measure)` that has an effective limit, each with `source` (`inherited`, `overridden`, `own`), `limit`, `spent`, `used_up?`, `ratio`, `label`. A change to a default applies at once to every task that does not override that measure, because nothing is copied.

**Column relation.** A column has no budget of its own. The column's budget field in the board settings reads and writes the default row of the workflow bound to the column now (`column_workflow_binding.workflow_id`). Consequences:
- a workflow bound to two columns has one budget and one spend, so both columns show and edit the same numbers;
- changing a column's workflow recomputes nothing: the column then shows the new workflow's budget and spend;
- a column without a workflow binding has no budget field;
- a task's entry for a workflow counts that workflow's runs of the task wherever they were started (a manual or MCP launch counts too).

### 3.3 Where the check sits

In `WorkflowService.enqueue`, right after the "workflow has been deleted" error and before credential or runner validation, so no work is done for a run that will not start:

```ruby
if task && Feature.enabled?(:task_budgets, company: task.company) &&
   (stop = TaskBudgets::Gate.stop_for(task: task, workflow: workflow))
  run.errors.add(:base, stop.message)   # "Task budget used up: QA time, 30 min of 30 min. QA agent did not start."
  return run
end
```

`TaskBudgets::Gate.stop_for` loads the limits: the task's rows for `workflow_id IS NULL` and `workflow_id = workflow.id` and the two default rows (one query each). With no effective limit it returns with no further work. Otherwise it runs `WorkflowRun.budget_spend_by_workflow_live(task)` once, takes the whole-task spend (the sum of the returned rows) and the launched workflow's spend (its row), and returns the first used-up entry (whole task first). It does not read the `*_spend` columns. It covers every launch route in §2 and a retry of a closed run (a new run), and skips a run with no task.

**The check computes the one task's spend fresh, over all its runs.** The runs the check must count include ones that have not ended: a run moves the card to the next column before it ends, and the next column's run starts then. The stored rows hold terminal runs only and lag by the job's delay, so reading them would miss exactly that run. The query is for one task, over its own runs, their step runs and the sessions' `usage_statistics`, on the launch path only. A stale card never decides a launch. A run counted while running that later ends is counted once: the state decides which scope sees it, and each run is one row. The cap stays soft: runs that start between the check and the next check, and what a running run spends after the check, can overshoot.

The refusal names the workflow that did not start and the used-up entry, and reaches the person through the channel each route already has (system comment for a column trigger via `comment_on_refused_column_launch`, alert in the run drawer, tool error over MCP, skipped `TriggerDispatch`). It does **not** cover `retry_step_in_place`, `approve_step` and `skip_step`: they continue a started run.

### 3.4 Relation to worker admission

Unchanged. Admission queues sessions of runs that exist and decides when, never whether; it is SaaS-only, while budgets apply everywhere. A refused run creates no `WorkflowRun`, `StepRun` or session, so it never enters the admission queue. A run waiting in the queue is a started run: the launch check counts it as a run, with time 0 until it leaves the queue; the card counts it once it ends.

### 3.5 A used-up limit, and going on

"Used up" is `spent >= limit` on the effective entry; nothing is stored. `TaskBudgets::Status` computes it from the stored rows for the card, and `Gate` from the fresh spend for the check, with one shared comparison (`TaskBudgets::Entry#used_up?`). After a limit is raised, removed or overridden, the next launch passes the check. Nothing starts by itself: the person starts the run again (Run on the task, or moving the card).

### 3.6 How spend is written

`TaskBudgets::RecordSpendJob` (one task, idempotent) runs after commit, never inside the run's or session's transaction, when:

| Event | Where |
| --- | --- |
| A run reaches a terminal state | `WorkflowRun` `after_commit` on `saved_change_to_state?` to a terminal state. The implementer greps for writers of `workflow_runs.state` that skip callbacks (`update_all`) and routes them through the model, per the `update_all` rule in `implementation-patterns.md`. |
| A session's final usage arrives (totals mirrored onto `terminal_sessions`) | `Sessions::Lifecycle#schedule_effects`, for the session's run's task, next to `notify_run`. Covers cost and tokens a runtime reports after the run ended. |

The job calls `TaskBudgets::SpendRecorder.record!(task, workflow_id:)`:
1. Run `WorkflowRun.budget_spend_by_workflow(task)` (terminal runs only). **Recompute, never add**, so a repeated or reordered job gives the same result.
2. Upsert two rows of `task_budgets` in one statement (`upsert_all` on the unique indexes): the whole-task row (`workflow_id` null, the sum) and the run's workflow row, writing only the four `*_spend` columns, so the limits in those rows are untouched.
3. Hold `pg_advisory_xact_lock` keyed on the task id around steps 1-2 (reuse the repo's advisory-lock helper if there is one), so an older computation cannot overwrite a newer one.

Rows are written for **every task with runs**, whatever its budgets and whatever the flag says, so turning the flag on or adding a default needs no rebuild. An event concerns one run, so only that run's workflow row and the whole-task row change.

**Nothing is computed when the board is read and nothing is backfilled at release.** A task from before the release shows what its rows hold (no row = zero) and is corrected by its next completed run; until then its spend may be wrong. That is accepted.

### 3.7 Feature flag

```yaml
task_budgets:
  description: Task budgets: budget settings, limits on a task, the bar and popup on the card, and the refusal of runs when a limit is used up (docs/design/task-budgets.md).
  owner: "@AixleHQ/board"
  kind: release
  scope: company
  default: false
  client: true
  remove_by: 2027-04-30
```

- **UI.** The frontend reads `features.taskBudgets` (`FeaturesResource`) and hides the project budget card, the column budget field, the task's budget editor, and the bar and popup of the card.
- **Enforcement.** `WorkflowService.enqueue` checks the flag first. Off: no budget refuses a run, even if limits exist.
- **Payload.** The card's `budget` attribute has no flag condition; the frontend hides it. A task with no row costs no extra query beyond the page's two batched reads. Write endpoints do not read the flag.
- The spend job ignores the flag (§3.6).

## 4. Data model

One migration (version from the clock via `bin/rails generate migration`, never typed). Two wide tables; no `measure` column, no jsonb.

```
task_budget_defaults
  id
  project_id      bigint not null  FK projects, on_delete cascade
  workflow_id     bigint null      FK workflows, on_delete cascade   (null = the whole task)
  time_budget     bigint null      check null or > 0   (seconds)
  cost_budget     bigint null      check null or > 0   (cents)
  tokens_budget   bigint null      check null or > 0
  runs_budget     bigint null      check null or > 0
  created_at, updated_at
  unique (project_id) where workflow_id is null
  unique (project_id, workflow_id) where workflow_id is not null

task_budgets
  id
  board_task_id   bigint not null  FK board_tasks, on_delete cascade
  workflow_id     bigint null      FK workflows, on_delete cascade   (null = the whole task)
  time_budget, cost_budget, tokens_budget, runs_budget          bigint null, check null or > 0   (null = inherit the default)
  time_unlimited, cost_unlimited, tokens_unlimited, runs_unlimited   boolean not null default false  (no limit for this task)
  time_spend, cost_spend, tokens_spend, runs_spend              bigint not null default 0
  created_at, updated_at
  unique (board_task_id) where workflow_id is null
  unique (board_task_id, workflow_id) where workflow_id is not null
```

- Two partial unique indexes per table, because a plain unique index lets several null `workflow_id` rows through.
- `<measure>_unlimited` and a non-null `<measure>_budget` are exclusive (check constraint and model validation).
- A task row exists for its spend, so a row may hold no limits at all. A default row with all four limits null is deleted by `Defaults.replace!`.
- The measures are a constant list (`TaskBudgets::MEASURES = %i[time cost tokens runs]`) so code loops over the four column triples instead of repeating them.
- Models `TaskBudgetDefault`, `TaskBudget`; `workflow_id` validated with `tenant_ids: { model: Workflow }` and to belong to the project. `BoardTask has_one :whole_budget`/`has_many :task_budgets, dependent: :destroy`; `Project has_many :task_budget_defaults, dependent: :destroy`. Unit conversion and labels ("QA time") are the models' (`#label`, `#format_amount`). Deleting a workflow cascades its rows; the whole-task row stays correct because it is recomputed from runs.

## 5. API and interface changes

Keys camelCase on the wire, Alba resources, generated types (`bin/rails typelizer:generate`, `ts:routes`), nothing generated edited by hand.

**Budget of a task**, a singular nested resource (`scope module: :task` in `config/routes/web.rb`, as `statistics`):

| Route | Action |
| --- | --- |
| `GET   /api/v1/projects/:project_id/board/tasks/:task_id/budget` | the effective entries: `{ entries: [{ workflowId, workflowName, measure, limit, spent, source, usedUp, label }] }` |
| `PATCH /api/v1/projects/:project_id/board/tasks/:task_id/budget` | `{ workflowId?, measure, mode, limitValue? }` with `mode` `limit` (set the task's value), `unlimited` (no limit for this task) or `inherit` (clear the task's value and flag; with no default this deletes an own entry) |

`Api::V1::Projects::Board::Task::BudgetsController < Task::ApplicationController`, `BudgetsPolicy` as the `StatisticsPolicy` pair (`show?` is `project_accessible?`, `update?` is `project_writable?`). It calls `TaskBudgets::Overrides.apply!`; a refusal is a named error mapped to 422 `{ errors: [...] }`. `unlimited` with no default to override is allowed but pointless, so it is refused as invalid.

**Project default total**: a card in project settings, saved with **Save changes**: `Web::Company::Projects::SettingsController#update` takes a `task_budgets` param group next to `concurrency`, applied in the same transaction by `TaskBudgets::Defaults.replace!(project:, workflow: nil, limits:)`; `settings_project_props` gets `taskBudgets`.

**Column budget**: saved with the column. `Api::V1::Projects::Board::ColumnsController#update` (and `create`) accept `budget: { time, cost, tokens, runs }` (null = none) and call `Defaults.replace!(project:, workflow: column's workflow, limits:)`. `BoardColumnResource` gets `budget` (that workflow's default, `null` when none) and `budgetShared: true` when another column of the board has the same workflow, so the dialog can say the budget is shared. Shown compactly ("No budget", "Time 30 min, Runs 3"), only for a column with a workflow.

**Card.** `BoardTaskResource` gets `budget`, `null` when the task has no effective limit, else

```
{ nearest: { label, spent, limit, ratio }, usedUp: { label, workflowName? } | null,
  entries: [{ label, measure, spent, limit, source, usedUp }] }
```

`nearest` is the entry with the largest `spent / limit` (ratio capped at 1); `usedUp` is the first used-up entry. Built by `BoardTask#budget_status`, fed for a page by `TaskBudgets::Status.preload(tasks)`: two queries per page (the tasks' rows, the project's default rows), kept on the instance as `WorkflowRun.recent_by_task` does. `tasks_controller` and `boards_controller` call it next to `recent_by_task`. No `asOf`, no `ticking`.

Frontend: `BudgetBar` and `BudgetPopup` next to `LatestRunTile` in `app/frontend/pages/Projects/Board/`, used by `SortableTaskCard` and `TaskDetailSidebar` (which also gets the editor), all behind `features.taskBudgets`. Time shows the stored value; it does not tick.

## 6. Edge cases and risks

- **Soft cap.** Simultaneous starts, running runs, and the job's lag after a run ends can overshoot. The limit stops the *next* run; it is not a ceiling. The launch check counts running runs, so a loop is caught once what its runs have used reaches the limit; it can still overshoot by what runs spend after the check passes.
- **Card and check can disagree.** The card shows completed runs from the stored rows; the check counts running ones too. A refusal can name an entry the card does not yet show as used up, until the running run ends. The refusal message gives the spent and limit values it used.
- **Cost of the check.** One aggregate over one task's runs per launch, only when an effective limit exists and the flag is on.
- **Whole history counts.** A default added later can make old tasks refuse their next run. Accepted. The settings text says it.
- **Tasks from before the release.** No rows, so spend 0 until their next completed run; until then it may be wrong (accepted).
- **A default changes under tasks.** It applies at once to tasks without an override; a refusal after a lowered default shows the entry as `inherited`.
- **Shared workflow between columns.** One budget, one spend. The dialog says so.
- **A column's workflow changes.** The column shows the new workflow's budget; the old one's default row and spend stay with that workflow.
- **Workflow deleted.** Its default and task rows cascade.
- **Cost reported late.** Covered by the session-end job; a runtime that reports after that appears at the task's next completed run.
- **Writers that skip callbacks.** A run state written with `update_all` would not enqueue the job; fix the writers (§3.6).
- **Concurrent jobs.** The advisory lock and recompute-not-add keep the rows consistent.
- **Flag off, rows present.** No refusal and no UI; the job keeps writing.
- **Public repository.** Nothing in this document, the tests or the PR carries production identifiers or board ids.

## 7. Decisions and assumptions

| # | Decision | Source |
| --- | --- | --- |
| D1 | Spend is stored, in two wide tables; no cache table, no jsonb, no fresh compute on read. | Alex's decision on the task (07.12) |
| D2 | The check is in `WorkflowService.enqueue`; a started run's steps are not checked. | Accepted; code (§2) |
| D3 | Worker admission is unchanged and independent. | Alex's decision on the task (06.12) |
| D4 | Defaults are inherited and overridden; a default change applies at once; nothing is copied. | Alex's decisions on the task (06.12, 07.12) |
| D5 | After a limit is raised nothing restarts. | Alex's decision on the task (06.12) |
| D6 | Soft cap; "used up" is computed; the whole history counts. | Alex's decision on the task (06.12, 07.12) |
| D7 | Budgets attach to a workflow; a column relates to a budget through its workflow. A workflow bound to two columns has one budget and one spend. | Alex's decision on the task (07.12) |
| D8 | Time is from the run's real start to its end (to now for a run that has not ended, in the check), a pause counts. | Accepted (06.12); Alex's correction (07.12) |
| D9 | `runs` counts every run in any state in the launch check; on the card, terminal runs only. | Alex's decisions on the task (06.12, 07.12) |
| D10 | Permissions as for editing the task; defaults in project and board settings. | Accepted (06.12) |
| D11 | Defaults are one wide row per `(project, workflow)`, overridden per measure by the task's row. | Alex's decision on the task (07.12) |
| D12 | The flag gates the UI and enforcement; the card's `budget` has no flag condition. | Alex's decisions on the task (06.12, 07.12) |
| D13 | The tokens measure stays; runs from runtimes that report no tokens add 0. | Alex's decision on the task (07.12) |
| D14 | The job recomputes the card's sums from terminal runs, writes whole-task and run's-workflow rows for every task with runs, no backfill; the card has no live part, `settled_through`, `asOf` or ticking. | Alex's decision on the task (07.12) |
| D15 | The launch check computes the one task's spend fresh over all its runs, unfinished ones included (time up to now, usage so far). It does not read the stored rows. | Alex's decision on the task (07.12) |
| D16 | The Challenge's five simplifications are not taken. | Alex's decision on the task (07.12) |

No question blocks the design.

## 8. Implementation steps

One pull request for the task, each step ending with its tests passing.

1. **Migration and models.** The two tables (§4), `TaskBudgetDefault`, `TaskBudget`, `TaskBudgets::MEASURES`, factories with sequences. The flag in `config/feature_flags.yml`.
2. **Spend.** `WorkflowRun.budget_spend_by_workflow`, `TaskBudgets::SpendRecorder`, `RecordSpendJob`, the `WorkflowRun` and `Sessions::Lifecycle#schedule_effects` hooks; route state writers that skip callbacks through the model.
3. **Status.** `TaskBudgets::Status` (`for`, `preload`) with the inheritance table of §3.2.
4. **Gate.** `WorkflowRun.budget_spend_by_workflow_live` (next to `budget_spend_by_workflow`, sharing its per-run expressions), `TaskBudgets::Gate.stop_for` and the call in `WorkflowService.enqueue` (flag first).
5. **Services.** `TaskBudgets::Defaults.replace!`, `TaskBudgets::Overrides.apply!`.
6. **Controllers, policies, routes, resources.** §5; regenerate types and routes.
7. **Frontend.** `BudgetBar`, `BudgetPopup`, the task editor, the project settings card, the column field; all behind `features.taskBudgets`.
8. **Docs, same PR** (`AGENTS.md`): user guide and its portal mirror, `CHANGELOG.md` entry (area from `docs/product/changelog-product-areas.md`), and this document's status line (`Built <date> (#PR)`).

## 9. Testing approach

Follow `docs/testing.md`; factories with sequences, no `any_instance`.

- Model tests for `TaskBudgetDefault` and `TaskBudget`: positive-or-null limits, unlimited exclusive with a limit, both uniqueness indexes with a null workflow, tenant workflow.
- `test/services/task_budgets/spend_recorder_test.rb`: each measure from terminal runs; a running or pending run adds nothing to the stored rows, `runs` included; a session counted once; a run with no tokens adds 0 tokens; both rows written, limits untouched; recompute is idempotent and a repeat changes nothing; a task with no budgets still gets rows; late usage after the run ended is picked up by the session-end job.
- Job and hook tests: enqueued after commit on a terminal state and on session end, not on start or usage.
- `test/services/task_budgets/status_test.rb`: inherited, overridden, unlimited, own limit, a default changed after the task exists, no row means zero spend, two columns sharing one workflow show one budget.
- `test/services/task_budgets/gate_test.rb` and `test/services/workflow_service_test.rb`: **a running run of the previous column pushes the task over its limit (time so far, usage so far, or the run count), so the next column's run is refused**; the same limit passes when that run is absent; a pending run counts as a run; the check does not read the stored rows (their spend left at zero does not let a run through); a used-up whole-task and workflow limit refuse; another workflow's does not; no task is not checked; a started run's later step is not refused; the flag off never refuses; a raised limit lets the next launch pass; the message names the entry and the workflow. `trigger_engine_test.rb`: a refused column trigger posts the system comment and the dispatch is `skipped`.
- Controller tests for `BudgetsController`, `SettingsController` (all-or-nothing with the concurrency group), `ColumnsController` (edits the column's workflow default; shared flag) and the card payload (query count for a page does not grow per card): role, tenant, camelCase.
- `test/config/feature_flags_registry_test.rb` passes with the new flag.
- Vitest: `BudgetBar` (entry nearest its limit), `BudgetPopup` (absolute values), the editor (override, unlimited, inherit), nothing rendered with the flag off.

## 10. Deferred questions

- **Live spend of runs in progress on the card** (and a ticking time). The launch check already counts them; the card does not. A separate task if needed.
- **Backfill of rows for tasks from before the release.** Accepted as wrong until their next completed run.
- **Stopping a running run, or refusing a later step of a started run.** Only new runs are stopped.
- **Budgets across tasks, and notifications near a limit.** Not requested.
- **Counting credits for credit-metering runtimes as tokens.** Waits for those runtimes to report tokens.
- **Restarting a refused launch after a raise.** Decided against.
