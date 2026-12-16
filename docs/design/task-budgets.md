# Task budgets: cap what a task may spend

**Status:** Built 2026-12-07 (#1030), from design round 4 (earlier rounds and the Challenge are decided in the task's comments). Departures from the proposal: `ColumnsController#create` takes no `budget` (a new column has no workflow bound yet, so there is nothing to budget); the stored spend is written by two upserts (the two partial unique indexes cannot be one statement). Round 5 (Alex's decision on Review Result): the API mirrors the stored rows, the frontend resolves the effective limit and builds the text, and spend is recomputed in place, in the transaction that ends a session or a run, with no job.
**Audience:** the developer who implements #320 once this document is merged.
**Related:** [session-tool-usage-analytics.md](./session-tool-usage-analytics.md) (the task Analytics tab), [worker-priorities.md](./worker-priorities.md) and [session-admission-queue/](./session-admission-queue/) (worker admission), [../architecture/feature-flags.md](../architecture/feature-flags.md), [../user-guide/runtimes.md](../user-guide/runtimes.md) (which runtimes meter credits, not tokens).

## 1. Overview

A task's runs can keep spending time, money and tokens with nobody watching. A **task budget** caps one measure (time, cost, tokens, runs) over all of the task's runs, or over the runs of one workflow. When a limit is used up (spent >= limit), no new run it covers starts. A run that has started is never stopped. A person raises the budget, corrects the task or cancels it, then starts the run again: nothing restarts by itself.

| Question | Decision |
| --- | --- |
| What a budget attaches to | A **workflow**, not a column. A column relates to a budget only through the workflow bound to it; the column's budget field in the board settings edits that workflow's budget. A workflow bound to two columns has one budget and one spend. §3.2 |
| Defaults | Inherited, not copied. `task_budget_defaults`: one wide row per `(project, workflow)`, workflow null = the whole task. A task's row in `task_budgets` overrides a measure with another limit or "no limit for this task". §3.2, §4 |
| Is spend stored? | Yes, for the card. `task_budgets` holds a spend per measure (completed runs) for the whole task and for each workflow, recomputed in place, in the transaction that ends a session or a run. Nothing is computed when the board is read. The launch check does not read it: it computes fresh. §3.1, §3.3, §3.6 |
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

The recompute derives both stored rows from the first: the whole-task row sums every returned row; the workflow row is the one for its `workflow_id`. The gate uses the second the same way. The two share the per-run expressions and differ only in the state filter and in the time of a run that has not ended (`COALESCE(completed_at, now())`).

**Tokens and runtimes that meter credits.** `kiro_cli` and `copilot_cli` report credits, not tokens (`docs/user-guide/runtimes.md`), so their sessions add 0 to a tokens limit today. The measure stays because tokens will be counted for them later, and the sum then picks them up with no change. The UI help text says the tokens limit counts only runs whose runtime reports tokens. No conversion from credits.

### 3.2 Budgets, inheritance and the column field

A **limit** is `(workflow or none, measure, value)`. "None" is the whole task. Defaults are in `task_budget_defaults`, a task's own in `task_budgets` (§4). **The effective limit** of a measure for `(task, workflow)`:

| Task row's `<measure>_unlimited` | Task row's `<measure>_budget` | Effective limit |
| --- | --- | --- |
| true | any | none: no limit for this task |
| false | set | the task's value (an override of the default, or an own limit) |
| false | null, or no task row | the default row's `<measure>_budget` for the same `(project, workflow)`; none if there is no default |

The spend is always the task row's `<measure>_spend`; **no row means zero**. The rule lives in two places that run the same cases (`app/frontend/test/taskBudgetCases.json`): Ruby, for the launch check only (`TaskBudgets::Gate.effective_limit`), and TypeScript, for the card and the editor (`pages/Projects/Board/budgetEntries.ts`), which turn the rows into entries with `limit`, `spent`, a used-up flag (spent >= limit) and a ratio. A change to a default applies at once to every task that does not override that measure, because nothing is copied.

**Column relation.** A column has no budget of its own. The column's budget field in the board settings reads and writes the default row of the workflow bound to the column now (`column_workflow_binding.workflow_id`); the dialog finds the row among the project's default rows (a prop of the board page) and works out whether another column shares the workflow from the columns the page already has. Consequences:
- a workflow bound to two columns has one budget and one spend, so both columns show and edit the same numbers;
- changing a column's workflow recomputes nothing: the column then shows the new workflow's budget and spend;
- a column without a workflow binding has no budget field;
- a task's entry for a workflow counts that workflow's runs of the task wherever they were started (a manual or MCP launch counts too).

### 3.3 Where the check sits

In `WorkflowService.enqueue`, right after the "workflow has been deleted" error and before credential or runner validation, so no work is done for a run that will not start:

```ruby
if task && Feature.enabled?(:task_budgets, company: task.company) &&
   (stop = TaskBudgets::Gate.stop_for(task: task, workflow: workflow))
  run.errors.add(:base, stop.message)   # "Task budget used up: QA time. QA agent did not start."
  return run
end
```

`TaskBudgets::Gate.stop_for` loads the limits: the task's rows for `workflow_id IS NULL` and `workflow_id = workflow.id` and the two default rows (one query each). With no effective limit it returns with no further work. Otherwise it runs `WorkflowRun.budget_spend_by_workflow_live(task)` once, takes the whole-task spend (the sum of the returned rows) and the launched workflow's spend (its row), and returns the first used-up entry (whole task first). It does not read the `*_spend` columns. It covers every launch route in §2 and a retry of a closed run (a new run), and skips a run with no task.

**The check computes the one task's spend fresh, over all its runs.** The runs the check must count include ones that have not ended: a run moves the card to the next column before it ends, and the next column's run starts then. The stored rows hold terminal runs only, so reading them would miss exactly that run. The query is for one task, over its own runs, their step runs and the sessions' `usage_statistics`, on the launch path only. A stale card never decides a launch. A run counted while running that later ends is counted once: the state decides which scope sees it, and each run is one row. The cap stays soft: runs that start between the check and the next check, and what a running run spends after the check, can overshoot.

The refusal names the workflow that did not start and the used-up entry, and reaches the person through the channel each route already has (system comment for a column trigger via `comment_on_refused_column_launch`, alert in the run drawer, tool error over MCP, skipped `TriggerDispatch`). It does **not** cover `retry_step_in_place`, `approve_step` and `skip_step`: they continue a started run.

### 3.4 Relation to worker admission

Unchanged. Admission queues sessions of runs that exist and decides when, never whether; it is SaaS-only, while budgets apply everywhere. A refused run creates no `WorkflowRun`, `StepRun` or session, so it never enters the admission queue. A run waiting in the queue is a started run: the launch check counts it as a run, with time 0 until it leaves the queue; the card counts it once it ends.

### 3.5 A used-up limit, and going on

"Used up" is `spent >= limit` on the effective entry; nothing is stored. The frontend computes it from the stored rows for the card, and `Gate` from the fresh spend for the check; both apply the same rule to the same cases. After a limit is raised, removed or overridden, the next launch passes the check. Nothing starts by itself: the person starts the run again (Run on the task, or moving the card).

### 3.6 How spend is written

Spend is recomputed in place, in the same transaction, with no job. Two explicit calls, not a callback that watches a column:

| Event | Where |
| --- | --- |
| A session ends | `Sessions::Lifecycle.transition!`, for an ending event of a workflow step's session, after the move. Covers the cost and tokens the session reported. |
| A run ends | The run state machine's ending events (`complete`, `fail`, `fail_before_start`, `cancel`), as the event's own `after`, so the new state is written when the recompute reads it. It sits beside `notify_*`. |

The card refreshes through the run: `WorkflowRun belongs_to :board_task, touch: true` touches the task in the same transaction in which the spend is written, so `SpendRecorder` does not touch the task itself. A session that ends after its run was cancelled shows on the next refresh: the accepted lag. The touch after a person's write in the editor stays.

Both call `TaskBudgets::SpendRecorder.record_run!(run)`, which calls `record!(task, workflow_id:)` for the run's task:
1. Run `WorkflowRun.budget_spend_by_workflow(task)` (terminal runs only). **Recompute, never add**, so a repeated or reordered call gives the same result.
2. Upsert two rows of `task_budgets` in one statement (`upsert_all` on the unique indexes): the whole-task row (`workflow_id` null, the sum) and the run's workflow row, writing only the four `*_spend` columns, so the limits in those rows are untouched.
3. Hold `pg_advisory_xact_lock` keyed on the task id around steps 1-2 (reuse the repo's advisory-lock helper if there is one), so an older computation cannot overwrite a newer one.

Rows are written for **every task with runs**, whatever its budgets and whatever the flag says, so turning the flag on or adding a default needs no rebuild. An event concerns one run, so only that run's workflow row and the whole-task row change.

**Nothing is computed when the board is read and nothing is backfilled at release.** A task from before the release shows what its rows hold (no row = zero) and is corrected by its next ended session or run; until then its spend may be wrong. That is accepted.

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
- **Payload.** The card's rows (`taskBudgets`) and the project's default rows have no flag condition; the frontend hides them. The cards' rows are one `includes` on the board query. Write endpoints and the rows do not read the flag.
- The recompute of the spend ignores the flag (§3.6).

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
- The measures are a constant list (`BudgetLimits::MEASURES = %i[time cost tokens runs]`, in the models' concern; `TaskBudgets::MEASURES` refers to it) so code loops over the four column triples instead of repeating them.
- Models `TaskBudgetDefault`, `TaskBudget`; `workflow_id` validated with `tenant_ids: { model: Workflow }` and to belong to the project. `BoardTask has_one :whole_budget`/`has_many :task_budgets, dependent: :destroy`; `Project has_many :task_budget_defaults, dependent: :destroy`. Units and labels ("QA time") are built on the frontend; the server formats only the text it writes itself (§3.3). Deleting a workflow cascades its rows; the whole-task row stays correct because it is recomputed from runs.

## 5. API and interface changes

Keys camelCase on the wire, Alba resources, generated types (`bin/rails typelizer:generate`, `ts:routes`), nothing generated edited by hand.

**The API mirrors the stored rows.** `TaskBudgetResource` and `TaskBudgetDefaultResource` serialize the table columns with `attributes`, and Typelizer infers the types from the schema; nothing is written with `typelize` by hand. The frontend works with the rows as stored, and a write sends the row's own fields. The server builds no label, unit or amount.

- **A card carries its task's rows** through the `task_budgets` association (`BoardTaskResource`, `many :task_budgets`), loaded with `includes` in the board query, the tasks API and `board_list_tasks`. `selected_task` (`TaskDetailResource`) carries them too.
- **The project's default rows** are one prop, `task_budget_defaults`, of the board page and of the task page (`task_detail_props`), and of the project settings page. They are not repeated per card and not put into columns.

**Budget of a task**, a singular nested resource (`scope module: :task` in `config/routes/web.rb`, as `statistics`): `PATCH /api/v1/projects/:project_id/board/tasks/:task_id/budget` with `{ workflowId?, <measure>Budget?, <measure>Unlimited? }`, the row's own fields for one workflow or, with no `workflowId`, for the whole task. `<measure>Budget` is a whole number, or null to take the default; `<measure>Unlimited` is the "No limit for this task" checkbox. A field left out stays as it is, and a limit with the flag for the same measure is refused. It always answers `204 No Content`: the editor does not read an answer, it reloads its props after the write, so no unpersisted row is ever rendered. `Api::V1::Projects::Board::Task::BudgetsController < Task::ApplicationController` permits the fields with `params.expect(task_budget: [...])` (the body is nested under `taskBudget`) and calls `TaskBudgets::Overrides.apply!(task:, workflow_id:, limits:)`; a refusal is a named error mapped to 422 with the code `invalid_budget`.

**Input is checked by Strong Parameters and the models.** A service never receives `params` or a request body. Each controller permits the row's fields and passes named arguments; a key outside the permitted fields is dropped, and a field left out stays as it is. The models check the types: `numericality: { only_integer: true }` refuses text and fractions, and `<measure>_unlimited` refuses anything but `true` or `false` as sent (Active Record would cast `"yes"` to `true`). `BudgetsPolicy` allows `update?` as `project_writable?`. Reads go through Inertia props, and writes are `apiFetch` followed by `router.reload`.

**Project default total**: a card in project settings, saved with **Save changes**: `Web::Company::Projects::SettingsController#update` takes a `task_budget_default` param next to `concurrency`, the whole-task default row's `<measure>_budget` fields, permitted with `params.expect(task_budget_default: [...])` and applied in the same transaction by `TaskBudgets::Defaults.replace!(project:, workflow: nil, limits:)`. A blank field saves null.

**Column budget**: saved with the column. `Api::V1::Projects::Board::ColumnsController#update` permits `budget: { <measure>Budget }` (null = none) and calls `Defaults.replace_for_column!(project:, column:, limits:)` for the column's workflow. Shown compactly ("No budget", "Time 30 min, Runs 3"), only for a column with a workflow; the dialog says so when another column uses the same workflow.

**Card.** `BudgetBar` and its popup build the entries on the frontend from the card's rows and the default rows (`budgetEntries.ts`): the effective limit of a measure is the task's value, else the default for the same workflow, unless `<measure>Unlimited` is set. An entry is used up when spent >= limit; the bar shows the entry nearest its limit and the popup lists every entry with absolute values ("QA time: 25m / 30m"). Labels, units and amounts use the shared formatters (`formatBudgetDuration`, `formatCostCents`, `formatTokens`). `formatBudgetDuration` drops zero parts and, from one hour up, drops the seconds (1h 59m 59s shows as "1h 59m").

Frontend: `BudgetBar` next to the card, and `TaskBudgetSection` at the top of the task's **Runs** tab (`TaskRunsPanel`), behind `features.taskBudgets`. Time shows the stored value; it does not tick.

**The task's budget section.** One row per limit in effect: its label ("Total time", "QA runs"), a slim progress bar and "25 min / 30 min"; a used-up limit is red. A measure with no limit, or with "No limit for this task", is not shown, and nothing says whether a limit is the project's or the task's own. With no limit in effect the section is a header with one button, **Set limits** (**Edit limits** otherwise). The button opens `TaskBudgetEditor`, collapsed by default: per measure, a number field (blank takes the default, which shows as the placeholder) and the "No limit for this task" checkbox, and a select to add a limit for another workflow. **Save limits** sends one PATCH per changed scope. Explanations are behind a (?) icon (`HelpTip`) in the section, the project default form and the column budget form.

**A standalone task page keeps the defaults it loaded until it is reloaded.** This is accepted, like the card's lag. The launch check always computes afresh.

## 6. Edge cases and risks

- **Soft cap.** Simultaneous starts, running runs, and the stored spend of a run that has not ended can overshoot. The limit stops the *next* run; it is not a ceiling. The launch check counts running runs, so a loop is caught once what its runs have used reaches the limit; it can still overshoot by what runs spend after the check passes.
- **Card and check can disagree.** The card shows completed runs from the stored rows; the check counts running ones too. A refusal can name an entry the card does not yet show as used up, until the running run ends. The refusal message names the entry and the workflow, with no amounts; the amounts are on the card. The same text goes into the system comment, the run drawer alert and the MCP tool error.
- **Cost of the check.** One aggregate over one task's runs per launch, only when an effective limit exists and the flag is on.
- **Whole history counts.** A default added later can make old tasks refuse their next run. Accepted. The settings text says it.
- **Tasks from before the release.** No rows, so spend 0 until their next completed run; until then it may be wrong (accepted).
- **A default changes under tasks.** It applies at once to tasks without an override; a refusal after a lowered default names the entry like any other. The UI does not label where a limit comes from.
- **Shared workflow between columns.** One budget, one spend. The dialog says so.
- **A column's workflow changes.** The column shows the new workflow's budget; the old one's default row and spend stay with that workflow.
- **Workflow deleted.** Its default and task rows cascade.
- **Cost reported late.** Covered by the session-end recompute; a runtime that reports after that appears at the task's next ended session or run.
- **Writers that skip the state machine.** A run state written with `update_all` would not recompute the spend; such writers go through the events (§3.6).
- **Concurrent recomputes.** The per-task advisory lock and recompute-not-add keep the rows consistent. The lock is held to the end of the ending transaction.
- **Flag off, rows present.** No refusal and no UI; the spend keeps being written.
- **Public repository.** Nothing in this document, the tests or the PR carries production identifiers or board ids.

## 7. Decisions and assumptions

| # | Decision | Source |
| --- | --- | --- |
| D1 | Spend is stored, in two wide tables; no cache table, no jsonb, no fresh compute on read. It is recomputed in place, in the transaction that ends a session or a run, with no job. | Alex's decisions on the task (07.12, 09.12) |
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
| D12 | The flag gates the UI and enforcement; the rows the card carries have no flag condition, and writes do not read the flag. | Alex's decisions on the task (06.12, 07.12) |
| D13 | The tokens measure stays; runs from runtimes that report no tokens add 0. | Alex's decision on the task (07.12) |
| D14 | The recompute (in place, D1) reads the card's sums from terminal runs, writes whole-task and run's-workflow rows for every task with runs, no backfill; the card has no live part, `settled_through`, `asOf` or ticking. | Alex's decision on the task (07.12) |
| D15 | The launch check computes the one task's spend fresh over all its runs, unfinished ones included (time up to now, usage so far). It does not read the stored rows. | Alex's decision on the task (07.12) |
| D16 | The Challenge's five simplifications are not taken. | Alex's decision on the task (07.12) |
| D17 | The API mirrors the stored rows; the frontend resolves the effective limit and builds the text; the server keeps the rule for the launch check and the text it writes itself. Both rules are in `implementation-patterns.md`. | Alex's decision on Review Result (09.12) |

No question blocks the design.

## 8. Implementation steps

One pull request for the task, each step ending with its tests passing.

1. **Migration and models.** The two tables (§4), `TaskBudgetDefault`, `TaskBudget`, `TaskBudgets::MEASURES`, factories with sequences. The flag in `config/feature_flags.yml`.
2. **Spend.** `WorkflowRun.budget_spend_by_workflow`, `TaskBudgets::SpendRecorder`, the calls in `Sessions::Lifecycle.transition!` and the run state machine's ending events.
3. **Rows in the API.** `TaskBudgetResource`, `TaskBudgetDefaultResource`, the rows on the card and the default rows prop.
4. **Gate.** `WorkflowRun.budget_spend_by_workflow_live` (next to `budget_spend_by_workflow`, sharing its per-run expressions), `TaskBudgets::Gate.stop_for` and the call in `WorkflowService.enqueue` (flag first).
5. **Services.** `TaskBudgets::Defaults`, `TaskBudgets::Overrides`.
6. **Controllers, policies, routes, resources.** §5; regenerate types and routes.
7. **Frontend.** `BudgetBar`, the task editor, the project settings card, the column field; all behind `features.taskBudgets`.
8. **Docs, same PR** (`AGENTS.md`): user guide and its portal mirror, `CHANGELOG.md` entry (area from `docs/product/changelog-product-areas.md`), and this document's status line (`Built <date> (#PR)`).

## 9. Testing approach

Follow `docs/testing.md`; factories with sequences, no `any_instance`.

- Model tests for `TaskBudgetDefault` and `TaskBudget`: positive-or-null limits, unlimited exclusive with a limit, both uniqueness indexes with a null workflow, tenant workflow.
- `test/services/task_budgets/spend_recorder_test.rb`: each measure from terminal runs; a running or pending run adds nothing to the stored rows, `runs` included; a session counted once; a run with no tokens adds 0 tokens; both rows written, limits untouched; recompute is idempotent and a repeat changes nothing; a task with no budgets still gets rows; late usage after the run ended is picked up by the next recompute.
- Tests of the in-place recompute: each ending event of a run and a session's end record the spend in the same transaction; a failed recompute leaves the state as it was; a start, or a run with no task, records nothing.
- The effective-limit cases (`app/frontend/test/taskBudgetCases.json`: inherited, overridden, unlimited, own limit, no row) run in `gate_test.rb` and in `budgetEntries.test.ts`.
- `test/services/task_budgets/gate_test.rb` and `test/services/workflow_service_test.rb`: **a running run of the previous column pushes the task over its limit (time so far, usage so far, or the run count), so the next column's run is refused**; the same limit passes when that run is absent; a pending run counts as a run; the check does not read the stored rows (their spend left at zero does not let a run through); a used-up whole-task and workflow limit refuse; another workflow's does not; no task is not checked; a started run's later step is not refused; the flag off never refuses; a raised limit lets the next launch pass; the message names the entry and the workflow. `trigger_engine_test.rb`: a refused column trigger posts the system comment and the dispatch is `skipped`.
- Controller tests for `BudgetsController`, `SettingsController` (all-or-nothing with the concurrency group), `ColumnsController` (edits the column's workflow default; shared flag) and the card's rows (query count for a page does not grow per card): role, tenant, camelCase.
- `test/config/feature_flags_registry_test.rb` passes with the new flag.
- Vitest: `budgetEntries` (the shared cases, used up, nearest, text), `BudgetBar` (entry nearest its limit, absolute values in the popup), the editor (override, unlimited, a blank field takes the default), nothing rendered with the flag off.

## 10. Deferred questions

- **Live spend of runs in progress on the card** (and a ticking time). The launch check already counts them; the card does not. A separate task if needed.
- **Backfill of rows for tasks from before the release.** Accepted as wrong until their next completed run.
- **Stopping a running run, or refusing a later step of a started run.** Only new runs are stopped.
- **Budgets across tasks, and notifications near a limit.** Not requested.
- **Counting credits for credit-metering runtimes as tokens.** Waits for those runtimes to report tokens.
- **Restarting a refused launch after a raise.** Decided against.
