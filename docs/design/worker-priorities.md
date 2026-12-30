# Workers and priorities (SaaS)

**Status:** Accepted 2026-12-04, every decision taken (§13). Covers board tasks #380 (decouple the per-project cap from
the reservation) and #381 (configurable queue order), and feedback from the field on explaining
workers to customers. Being built piece by piece (§12), all in #1007: pieces 0–2 built
2026-12-04, pieces 3 to 5 built 2026-12-05. Amends AD-1 and AD-3 of
[session-admission-queue/ARCHITECTURE-SPINE.md](session-admission-queue/ARCHITECTURE-SPINE.md),
which already say what pieces 0, 1, 3 and 4 changed.

Where the build departs from this proposal so far:

- Moving a project to a company that cannot hold its guarantee drops only the guarantee; its
  maximum moves with it, since a maximum takes nothing from the target.
- The `set_before_split` mark (§10) goes when either number is changed, not on any save of the
  project's settings.
- No `behind_in_project` cause (§6.5): the forecast walks the queue the way one drain pass does, so
  a session with room in its project and in the company is simply started next. It shows its
  place in line with no cause.
- `project_max` is named only when the project's maximum is below the company's workers. A project
  whose maximum is the whole company waits because the company is full, and says so.
- The Workers page lists the projects the viewer can open. Its parts come in the order How
  projects get workers, Waiting, Running now, with a note that changes apply to sessions that start
  after them. A company admin edits every project's Priority, Guaranteed and Max in the table and
  saves them with one **Save changes**, all or nothing; during the free trial only Priority. A
  session a person waits on has no Move to top: it goes first already. Neither has the session its
  project starts next, which a move would not change.
- The project's settings have no tabs, so Queue order and How this project gets workers are two
  cards under General rather than a Workers tab.
- Picking the next grant (`SessionAdmissionOrder`) is shared by the drain and the forecast. The
  drain reads each pool's first waiting admissions in the project's order, and its oldest, with
  one window query (`queue_heads`), not a `LATERAL` join.
- The forecast lists the sessions the next drain starts first, then the rest in the order the same
  ranking would start them as workers free up. A project still owed guaranteed workers comes first
  in that rest, as many sessions as it is owed, since the drain gives it whichever worker frees.
- The maximum wait is `SESSION_MAX_WAIT_MINUTES`, read at boot.
- A change to a waiting task's column, position or priority recomputes every waiting session of
  its project, not only that task's, in one short writer-lock transaction; under Oldest work first
  and Order of arrival it recomputes nothing. Reordering the board's columns recomputes nothing
  either: the sessions already waiting keep their places until the next recompute.
- A session queued by a pod from before the deploy carries the default key (2, 0, 0), so in a
  project with an order other than Order of arrival it goes first among the ordinary sessions. Only
  during the rollout.
- The project's settings offer the Queue order during the free trial too: one worker still has a
  queue.
- The add-workers prompt (§8) counts the longest wait among the sessions waiting for the company's
  workers (`company_full`), and the deployment setting is `SESSION_ADD_WORKERS_PROMPT_MINUTES`. On a
  session's own page it shows only while that session itself waits for them.
- Dismissing the prompt is kept in the browser (local storage, per person and company), not on the
  server: another browser shows it again.
- No analytics events: Flow has no product analytics yet (the PostHog PR is still open). Shown,
  clicked and workers changed after a click are to be recorded when it lands.

## 1. Why

A company buys **workers**: how many sessions all its projects may run at once. It can have any
number of projects. People selling and running Flow keep getting the same four questions from
customers, and today Flow answers none of them on screen:

1. Which project is a worker working on right now?
2. What will a worker do next?
3. Can I change where the next worker goes?
4. Do I have too few workers for the work I give them?

Underneath, the admission engine has three problems that make the answers wrong even where they
could be shown:

