# Triggers and Gates

A **trigger** answers one question: *when should a workflow run start?* A **gate**
answers the opposite: *what must hold before a started run is allowed to proceed?*
Triggers start runs; gates defer them. Aixle
Flow funnels every source — a card moving columns, a timer, a Slack message,
an email, an inbound webhook, a manual click — through one pipeline:

```
event  →  normalize  →  dedup  →  match a trigger  →  start a WorkflowRun
```

Adding a new source means emitting a normalized **event**, never editing the
dispatch logic. This page explains the model end to end.

> **info** Two primitives, not one. **Triggers start runs. Gates defer them.** A CI check is a *gate*, not a trigger — see [Gates](#gates) below. Keeping the two apart is the key to the whole model.

## The trigger pipeline

Every happening becomes a row in `trigger_events` (a normalized envelope:
`event_type`, `source`, `subject`, `data`, `dedup_key`). The matcher loads the
triggers for that event's project and event type, evaluates each trigger's
filter, and — for every match — starts one `WorkflowRun` through the single
shared path (`WorkflowService.start`). A `trigger_dispatches` ledger records
*which event, matched by which trigger, started which run*, and its unique
`dedup_key` guarantees an at-least-once event never launches the same run twice.

## Trigger sources

| Source | Fires when | Where it's configured |
| ------ | ---------- | --------------------- |
| **Column binding** | a card enters a bound column (`auto`) | the workflow's Triggers, or the project's Triggers page |
| **Manual** | you press *Run* on a task or workflow | the UI / API |
| **Schedule** | a timer fires (cron, in a time zone) | the workflow's Triggers, or the project's Triggers page |
| **Chat message** (Slack or Microsoft Teams) | someone addresses the app in the trigger's channel and the message matches | the workflow's Triggers, or the project's Triggers page |
| **Chat button click** (Slack) | someone clicks a button an agent of this project posted in the trigger's channel, and the button's `action_id` matches | the workflow's Triggers, or the project's Triggers page |
| **Inbound webhook** | an external system POSTs to the endpoint | the workflow's Triggers, or the project's Triggers page |
| **Task tracker event** | an issue is created, moves to a status (a column on the tracker's board), is assigned, or gets a comment | the workflow's Triggers, the project's Triggers page, or *Connect a board column* on the Trackers page |
| **Pull request event** | a review is submitted, or a comment is added, on a pull request of a connected repository | the workflow's Triggers, or the project's Triggers page ([below](#pull-request-events)) |
| **Email** | an email reaches the address Flow gives the trigger, from a sender it lets in | the workflow's Triggers, or the project's Triggers page ([Email triggers](/docs/email-triggers)) |

Column binding and manual are **board-native** — the task already exists.
A column binding in `auto` mode starts its run unattended, so like the off-board
triggers it needs auto-run on every step of its workflow.
Schedule, chat, webhook, tracker, pull request and email events originate **off the board** and must therefore
answer "what task, if any, is this run about?" — that is [`subject_policy`](#subjectpolicy).

> **tip** A column starts at most one workflow (see [Board](/docs/board)). Every trigger belongs to a workflow, so a workflow declares how it launches — like `on:` in CI.

## The Triggers page

**Triggers**, under **Work** in the project's sidebar, lists every trigger of
every workflow in the project in one place. Each card shows:

- what it waits for — the column, the chat and its filter, the tracker and the
  status, the schedule, the webhook's verification, or the email address;
- the workflow it starts, which opens that workflow's **Triggers** tab;
- who it runs as, and whether it is switched off.

Filter by **source** — board column, chat (narrowed to the messenger, such as
Slack), task tracker, pull request, schedule, webhook, email, custom event — and
by **workflow**.

People who can write to the project add, edit, switch off and delete triggers
there with the same form as the workflow's Triggers tab; a new trigger asks
which workflow it starts, and an existing one keeps its workflow. **Trigger
type** lists every kind. One the project cannot use yet is greyed out and says
what to set up, and where: **Chat message** needs Slack or Microsoft Teams
connected, **Task tracker event** a tracker that is not detached, **Pull
request** a repository on GitHub, GitLab, Bitbucket or Azure DevOps, and
**Email** an installation whose operator has set up inbound email. A
board-column trigger has no off switch: delete it to stop it. Deleting a webhook trigger also
turns off its URL, and deleting an email trigger removes its address. Viewers see the list only.

A workflow can also be started by hand — the run button on a board task, **Run**
on the workflow, or an agent through the MCP tools. Those starts have no trigger,
so they do not appear on the page.

## Who a trigger runs as

Every trigger records its **creator** — whoever added it, not whoever later
caused the event (the Slack sender, the webhook caller, the email's sender, the
person who moved the card). The Triggers tab shows that name on the card and in the add/edit panel.

Off-board runs (schedule / Slack / webhook / email) belong to the creator — or to the
member or team the trigger was later pointed at (below) — and use *their*
agent credentials, because nobody is at the keyboard when they fire. A trigger
with no creator therefore cannot start one — it is skipped, and the card says so.
Triggers created before the creator was recorded show **Unknown**; an admin can
pick who they run as (below), or re-create them.

A column trigger's run still belongs to the person the card puts on it (the
assignee — or, for a card assigned to a team, the member the team picks —
else whoever moved it), so its creator is provenance only.

Editing a trigger's name, filter, cron or enabled flag never reassigns who it
runs as, and deleting that person's account leaves the trigger in place without
one.

### Changing who an off-board trigger runs as

A company admin or the project's owner can point an existing schedule, chat,
webhook, task tracker or email trigger at another project member: open it, pick the
member under **Runs as**, and save. From the next run on, the trigger's runs
belong to that member and use their agent and its limits — so when one person's
agent hits its usage limit, switching the trigger to someone else keeps it
running, with no duplicate triggers to keep in step. The trigger keeps its id,
settings and history.

The project's members and the company's admins — everyone who can open the
project — are offered, as long as they can carry a run: viewers are left out,
and anyone without an agent connected in the company is listed but cannot be
picked.
Everyone else sees **Runs as** read-only. Each change is recorded in the audit
trail with who made it and the old and new member. Over MCP, the same change is
`update_workflow_trigger` with `run_as_user_id`.

### Running as a team

**Runs as** can also name one of the project's
[teams](/docs/project-teams) — offered when the trigger is
added as well as later, to the same people who may change it. Each run then
goes to one member of the team, picked by the team's strategy from the members
whose agents can take it, and belongs to that member from then on. The trigger
keeps its creator as its author: clearing the team, or picking a person
instead, makes it run as a person again.

When no member can take a run, the run fails at once, naming each member and
why they were passed over, and the failure is reported like any other — on
the runs list, the card, and the chat thread's status card. Over MCP and the
API the field is `run_as_team_id` on `create_workflow_trigger` /
`update_workflow_trigger`: `null` clears it, and naming a person with
`run_as_user_id` replaces it. Each trigger carries its `run_as_team`.

A column trigger has no **Runs as** of its own: its run follows the card, so
a card assigned to a team sends its runs to the team.

### Reacting to a quota stop

Every run that stops on its owner's agent quota — in a team or not — raises a
`workflow_run.quota_exceeded` event carrying the run, its workflow and card,
its owner and team, the runtime, when the quota resets, and the trigger that
started the run. An `event` trigger with that event type starts a workflow on
it: to tell someone, or to move the work elsewhere. A run this event started
does not raise it again, and the event is only ever accepted from Flow itself,
so a webhook cannot pass one off.

## subject_policy

Because a `WorkflowRun` may or may not be about a board task (its
`board_task_id` is nullable), every off-board trigger carries a **subject
policy** — the single field that decides the run's board context:

| Policy | What happens | The run is about | Typical use |
| ------ | ------------ | ---------------- | ----------- |
| `existing_task` | attaches to the task from context | an existing card | column binding, manual |
| `none` | runs with no card | nothing (`board_task_id` is null) | a scheduled background job |
| `create_task` | creates a card first, then runs on it | a fresh card | a schedule/Slack/webhook that should appear on the board |
| `find_or_create_task` | reuses the card linked to the tracker issue, pull request or email thread, or creates and links one | the issue's, pull request's or thread's card | every tracker event about one issue, or every email of one thread, landing on one card |

A scheduled trigger therefore **starts a workflow, not a task** by default
(`subject_policy: none`) — a project-level run you'll find under Workflow Runs,
not on the board. Choose `create_task` (with a target column and a title
template) when you want a visible card for comments, assets, or human handoff.

> **warning** A workflow that reads board context (task description, comments, the linked PR) is **useless run with `none`** — the context is simply empty. The run won't crash, but it won't have anything to work on. Use `create_task`, or only point task-less triggers at task-agnostic workflows.

## Filters — run only when…

A trigger can carry a **filter** over the event payload, so it fires only on
matching events:

```
Slack:   text contains "ship it"   (in the trigger's channel)
Webhook: ref = refs/heads/main AND   repository.name = my-app
Email:   email.subject contains "invoice"
```

Filters are stored as `filter_predicate`. Each condition compares one field of
the event data with an operator — `eq`, `ne`, `contains`, `not_contains`,
`starts_with`, `ends_with`, `gt`, `gte`, `lt`, `lte`, `present`, `blank`, `in`,
`includes` or `regex` — and the conditions are AND-ed.

An email trigger's filter sees the email's subject, sender, `+tag` and flags,
not its text: the fields are listed on [Email triggers](/docs/email-triggers#filters).

> **info** A chat trigger listens in exactly one channel, chosen from the channels connected to your company, and its filter cannot name a channel or any other place. A channel is connected by posting a one-time code in it. How, and what a text condition is compared with, is on the [Slack](/docs/slack) and [Microsoft Teams](/docs/teams) pages.

## Pull request events

A **pull request** trigger starts a workflow when someone reviews or comments on
a pull request (a merge request on GitLab) in a repository attached to the
project. It is the way to have an agent act on review feedback: a reviewer asks
for changes, and the workflow picks the work up on the pull request's branch.

| Event | Fires when |
| ----- | ---------- |
| **A review is submitted** (`pull_request.review.submitted`) | a reviewer approves, requests changes or submits a review with comments |
| **A comment is added** (`pull_request.comment.created`) | someone comments on the pull request, in its conversation or on a line of the diff |

Pick a **Repository**, or leave it on *Any repository in this project*. The
repository has to come through a GitHub, GitLab, Bitbucket or Azure DevOps
connection; a public repository attached without one sends no events.

Narrow it under **Only when**:

- **Verdict** — `review.verdict` is `approved`, `changes_requested` or
  `commented`. A trigger that fixes review feedback wants *Changes requested*.
- **Only when Aixle is mentioned** — `comment.mentions_me`: the comment mentions
  the app. Flow recognizes the GitHub app's `@<app-slug>`, a GitLab service
  account and, once it has written something, an Azure DevOps connection's own
  identity. Elsewhere the switch never matches.
- **Text contains** — the review's or comment's text. Other fields work as
  conditions too: `comment.file`, `pull_request.target_branch`, `actor.name`.

Every step's agent is told which pull request started the run, who reviewed or
commented and what they wrote, and the pull request's branch. When a step has the
repository attached, the agent is told to switch to that branch and push its
commits to it, and to read the pull request's reviews and comments with the
`pull_request_*` tools. Give the step those tools. Text from
the pull request is passed to the agent as data, not as instructions.

**The board task.** *The pull request's task* (`find_or_create_task`) puts every
event about one pull request on one card, created the first time. *The pull
request's task, if it has one* (`existing_task`) uses the card linked to the pull
request by an earlier run of a trigger, or else the card whose run opened the
pull request: a review of a pull request an agent opened for a task brings the
work back to that task.

**Guards.**

- **Reviews and comments Aixle wrote** — through the `pull_request_*` tools, or
  as the GitHub app's bot, a GitLab service account, the Bitbucket app or an
  Azure DevOps connection's own identity — are
  ignored unless **Changes made by Aixle** says otherwise, as for tracker
  triggers. A chain of them stops after five runs, or after ten such events on
  one pull request in an hour.
- **One run per pull request at a time.** While a run of the workflow is working
  on a pull request — whichever of its triggers started it — further reviews and
  comments on that pull request wait. When the run finishes, one more run starts
  for what arrived after its agent had started, and that agent is told how many
  there were. A reviewer who leaves fifteen comments in one review starts one
  run. A cancelled run starts no follow-up.

**Example: fix what a reviewer asks for.**

1. On the workflow's **Triggers** tab, select **Add a trigger** → **Pull
   request**, and pick the repository.
2. **When**: *A review is submitted*; **Verdict**: *Changes requested*.
3. **Subject**: *The pull request's task, if it has one* puts the work back on
   the card whose run opened the pull request; *The pull request's task —
   create it the first time* gives every pull request a card of its own.
4. Attach the repository to the workflow's step, with the `pull_request_*`
   tools, and instruct it along the lines of: *Address every unresolved review
   comment on the pull request, push the fixes to its branch, and reply to each
   comment with what changed.*

A reviewer who requests changes then starts one run on the pull request's
branch. Its replies are Aixle's own, so they start nothing.

**What each host sends.**

| Host | Reviews | Comments | Set up |
| ---- | ------- | -------- | ------ |
| GitHub | approve, request changes, comment | conversation and diff comments | the GitHub app's events ([GitHub](/docs/github)) |
| GitLab | an approval; a review submitted with *Request changes* or *Comment* (GitLab 19.3 and later) | merge request and diff notes | the repository's hook gains the events when the trigger is switched on |
| Bitbucket | approve, request changes | pull request comments | the Aixle Flow app; token connections send no events |
| Azure DevOps | a vote: *Approve* and *Approve with suggestions* approve, *Wait for author* and *Reject* request changes | pull request comments | Service Hooks created when the trigger is switched on |

## Gates

A **gate** is not a trigger — it is a runtime precondition attached
to a single task that **holds the column auto-trigger** until something outside
the run decides.

A gate is created **by a running workflow step**. There are two kinds:

- A **CI gate**, made with the `board_create_gate` tool — for example, an agent
  opens a pull request and then parks the task until CI is green. When the matching
  CI event arrives (GitHub checks / GitHub Actions / GitLab pipeline / Azure DevOps
  build / Azure DevOps pull request policies / Bitbucket pull request statuses), the
  gate resolves with the provider's verdict.
- A **review gate**, put on the task when an automatic step opens a review of a
  page with `request_review`. The first verdict a project member gives on the
  review resolves it. It has no TTL and never goes stale. See
  [Pages and reviews](/docs/pages#reviews).

While any gate is pending, the column auto-trigger will not start the next run for
that task. Once the **last** pending gate has ended, the task acts once: it moves
to the column its gates name, or its column's workflow runs again
([below](#where-the-task-goes-next)).

| | Trigger | Gate |
| --- | ------- | ----------- |
| **Effect** | starts a run | defers the auto-start, then may move the task |
| **Lifetime** | standing config | runtime, one-shot, per task; a CI gate is TTL-bounded, a review gate is not |
| **Created by** | a person, in config | a workflow step: `board_create_gate` (CI) or `request_review` (review) |
| **Cleared by** | — | a matching CI event or reconciliation (CI); a member's verdict, or the review closed from the page's chat (review); or a person removing it |

### Where the task goes next

Whoever creates a gate can say where its task goes once the gate ends:
`on_pass` and `on_fail` each name a column of the task's project, on
`board_create_gate` and on `request_review` alike. The column may sit on any
board, or on none.

| The gates ended as | The task |
| --- | --- |
| every one passed: CI green, a review approved (**Looks good**) | moves to the `on_pass` column, and that column's workflow starts as on any move |
| one failed or went stale: CI red, **CI stale**, a review asking for changes (**Needs changes**) | moves to the `on_fail` column |
| no column named for that outcome, or the column the task is already in | stays, and its column's workflow runs again |

The move replaces the run in the gate's own column: an approved review does not
start the agent just to move the card. The rules behind the table:

- **When.** The task acts once, when its last pending gate ends. Only the gates
  that ended since the task last acted are weighed together: a gate that already
  decided an earlier round does not count again.
- **Which column.** A failure among them outweighs the passes. On the deciding
  side, the latest gate to end that names a column chooses it; when none on that
  side names one, the column's workflow runs again.
- **A review closed without a verdict.** Someone can close a review from the
  page's chat without a verdict. Its gate then counts on the failed side but names
  no column: beside a passing CI gate with `on_pass`, the task does not move, and
  its column's workflow runs again (unless another failed gate names `on_fail`).
- **Column names.** A name must match a column of the task's project exactly,
  case included: `Code Review`, not `code review`. Spaces around it are ignored.
  An unknown name is an error listing the project's columns, and no gate is made.
- **Renaming and deleting.** A route points at the column, not at its name:
  renaming the column keeps it. Deleting the column drops that route, and that
  outcome then runs the task's column again.
- **Where routes are ignored.** `request_review` in an interactive session, or in a
  run without a board task, puts no gate on anything, so `on_pass` and `on_fail` are
  ignored there, without an error.
- **Removing a gate by hand.** Removing a pending gate (the × on its row in the
  task's sidebar, or `delete_gate` over the personal MCP) decides nothing by itself.
  If other gates still wait, the task keeps waiting. If none do, the gates that
  already ended since the task last acted decide; with none, the column's workflow
  runs again. Removing a gate that has already ended changes nothing.
- **Drafts.** A gate set by a draft's test run moves the card without starting the
  next column's workflow.

The column's workflow, here as on any move, starts only for a column bound in
**Auto** mode.

**Where you see the route.** The card's gate tooltip and the task's sidebar show
it, as "Pass → Code Review · Fail → this column again" for a CI gate and
"Approved → Design · Changes → this column again" for a review gate. A review's
screen says what each verdict will do ("Looks good moves task #42 to Design, Needs
changes runs its column again"), and the **Reviews** screen says that a verdict
moves a task on or runs its workflow again. The board activity records a move made
by a gate as the system's.

A step's instructions say which columns to name, for example: "Open a review of
the spec with `on_pass: Design`." The agent gets an error listing the project's
columns when it names one that does not exist.

#### Example: a board that routes itself

A board with **Backlog**, **Spec**, **Design**, **Implementation**, **Code
Review** and **Done**. **Spec**, **Design** and **Implementation** are bound to
workflows in **Auto** mode, and each workflow's automatic step ends by making a
gate:

| Column | Its step ends with | Pass | Fail |
| --- | --- | --- | --- |
| **Spec** | the spec as a page, then `request_review` with `on_pass: "Design"` | → **Design** | no `on_fail`: **Spec** runs again with the feedback |
| **Design** | mockups as a page, then `request_review` with `on_pass: "Implementation"` and `on_fail: "Design"` | → **Implementation** | **Design** is the task's own column: it runs again |
| **Implementation** | a pull request, then `board_create_gate` with `on_pass: "Code Review"` and `on_fail: "Implementation"` | → **Code Review** | **Implementation** runs again to fix CI |

The Implementation step's instructions end like this:

```markdown
When the pull request is open, call `board_create_gate` with
gate_type "github_checks_completed", repo_full_name "acme/shop",
pr_number <the pull request's number>, on_pass "Code Review",
on_fail "Implementation". Then call `finish_session`.

On a new run, first call `board_list_gates`. If the task's last CI gate failed or
went stale, fix the failing checks on the same branch before anything else.
```

Card #42 then goes: **Spec** (review: **Needs changes**, so Spec runs again;
**Looks good**) → **Design** (review approved) → **Implementation** (CI red, so
Implementation runs again; CI green) → **Code Review**, with no one dragging it.
A CI gate that never gets a verdict goes stale after its TTL and counts as a
failure, so it too runs **Implementation** again.

Had the Implementation step also opened a review of a change explainer, with its
own `on_fail: "Design"`, the task would wait for both gates. Green CI with
**Needs changes** on the review is a failure, and the review is the failed gate
that names a column: the task goes back to **Design**.

The review side of this loop, from the reviewer's screen to the next run reading
the feedback, is in [Pages and reviews](/docs/pages#example-7-a-review-loop-on-a-board).

### TTL and reconciliation

A gate must not be able to park a card forever. Every CI gate therefore carries a
**TTL** (`gates.ttl_hours`, 12h by default) alongside the repository and
run/check/pipeline identifiers it was created with, and a scheduled sweep
reconciles the gates whose webhook never arrived:

1. Ten minutes after a gate is created (`gates.reconcile_after_minutes`) it
   becomes eligible for reconciliation, and is re-checked at most that often
   afterwards. The webhook stays the fast path — reconciliation only ever sees
   what it missed.
2. The sweep asks the provider what happened to that exact run. If the provider
   has a verdict, the gate resolves **with that verdict** — a failed check
   resolves as failed, never as a pass.
3. If the run, pull request, pipeline or repository cannot be read at all (deleted
   run, repository detached from the project, integration disconnected), no
   webhook can ever resolve the gate, so it is marked **stale** immediately with a
   diagnostic reason.
4. If the provider says the run is still going — or cannot be reached — the gate
   keeps waiting until its TTL runs out, and is then marked **stale** too.

Whoever gets there first wins, once. If the real webhook arrives while the sweep is
still asking the provider, the webhook's verdict stands and the late answer is
discarded (recorded in the gate's log as `superseded`) — a reported CI failure is
never overwritten by "no verdict", and the card's automation is never released
twice.

A stale gate stops blocking the column auto-trigger (that is the point: the task
moves on, to its `on_fail` column or a new run of its own) but is never recorded as
a success: it counts as a failure. It keeps a `diagnostic_reason`, a
`reconciliation_log` of everything the sweep saw, and it raises a board activity
event. So the four CI states are always distinguishable on the card:

| Card says | Meaning |
| --- | --- |
| **CI pending** | still waiting on the provider, with the age of the wait |
| **CI passed** | provider reported success |
| **CI failed** | provider reported a failure — nothing bypassed it |
| **CI stale** | no verdict was ever obtained; the reason says why |

A task waiting on a review gate shows **Review** instead, with how long it has
waited and the route in its tooltip.

`list_gates` and `board_list_gates` return the same fields (age, TTL, source,
diagnostic reason, reconciliation log, and the `on_pass` / `on_fail` columns) for an
agent, and `delete_gate` still clears a gate by hand.

The CI webhooks resolve gates on waiting tasks; they do not start runs. To start
a workflow from a CI or repository event, point the provider's webhook at an
incoming webhook trigger (below) — see [GitHub](/docs/github) for an example.

> **tip** A card "stuck" in a bound column almost always has a pending gate. Open it: the CI gates panel names the run it is waiting on and how long it has been waiting, and **Waiting for review** names the page. Removing the gate lets the task go on, as [Where the task goes next](#where-the-task-goes-next) describes. A gate marked **CI stale** has already stopped blocking the column — read its reason before re-running anything.

## Inbound webhooks = a start API

The generic gateway turns any external system into a workflow launcher:

```bash
curl -X POST https://<host>/webhooks/in/<endpoint-slug> \
  -H 'Content-Type: application/json' \
  -H 'X-Idempotency-Key: build-7f3a' \
  -d '{ "ref": "refs/heads/main", "repository": { "name": "my-app" } }'
```

The gateway verifies the signature on the raw body (per the endpoint's
strategy), de-duplicates on a stable delivery id, returns `2xx` immediately,
then normalizes the payload into a `webhook.received` event that the matcher
routes to your workflow. In effect, **a webhook endpoint is a small, signed,
idempotent API for starting a workflow** — the groundwork for an
`aixle flow` CLI.

### What the run receives

The JSON body is the run's input, whatever the trigger's subject policy. Every
step's agent finds it in `/workspace/assets/webhook-payload.json`, and its
context says the run came from the webhook and points to that file. Write the
step against the body's fields ("create a card titled `title` in `column`").
A body that is not JSON is not passed on.

### Scope: per project

Triggers are **project-scoped**. Every `WorkflowRun` belongs to a project, so a
webhook endpoint belongs to a project and its triggers start runs there. There
is no "company-wide start" — that would still have to pick a project. Each project
gets its own endpoints and trigger URLs, which is exactly the granularity a CLI
wants: `aixle flow run <workflow> --project <id>`.

### Verification strategies

| Strategy | Header | Notes |
| -------- | ------ | ----- |
| `slack_v0` | `X-Slack-Signature` | HMAC-SHA256 over `v0:{ts}:{body}`, 5-min replay window |
| `hmac_sha256` | `X-Hub-Signature-256` | GitHub-style `sha256=…` |
| `shared_token` | `X-Webhook-Token` | constant-time token compare |
| `none` | — | for trusted, network-isolated sources only |

Secrets are stored encrypted per endpoint and verified on the **raw** request
body. Slack endpoints also answer the `url_verification` handshake automatically.

## Idempotency & guards

- **Ingestion dedup** — a re-delivered webhook (same delivery id) is accepted
  with `2xx` but processed once (`received_webhooks` unique index). An email
  delivered twice to one address (same `Message-ID`) is taken once.
- **Dispatch dedup** — the `trigger_dispatches` ledger suppresses a duplicate
  launch for the same `(event, trigger)`.
- **Cooldown** — `cooldown_seconds` is a minimum gap between two runs of one
  trigger (throttling, *not* dedup). An event inside the window is recorded as a
  skipped dispatch with reason `cooldown`. For a column trigger the gap is per
  card, so moving several cards at once still starts each of them.
- **Skip while running** — a schedule trigger with **Skip while the last run is
  still going** (`schedule_config.skip_while_running`) starts nothing while a run
  it started has not ended (pending, running or paused): the tick is recorded as a
  skipped dispatch with reason `previous_run_active`, and the next tick tries
  again. Runs started another way do not hold it back. Off by default, so a slow
  run is joined by the next one.
- **Auto-trigger guards** — the column auto-trigger is additionally skipped
  while the task has pending **gates**.

> **warning** The cooldown is rate-limiting, not correctness. Idempotency comes from the delivery-id dedup and the dispatch ledger.

## Delivery guarantees (transactional outbox)

Board-native triggers (a task entering a column, a gate resolving, the manual
**Run** button) face a classic dual-write hazard: the task move commits, then the
process dies before the workflow is launched, and the trigger is lost. To prevent
that, those producers record the `trigger_event` **in the same database
transaction as the move/gate change** (`relay_state: pending`), then dispatch it
inline. Either both commit or neither does.

A **relay** — a Temporal cron (`outbox_relay_workflow`, every minute, SKIP-overlap)
— sweeps any event left `pending` past a short grace window (a crash victim) and
dispatches it. So delivery is **at-least-once**, and the dispatch ledger keeps it
to a single launch. The happy path is still the inline dispatch; the relay only
recovers from a crash, so a restart never drops a trigger.

An event whose dispatch keeps failing is retried after 1, 2, 4 … minutes, at most
an hour apart, and marked `failed` after 30 attempts, about a day after the first
failure. New events go before the ones being retried. The bot's own replies in
chat (help, connect, commands) are sent **at most once**: if the process dies just
before sending one, it is not sent again.

> **note** A workflow can, in rare crash windows, be *started* twice (the relay re-launches what a dying process may have already begun). The dispatch ledger collapses this to one run in the common case; design long-running side effects to tolerate at-least-once.

## Data model

| Table | Role |
| ----- | ---- |
| `trigger_events` | the normalized event envelope + audit/replay log; also the transactional **outbox** (`relay_state`) |
| `trigger_bindings` | off-board standing triggers (schedule / Slack / webhook / email) |
| `trigger_dispatches` | audit + idempotency ledger (`event → trigger → run`) |
| `webhook_endpoints` | a registered inbound source (slug, provider, verification, secret) |
| `received_webhooks` | raw inbound deliveries + idempotency store |
| `column_workflow_bindings` | board-native column → workflow binding (`created_by_id` = who added it) |
| `gates` | runtime gates on a task, CI and review, with the `on_pass` / `on_fail` columns they route to |

The pipeline is unified; the storage is not. Board bindings and gates keep
their own tables and semantics — the engine just reads them through the same
match-and-dispatch path. See the [domain model reference](/docs/reference).