- **One number does two jobs (#380).** An explicit project limit is both a cap and a reservation.
  People set it to lift a project above the default cap of 4, and reserve workers they never meant
  to. After a company downgrade the reservations can exceed the company's workers, and every
  project without a reservation gets **zero** workers, silently.
- **The default cap of 4 caps purchases.** A project with no explicit limit never runs more than
  `SESSION_PROJECT_CONCURRENCY_DEFAULT` (4) sessions, however many workers the company buys. A
  company whose work sits in one project pays for workers it cannot use. This has happened in
  production more than once. Any "buy more workers" prompt sells nothing useful until this is
  fixed.
- **Strict FIFO ignores the work (#381).** The queue grants in the order sessions joined it
  (`session_admissions.id`). A task that moves to the next column waits behind every newer task,
  and the step two of an older run waits behind the step one of every newer run. Work spreads over
  many tasks instead of finishing them one at a time. This hurts most on one or two workers.

## 2. Scope and principles

1. **SaaS only.** Everything here applies when `Deployment.saas?`. In self-hosted and AWS
   Marketplace installations the engine keeps today's behaviour exactly: every new setting has a
   default that reproduces it, and the new screens are not rendered. One code path, two sets of
   defaults (§9). One exception: pausing guarantees that no longer fit (§4.2) is a bug fix and ships
   in every mode.
2. **Each level decides its own priority.** The company decides how its **projects** get workers.
   A project decides how its **sessions** use the workers it gets. Neither level reaches into the
   other: a project cannot jump ahead of other projects, and the company does not rank tasks.
3. **Show pressure, never slack.** Nothing new appears on screen while nothing waits. When something
   waits, Flow says what waits, why, and for how long. Flow never shows a customer utilisation, idle
   workers, idle hours or time at capacity: those invite a customer to remove workers rather than
   add them. They stay on the internal admin dashboard
   ([tenant-usage-report.md](tenant-usage-report.md)). Past waits are pressure too, and Company
   Analytics shows them (§7.6).
4. **No preemption.** A running session is never stopped to free a worker (AD-3: "decreases do not
   evict existing sessions").
5. **The bill does not move.** The metered quantity stays the company's effective limit
   (`Billing::EffectiveCapacity`). No setting in this document changes what a company pays.

## 3. Today, in one paragraph

Every project session queues in its project's pool (`project:<id>`). An explicit
`SessionConcurrencyLimit` row with scope `Project` is the pool's cap **and** a reservation taken
out of the company's limit; idle reserved slots are never lent. Projects with no row are capped at
4 each and share `company limit − Σ reservations − their own occupancy`. `SessionAdmissionService.drain!`
walks every waiting admission of the installation in id order (the AD-3 FIFO ordinal), skips a pool
that has no room or whose company share is spent, and grants the rest (`SessionAdmissionBudget`).
A queued session says "Waiting for a free session slot" and nothing more.

## 4. Company level: how projects get workers

### 4.1 Three settings per project

Set by a company admin, on the new company **Workers** page (§7.1). Project settings show them
read-only with a link.

| Setting | Meaning | Takes workers out of the shared pool | Default |
|---|---|---|---|
| **Priority** | High, Normal or Low. Decides which project gets a shared worker first (§4.3). | no | Normal |
| **Guaranteed workers** | A floor: this many workers are kept for the project, even while it is idle. | yes | none |
| **Max at once** | A ceiling: the project never runs more than this. | no | all of the company's workers |

Rules:

- Guaranteed ≤ Max at once, when both are set.
- Σ Guaranteed ≤ the company's workers, checked on save (as reservations are today). Lowering the
  company's workers is never refused (§4.2).
- A guaranteed project **can burst**: above its guarantee it competes for the shared workers like
  everyone else, up to its Max. Today a reserved project cannot.
- No row and no Max means the company's workers (SaaS). In an unbounded company (managed, no limit)
  the default stays `SESSION_PROJECT_CONCURRENCY_DEFAULT`, because there it is the only thing that
  stops one project from filling the cluster.

Priority is the cheap tool: it costs no workers, and an idle High project blocks no one. A guarantee
is the expensive one: the workers sit idle when the project does. Both are needed. A guarantee is
for "this must never wait at all". Priority is for "this goes first when there is a queue".

### 4.2 When guarantees no longer fit

The effective limit can fall below Σ Guaranteed without anyone editing a project: an admin lowers
the company's workers, the free trial clamps to one worker, the allowance runs out.

**Rule:** while Σ Guaranteed > the effective limit, **no guarantee is honoured**. Every project of
the company shares the effective limit by priority (§4.3), each still bounded by its Max. The stored
values are kept, so raising the limit back restores them. The Workers page and the project settings
show it: "Guarantees are paused: they add up to 8, the company has 4."

The #380 scenario under this rule:

| Step | Company workers | Project 1 | Project 2 | What runs |
|---|---|---|---|---|
| 1. New company, one project | 4 | no settings | — | P1 up to 4 |
| 2. Buys 4 more | 8 | no settings needed: Max defaults to 8 | — | P1 up to 8 |
| 2′. Or the admin sets P1 Guaranteed 8 | 8 | G 8 | — | P1 up to 8, kept for it |
| 3. Lowers back to 4 | 4 | G 8 (paused) | — | P1 up to 4 |
| 4. Creates project 2 | 4 | G 8 (paused) | no settings | **both share 4 by priority**; P2 runs |

Step 2 is where the bug starts today. The admin wanted "let project 1 use all 8" and had to reserve
to get it. With Max defaulting to the company's workers, nothing needs to be set at all.

#380 options, evaluated:

| Option | Verdict |
|---|---|
| 1. Two settings: cap and guarantee | **Adopted** (§4.1), plus a third: priority. |
| 2. Clamp reservations on downgrade (reject the downgrade, auto-shrink, or rebalance in the form) | Rejected. Rejecting blocks a downgrade by how capacity was divided (AD-1 forbids it). Auto-shrinking rewrites a setting a person chose, and is lost when the limit comes back. The trial clamp and the allowance have no form to rebalance in. |
| 3. Effective reservation = min(reservation, fair share) while overcommitted | Adopted in a simpler form: pause all guarantees. Scaling them proportionally can still leave the shared pool at zero (one project guaranteed 8 of 4 scales to 4 of 4), which is the bug. |
| 4. Make the overcommit visible | **Adopted** as a wait cause (§6.5) and the paused-guarantees notice. |

### 4.3 Which project gets the next shared worker

When a worker frees up in a company, the drain grants in this order:

1. **Guaranteed slots first.** A project below its guarantee with a session waiting gets its own
   slot. No contest: nobody else may use it.
2. **Shared slots** go to one of the projects that have a session waiting and are below their Max.
   They are ranked by:
   1. **A person is waiting.** The project's next session is an `agent_session` that someone opened
      from the UI and is watching.
   2. **Overdue.** The project's longest-waiting session has waited longer than the maximum wait
      (deployment setting, 60 minutes by default). This is the starvation bound: a Low project is
      never held back for longer than that.
   3. **Priority:** High, then Normal, then Low.
   4. **Longest wait.** The project whose oldest waiting session joined the queue first. This is
      today's FIFO, applied between projects.

The project then decides which of its own sessions uses the worker (§5).

Under sustained overload every project becomes overdue, and the order falls back to longest wait
first. That is fair, and it is the moment to sell more workers (§8).

Three levels with aging was chosen on 2026-12-04. Rejected alternatives:

- **A ranked list of projects (drag to reorder).** It reads well, but a strict total order starves
  the bottom of the list and needs a rule for ties. With dozens of projects nobody keeps the order
  up to date. Three levels plus aging covers the need. Revisit if customers ask to rank within a
  level.
- **Weighted fair share** (project A gets 60% of the shared workers). Hard to explain, and hard to
  check from the screen.
- **Lending idle guaranteed workers.** It breaks the one promise a guarantee makes, and was rejected in
  #278 for that reason: a project that guaranteed 3 would wait behind strangers.
- **A company-wide "run next" on a single session.** It lets one project's user jump other projects,
  which crosses levels. A company admin who needs that raises the project's priority.

## 5. Project level: how a project uses its workers

### 5.1 Setting: queue order

Set by anyone who can change the project's settings (`Projects::SettingsPolicy#update?`), in project
**Settings → Workers**.

| Order | The next session is the one… | Default |
|---|---|---|
| **Oldest work first** | whose work was filed earliest: the board task's `created_at`; with no task, the workflow run's; with no run, the session's own | new projects |
| **Furthest along first** | whose board task sits furthest along the project's columns (their order across the boards, `BoardColumn.in_project_order`, descending, then `board_tasks.position`), then oldest work | — |
| **Task priority first** | whose board task has the highest priority (critical, high, medium, low; none counts as medium), then oldest work | — |
| **Order of arrival** | that joined the queue first (today) | existing projects |

Oldest work first fixes both patterns from §1. A task moved to the next column keeps its filing
date, so it goes ahead of newer tasks. Step two of an older run goes ahead of step one of a newer
run, because the run is older. It needs no assumption about what the columns mean, so it is the safe
default. Furthest along first is for boards whose columns really are a pipeline.

### 5.2 Above any order

Inside a project, three things always come before the chosen order:

1. **A person is waiting**: an `agent_session` opened from the UI.
2. **Moved to top**: a waiting session someone moved with **Move to top** (project writers). The
   latest move goes first.
3. **Overdue**: waited longer than the maximum wait (§4.3).

Interactive workflow steps are **not** treated as "a person is waiting": a step can be interactive
with nobody at the screen. Revisit if users of interactive steps complain.

### 5.3 Sessions without a board task

| Session comes from | Oldest work first | Furthest along first | Task priority first |
|---|---|---|---|
| A run started by hand, from a trigger (Slack, Teams, email, webhook, pull request, schedule) | the run's `created_at` | after every task-based session, by run age | as medium priority, by run age |
| An `agent_session` | always first (§5.2) | always first | always first |

A run with no task has no column, so "furthest along" cannot place it among tasks. It goes last and
ages like everything else, so it never waits longer than the maximum wait.

### 5.4 Worked example: one worker, three tasks

One project, one worker, busy. Three sessions join the queue in this order:

| Arrives | Session for | Task filed | Column | Task priority |
|---|---|---|---|---|
| 10:00 | Task C | Wednesday | Build (2nd column), position 2 | high |
| 10:01 | Task B | Tuesday | Build (2nd column), position 1 | — |
| 10:02 | Task A, just moved on | Monday | Review (3rd column) | — |

The worker frees up three times. The project's sessions run in this order:

| Order | 1st | 2nd | 3rd | Why |
|---|---|---|---|---|
| Order of arrival | C | B | A | queue order; A, closest to done, waits longest |
| Oldest work first | A | B | C | filed Monday, Tuesday, Wednesday |
| Furthest along first | A | B | C | A is in column 3; B and C share column 2, B is higher in it |
| Task priority first | C | A | B | C is high; A and B count as medium, then A is older |

If someone opens an agent session in the project at 10:03, it runs first under every order.

### 5.5 #381 options, evaluated

| Option | Verdict |
|---|---|
| 1. Oldest task first | **Adopted and extended** to runs and sessions without a task (oldest work first), default for new projects. |
| 2. Rightmost column first | **Adopted** as "furthest along first". |
| 3. Task priority first | **Adopted**, oldest work as the tie-breaker. |
| 4. FIFO | **Kept**, the default for existing projects, so nothing changes for them without a decision. |
| 5a. Manual "run next" | **Adopted** as Move to top, inside the project only (§4.3 explains why not company-wide). |
| 5b. Human-in-the-loop first | **Adopted** for agent sessions only (§5.2). |

**Project or workflow:** the project. A project has one queue, and two workflows with different
orders would need a rule to compare them, which is the project's order again.

## 6. Engine changes

### 6.1 Data

`session_concurrency_limits`, rows with scope `Project`:

- `max_sessions` becomes nullable for project rows (the check constraint keeps `> 0` when present).
- New `guaranteed_sessions integer NULL`, check `> 0`, and `guaranteed_sessions <= max_sessions`
  when both are set. A row must have at least one of them.
- Company rows are unchanged.

`projects`:

- `worker_priority` (`high | normal | low`, default `normal`).
- `queue_order` (`oldest_work | furthest_along | task_priority | arrival`). Existing rows get
  `arrival`. New SaaS projects get `oldest_work`. New projects elsewhere get `arrival`.

`session_admissions`, the sort key a session holds while it waits:

- `queue_class smallint NOT NULL DEFAULT 2`: 0 a person is waiting, 1 moved to top, 2 everything else.
- `order_bucket smallint NOT NULL DEFAULT 0`: task priority, or the column under furthest along.
- `order_key bigint NOT NULL DEFAULT 0`: milliseconds of the work's date, or the task's position.
  Negated for Move to top so that the latest move sorts first.
- Index `session_admission_order` on `(session_admission_pool_id, queue_class, order_bucket,
  order_key, id) WHERE released_at IS NULL AND admitted_at IS NULL`.

`id` stays the immutable ordinal of AD-3. It breaks every tie, so the default row (2, 0, 0) is
exactly today's order.

Overdue is not stored. The drain reads each pool's oldest waiting admission, which the existing
`session_admission_fifo` index already serves.

### 6.2 Computing the key

The key is computed **before** the writer lock, from session → step run → workflow run → board task
→ column, and written with the admission in `enqueue!`. The drain never joins the board.

It is recomputed, in a short writer-lock transaction over a handful of rows, when:

- a project's queue order changes (every waiting admission of its pool);
- a board task's priority, column or position changes (the waiting admissions of that task's runs;
  usually none, because a column move starts a new run);
- someone presses Move to top (one row).

### 6.3 The drain

One pass, inside the writer lock as today:

1. Read the pools with a waiting head, as today (`POOL_SCAN_LIMIT` 200), and lock them.
2. Build the budget (§6.4).
3. One query, a `LATERAL` join over those pools, reads for each pool its first *room* waiting
   admissions in the project's order, and its oldest waiting admission. Both come from indexes.
4. For each company, oldest head first: grant guaranteed slots (§4.3 step 1), then repeatedly pick
   the next project by the §4.3 ranking and grant its next admission, until the company has no room
   or nothing grantable waits. A small in-memory heap does the picking.
5. Agent-login pools (`user:<id>`) keep FIFO. They draw on no company's budget.
6. The 100-grants-per-pass limit and the reconciler's minutely drain are unchanged.

The query count per pass stays constant (pools, budget, one `LATERAL`), and the per-session work is
in memory. This answers #381's performance question: ordering never joins the board inside the
lock.

### 6.4 The budget

Per company, per pass (replaces the arithmetic in `SessionAdmissionBudget`):

```
L        = effective limit (Billing::EffectiveCapacity); none = unbounded
G[p]     = guaranteed_sessions, or 0; all 0 while Σ G > L (§4.2)
cap[p]   = max_sessions || (L if bounded) || SESSION_PROJECT_CONCURRENCY_DEFAULT
o[p]     = occupied admissions of project p
own[p]   = max(G[p] − o[p], 0)                  slots only p may use
shared   = L − Σ G − Σ max(o[p] − G[p], 0)      free shared slots

grant to p allowed  ⇔  o[p] < cap[p]  and  (own[p] > 0  or  shared > 0)
a grant spends own[p] if positive, otherwise one shared slot
```

`SessionConcurrencyAllocation` (the budget check on save) counts only `guaranteed_sessions`.
`SessionConcurrencyLimit.overcommitted_companies` and `QueueHealthCheck` read the same sum.

### 6.5 Why a session waits

`queued_for_slot` splits into causes, computed when a screen asks (from a read-only budget snapshot
of the session's company), never written by the drain:

| Cause | Condition | Shown as |
|---|---|---|
| `company_full` | every company worker is busy | "All 4 of your workers are busy" |
| `project_max` | the project is at its Max | "This project runs at most 2 at once" |
| `guaranteed_elsewhere` | the company has idle workers, all guaranteed to other projects | "The free workers are guaranteed to other projects" |
| `behind_in_project` | the project has room, and sessions are ahead of this one in its order (transient, inside one pass) | "2 sessions of this project are ahead of it" |

The launch waits (cluster capacity, runner machine, provisioning) stay as they are. A **position**
is shown with the cause: "3rd in line". It is computed by the same dry run the Workers page uses
(§7.1).

## 7. What the customer sees (SaaS)

Rule: **nothing new appears while nothing waits**, except the Workers page itself.

### 7.1 Company → Workers (new page)

Every member of the company sees it. Company admins edit it. It has three parts, in this order:

**How projects get workers**: one row per project with Priority, Guaranteed, Max at once, editable
by company admins. Below it: "4 workers guaranteed, the rest shared", a note that a change applies
to sessions that start after it (a running session keeps its worker), and the paused-guarantees
notice when §4.2 applies.

**Waiting**, only when something waits:

- An ordered list of what runs next: position, project, workflow and step, task number, waiting
  since, cause. The order is a dry run of the drain (§6.3) on a read-only snapshot, outside the lock.
- Move to top on a row, for people who can write to that project.
- A project the viewer cannot access shows as "Another project" and the name of the person the
  session belongs to, with no workflow or task. The name was added after the first build: without it
  nobody outside the project knew whom to ask about a worker held for hours. It is in both lists, and
  for a hidden project too.
- The upsell prompt, when the cause is `company_full` (§8).

**Running now**, always shown (decided 2026-12-04): what each busy worker is doing (project, person,
workflow and step, task, since). This is a list, not a gauge: no "2 of 4", no idle slots, no history.

**Suspend** on a running interactive session: for its own person, and for company admins on anyone's,
a hidden project's included ([session-suspend-restore.md](session-suspend-restore.md) §3.3). It is a
person's decision each time. Nothing suspends a session because others wait: a quiet interactive
session may be open on purpose.

The worker count itself ("Workers: 4") is the number the company bought. It is already on
Settings → General, so showing it here adds nothing new.

### 7.2 Projects page

Only while something waits:

- A line above the grid: "5 sessions are waiting for a worker, the longest for 40 minutes. See
  workers →".
- A "3 waiting" badge on each card that has waiting sessions.

Nothing else changes on the page.

### 7.3 Project → Settings → Workers

- Queue order (§5.1), editable by project writers.
- Priority, Guaranteed and Max at once, read-only, with "Set by your company admin on the Workers
  page".

### 7.4 Session, run and board card

A queued session, run or card shows the cause and the position (§6.5) in place of "Waiting for a
free session slot".

### 7.5 What is deliberately not shown

Utilisation, idle workers, "free workers" counters, idle hours, time at capacity, per-project
shares of usage, charts of concurrency. The admin dashboard keeps them.

### 7.6 Company Analytics: what waited for workers

**Built.** The Workers page and the prompts show only the queue of this moment. An owner who opens
them in the evening sees nothing of the morning's queue, and whoever has to explain why the company
needs more workers has no figures to show. **Waiting for workers** on Company Analytics gives them,
for the page's period (`Usage::WorkerWaits`): how many sessions waited, their time waiting added up,
the median and the p95 wait, the time by day (week or month over longer periods), by hour of the
day, and by project.

- **Which waits count.** A wait over 30 seconds that began while every worker of the company was
  busy, of a session whose project still had room under its own maximum: the past form of the cause
  `company_full`. Any other wait is one that more workers would not have shortened.
- **What it leaves out.** Everything in §7.5. Utilisation would argue against the purchase the waits
  argue for: a queue that is full in working hours and empty at night averages to a low number. So
  nothing here is a share: not of all sessions, not of the workers' time.
- **When it shows.** Only where some wait reached the prompt's threshold (§8), so a period with
  a short spike or with nothing waiting has no section, not an empty one. Not under **My activity**:
  the queue is the company's.
- **Approximations.** The cause of a past wait is not stored, so it is worked out from who held
  workers when the session joined the queue, against the workers the ledger measured for that hour
  (`company_usage_hours`). The hour under way is therefore missing until it is measured, and
  a project's maximum is today's, since its past values are not kept.
- **Days and hours** are the reader's, by when a session joined the queue; the period itself is UTC
  days, like the rest of the page.

## 8. Prompts to add workers

| Where | Shown when |
|---|---|
| Workers page, Waiting | cause `company_full` |
| Projects page, the waiting line | some session waits with cause `company_full` |
| A queued session's own screen | that session's cause is `company_full` |

Shown only when **all** of these hold:

- the cause is `company_full`. Never for `project_max` (the fix is free: raise Max),
  `guaranteed_elsewhere` (the fix is to review guarantees) or a launch wait. Buying a worker would
  not help there, and selling it would cost us trust;
- the longest wait is at least 5 minutes (deployment setting), so a short spike shows nothing;
- the company is not managed by Aixle.

What it says depends on who reads it and how the company pays (`Billing::Payer`):

| Reader / payer | Prompt | Goes to |
|---|---|---|
| Admin, pays by card | "Need more hands? Add a worker and the next session starts now." | Settings → General, the Workers field focused |
| Admin, on the free trial | "The trial runs one worker. Add a card to run more at once." | Billing |
| Admin, pays through AWS Marketplace | "Add workers in your AWS Marketplace subscription." | the listing |
| Anyone else | "Ask an admin to add workers." | — |

Company Analytics carries the prompt under the past waits (§7.6), for a wait of the same 5 minutes
that began with at least as many workers busy as the company has now. After the company adds workers,
its old waits stay in the report and stop suggesting more. The card text there promises fewer waits,
not that the next session starts now.

Inline, never a modal. Dismissing it hides it for that person for 7 days. Where product analytics
is enabled, record shown, clicked, and workers changed within a day of a click.

### 8.1 Telling admins the queue waits behind an interactive session

The Workers page helps only someone who opens it. An interactive session holds its worker for as
long as its person leaves it open, and with few workers one such session can stop everyone else for
hours. `WorkerQueueNotice`, once a minute after the queue's own pass, sends the company's admins and
owners the Inbox item `workers.held_up` when **all** of these hold:

- a session has waited 15 minutes with cause `company_full`. Freeing a worker helps no other cause;
- an interactive session that can be suspended has held a worker at least 15 minutes. Behind
  automatic sessions alone there is nothing to suspend, and the prompt above already suggests workers.

The item says how many sessions wait, for how long, and who holds the workers, and opens Workers. It
is Inbox only, one per queue. It closes when either condition stops being true, and a queue that
clears and fills again is told about at most once an hour. The session's own person gets nothing:
the admin sees the name and decides whether to ask or to suspend.

**Not a detector of abandoned sessions.** Whether a session is stuck was the first idea and was
dropped: a still terminal looks the same when its person reads code in the IDE and when they left.
The notice states what the queue knows. For the judgement, Workers shows when the person was last
active in the terminal, or that it is closed (`Sessions::TerminalPresence`), read after the page
loads and only for sessions the viewer may suspend.

## 9. SaaS only

Gate: `Deployment.saas?`. Elsewhere:

- projects get `worker_priority = normal` and `queue_order = arrival`, and no screen changes them;
- a project limit keeps its current meaning: the project settings field writes `max_sessions` and
  `guaranteed_sessions` to the same value, which is a reservation, as today;
- the default cap stays `SESSION_PROJECT_CONCURRENCY_DEFAULT`;
- no Workers page, no waiting line, no prompts.

With those defaults the drain grants in exactly today's order, so there is one code path.

The pause rule (§4.2) is the exception: it fixes a bug that exists in every deployment mode, so it
ships everywhere, ahead of the rest (decided 2026-12-04). Before the split it reads "while a
company's reservations add up to more than its effective limit, no reservation is honoured, and
every project row is only a cap".

## 10. Migration

- Existing project rows: `guaranteed_sessions = max_sessions`. Nothing changes on the day of the
  deploy. Most of these rows were set to lift the default cap, not to reserve workers. In SaaS, the
  Workers page marks them "Guaranteed (set before guarantees and Max were separate)". Account owners
  review them with each customer: keep the guarantee, or turn it into a Max only. The mark goes
  when either number is changed.
- `projects.queue_order = arrival` for every existing project, `worker_priority = normal`.
- `session_admissions`: the new columns default to (2, 0, 0), which is FIFO, so waiting rows need no
  backfill.
- Rolling deploy: an old pod enqueues with the defaults (FIFO, correct, just not reordered), and the
  new drain accepts that. The new frontend fields need the expand/contract order: the API first, then
  the screens that read them.

## 11. Documents to change when this is built

- [user-guide/session-queues.md](../user-guide/session-queues.md) and its portal copy
  `app/frontend/pages/Docs/data/pages/session-queues.md`. "Flow does not rank projects" and "a
  session cannot jump the queue" stop being true in SaaS.
- `session-admission-queue/ARCHITECTURE-SPINE.md`: AD-1 (cap, guarantee, the pause rule) and AD-3
  (ordered grants, with the ordinal as the tie-breaker).
- `session-admission-queue/ROLLOUT.md`: the new settings, the maximum wait and the waiting threshold
  for the prompt.
- `CHANGELOG.md`, under Workers.

## 12. Plan

| # | Piece | Depends on | Estimate |
|---|---|---|---|
| 0 | The pause rule on today's model, every deployment mode (§9): budget change, a paused notice in company and project settings, `QueueHealthCheck` logs instead of alerting, user guide | — | 1–2 days |
| 1 | Max and Guaranteed split, the pause rule, Max defaults to the company's workers, budget rewrite, project and company settings, admin (#380) | — | 4–5 days |
| 2 | Wait causes and position, Projects waiting line, Workers page read-only (Waiting, Running now, settings shown) | 1 | 4 days |
| 3 | Priority between projects: `worker_priority`, overdue, the drain's per-company picking, editing on the Workers page | 1 | 4–5 days |
| 4 | Queue order inside a project: sort key, recomputation, Move to top, project setting (#381) | 3 (same drain rewrite) | 4–5 days |
| 5 | Prompts to add workers, dismissal, analytics events | 2 | 2 days |

About four weeks for one developer. Pieces 1 and 2 already answer questions 1 and 4 from §1 and
remove the trap that makes selling workers pointless. Pieces 3 and 4 answer questions 2 and 3.

## 13. Decisions

Taken on 2026-12-04:

- Priority between projects: three levels with aging, not a ranked list (§4.3).
- Running now on the Workers page: always shown (§7.1).
- The pause rule (§4.2) ships in every deployment mode, ahead of the rest (§9, piece 0).
- Existing project limits become Guaranteed and Max of the same value, and are reviewed with each
  customer afterwards (§10). The migration does not change behaviour on the day of the deploy.
- Priority is built even though it makes "goes first" free where a guarantee costs idle workers.
  Under real shortage the overdue rule turns the order back into longest wait, and waiting stays on
  screen with the add-workers prompt. No extra prompt for waits in Low projects.
- Default order for new projects: oldest work first (§5.1).
- Maximum wait before a session is overdue: 60 minutes (§4.3).
- Waiting threshold before an add-workers prompt appears: 5 minutes (§8).
- A project's queue order is set by project writers, not only company admins (§5.1).

## 14. Use cases and how each is verified

Every use case gets an automated test, and is run by hand on a local stack when its piece is done.
When a piece is finished, the use cases of every earlier piece are run again: a regression there
blocks the merge. Before a release the whole list is run on staging.

Demo company for the hand runs: 4 workers; projects SDLC, Support, Marketing, Operations; sessions
held busy with a long-running step so the queue builds up.

"Test" names the layer per [testing.md](../testing.md): **S** a service/model test (budget, drain,
validations), **C** a controller/request test, **V** a Vitest page test, **Sys** a system test.

### Piece 0: pause reservations that no longer fit (every mode)

| ID | Given | When | Then | Test |
|---|---|---|---|---|
| UC-0.1 | 4 workers, SDLC reserves 2 | sessions wait in SDLC and Marketing | SDLC can always run 2; the others share 2. Same as today | S |
| UC-0.2 | 8 workers, SDLC reserves 8 | the company is lowered to 4, then Marketing is created and starts sessions | Marketing's sessions are granted; all projects share 4; SDLC runs at most 8 (its row as a cap) | S |
| UC-0.3 | UC-0.2, paused | the company is raised back to 8 | SDLC's reservation is honoured again; nothing was edited | S |
| UC-0.4 | 4 workers, SDLC reserves 3, the company falls back to one worker (trial or allowance) | sessions wait in two projects | one session runs, from whichever project waited longest | S |
| UC-0.5 | reservations are paused | an admin opens company settings, then a project's settings | both say the reservations are paused and why, with the numbers | C, V |
| UC-0.6 | 6 sessions running | the company is lowered to 4 | nothing running is stopped; new grants wait until fewer than 4 run | S |
| UC-0.7 | reservations are paused | the queue health check runs | it logs the company, raises no alert; the admin pages say "paused" | S, C |

### Piece 1: Guaranteed and Max at once (SaaS)

| ID | Given | When | Then | Test |
|---|---|---|---|---|
| UC-1.1 | one project, 8 workers, nothing set on the project | 10 sessions are started | 8 run at once (not 4) | S |
| UC-1.2 | 4 workers, SDLC guaranteed 2, other projects idle | SDLC starts 6 sessions | SDLC runs 4: its 2 plus the 2 shared | S |
| UC-1.3 | 4 workers, SDLC guaranteed 2 and idle | Marketing starts 6 sessions | Marketing runs 2; when SDLC then starts one, it runs at once | S |
| UC-1.4 | Marketing Max at once 1 | Marketing starts 3 sessions while workers are free | 1 runs, 2 wait with cause `project_max` | S |
| UC-1.5 | 4 workers, SDLC guaranteed 3 | an admin sets Support guaranteed 2 | refused, the message says how many are left | S, C |
| UC-1.6 | — | an admin sets Guaranteed 3 with Max at once 2 | refused | S, C |
| UC-1.7 | a project row with limit 3 from before the split | the migration runs | Guaranteed 3, Max 3; grants are unchanged; the Workers page marks the row for review | S |
| UC-1.8 | a self-hosted or Marketplace installation | an admin sets a project's limit to 3 | it behaves as a reservation of 3, as today; a project with nothing set is capped at 4 | S |
| UC-1.9 | a managed company with no limit | a project with nothing set starts 10 sessions | 4 run (the deployment default) | S |
| UC-1.10 | any Guaranteed and Max values | an hour is metered | the metered quantity is the company's effective limit, unchanged | S |

### Piece 2: Workers page, waiting causes, the Projects waiting line (SaaS)

| ID | Given | When | Then | Test |
|---|---|---|---|---|
| UC-2.1 | nothing waits | a member opens Projects | the page is exactly as today: no line, no badges | V, Sys |
| UC-2.2 | 5 sessions wait, the oldest for 42 minutes, 3 of them in Marketing | a member opens Projects | "5 sessions are waiting for a worker, the longest for 42 minutes. See workers →"; Marketing's card shows "3 waiting" | C, V, Sys |
| UC-2.3 | sessions wait in several projects | a member opens Workers | the Waiting list is in the order the next grants actually happen (checked by finishing running sessions one by one) | S, Sys |
| UC-2.4 | every company worker busy | a person opens a queued session | "All 4 of your workers are busy" and its position | S, V |
| UC-2.5 | the project is at its Max | same | "This project runs at most 2 at once" | S, V |
| UC-2.6 | idle workers, all guaranteed to other projects | same | "The free workers are guaranteed to other projects" | S, V |
| UC-2.7 | a queued session from a board task | a member looks at the card and the run | both show the cause and "3rd in line" | V |
| UC-2.8 | a member without access to Marketing | they open Workers | Marketing's rows read "Another project" and whose session it is, with no workflow or task | C |
| UC-2.9 | an employee and an admin | each opens Workers | both see it; only the admin can edit Guaranteed and Max | C, V |
| UC-2.10 | nothing waits, 3 sessions run | a member opens Workers | "Nothing is waiting for a worker", Running now lists the 3; no "3 of 4", no idle slots | V |
| UC-2.11 | a self-hosted installation | a member opens Projects and a queued session | no Workers page, no line, the old message | C, V |
| UC-2.12 | — | every customer screen is checked against §7.5 | no utilisation, idle workers, idle hours or time at capacity anywhere; past waits only on Company Analytics (§7.6) | review |

### Piece 3: priority between projects (SaaS)

| ID | Given | When | Then | Test |
|---|---|---|---|---|
| UC-3.1 | one shared worker frees; sessions wait in a Low, a Normal and a High project | three grants happen | High, then Normal, then Low | S |
| UC-3.2 | a Low session has waited 61 minutes; a High session waits | a worker frees | the Low session goes first | S |
| UC-3.3 | someone opens an agent session in a Low project; a High workflow step waits | a worker frees | the agent session goes first | S |
| UC-3.4 | two Normal projects | a worker frees | the project whose oldest waiting session joined first | S |
| UC-3.5 | Operations (Low) guaranteed 1 and below it; High sessions wait | a worker frees | Operations' guaranteed slot goes to Operations | S |
| UC-3.6 | every project has sessions waiting longer than 60 minutes | grants happen | longest wait first, whatever the priority | S |
| UC-3.7 | a self-hosted installation | grants happen | in arrival order, as today | S |
| UC-3.8 | agent logins (no project) | they are started during a full queue | they start as today, two per person, outside the company's workers | S |
| UC-3.9 | a company admin | they change Marketing to High on the Workers page | the next grant follows the new priority; an employee cannot change it | C, Sys |

### Piece 4: queue order inside a project (SaaS)

The board of §5.4: tasks A (Monday, Review), B (Tuesday, Build, position 1), C (Wednesday, Build,
position 2, high); sessions join in the order C, B, A; one worker.

| ID | Given | When | Then | Test |
|---|---|---|---|---|
| UC-4.1 | order Arrival | the worker frees three times | C, B, A | S |
| UC-4.2 | order Oldest work first | same | A, B, C | S |
| UC-4.3 | order Furthest along first | same | A, B, C | S |
| UC-4.4 | order Task priority first | same | C, A, B | S |
| UC-4.5 | any order, sessions waiting | someone opens an agent session in the project | it runs next | S |
| UC-4.6 | B and C wait | a writer moves C to top, then B | B, then C; no other project is passed | S, C |
| UC-4.7 | order Task priority first; a low task's session has waited 61 minutes | the worker frees | the overdue session goes first | S |
| UC-4.8 | order Furthest along first; a manual run and a Slack-triggered run wait beside task sessions | grants happen | the task sessions first, then the two runs by run age | S |
| UC-4.9 | order Arrival with sessions waiting | a writer switches to Oldest work first | the waiting sessions are reordered at once | S, C |
| UC-4.10 | order Task priority first, B waiting | someone sets B to critical | B goes next | S |
| UC-4.11 | — | a project is created in SaaS / an existing project is checked | the new one uses Oldest work first; the existing one Arrival | S |
| UC-4.12 | a project viewer and a writer | each opens Settings → Workers | only the writer can change the order | C, V |
| UC-4.13 | an old pod enqueues during the rolling deploy | the new drain runs | its session is granted in arrival order, nothing fails | S |

### Piece 5: prompts to add workers (SaaS)

| ID | Given | When | Then | Test |
|---|---|---|---|---|
| UC-5.1 | an admin of a company that pays by card; cause `company_full` for 6 minutes | they open Projects, Workers, the queued session | the prompt on each; its button opens Settings → General with the Workers field focused | V, Sys |
| UC-5.2 | the same, waiting for 3 minutes | same | no prompt | V |
| UC-5.3 | the cause is `project_max`, `guaranteed_elsewhere` or a launch wait | same | no prompt | V |
| UC-5.4 | an admin on the free trial | `company_full` for 6 minutes | "add a card" to Billing | V |
| UC-5.5 | an admin paying through AWS Marketplace | same | the Marketplace prompt | V |
| UC-5.6 | an employee | same | "Ask an admin to add workers", no button | V |
| UC-5.7 | a company managed by Aixle | same | no prompt | V |
| UC-5.8 | an admin dismisses the prompt | they come back the next day; another admin looks | hidden for the first admin for 7 days, still shown to the second | V |
| UC-5.9 | a self-hosted installation | same | no prompt | C |
| UC-5.10 | a session waits 15 minutes with cause `company_full`; an interactive session has held a worker for 4 hours | the minute's pass runs | each admin and owner gets one Inbox item naming its person; it closes once the worker is free | C |
| UC-5.11 | the same queue, but only automatic sessions hold the workers, or the cause is `project_max` | same | nothing | C |
| UC-5.12 | sessions waited 5 minutes or more this month because every worker was busy | an owner opens Company Analytics; again after adding a worker | the waits with the prompt under them; then the same waits with no prompt | S, C, V |

### The four questions from the field

| Question (§1) | Answered by |
|---|---|
| 1. Which project is a worker working on? | UC-2.10, UC-2.2 |
| 2. What will a worker do next? | UC-2.3, UC-2.7 |
| 3. Can I change where the next worker goes? | UC-3.9, UC-4.6, UC-4.9 |
| 4. Do I have too few workers? | UC-2.2, UC-2.4, UC-5.1, UC-5.12 |
