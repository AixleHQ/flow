# Runtime order

**Status:** built 2026-12-08 (#1036) — the order, the pass-over at launch, and moving a
step that stopped on quota or login to the next runtime. The user-facing description is
on the docs portal's **Getting started** page ("Your profile"), in the
`required_agent_runtime` row of **Workflows**, and on **Project teams**.

A member's **runtime order** is the order their connected agents are tried in for a
workflow step that pins no runtime. It replaces the single Default Runtime.

## Problem

A step without `required_agent_runtime` ran on the run owner's Default Runtime, else
their newest credential. Two things went wrong with that:

- Connecting an agent made it the Default Runtime every time
  (`AgentCredential after_create :set_as_membership_default`). A member with Claude Code
  who connected Cursor had every unpinned step move to Cursor without noticing. #1029
  stopped that first; the runtime order replaces the callback.
- One runtime was the only answer. When its quota ran out or its login expired, every
  unpinned step failed, though the member had another agent connected.

A customer asked for an ordered list of runtimes, per account or per project, with the
next one used when the first cannot start.

## Decisions

1. **The order belongs to the member, per company**, not to the project: "the order my
   agents run in". The same person has a separately billed set of credentials in each
   company, so the order lives on `company_memberships`, beside the credentials it
   orders. A project-level list was considered and rejected.
2. **The Agent Runtimes card is the order.** On Profile → Account, connected agents come
   first, numbered, each with a drag handle; agents not connected follow under their own
   heading. The Default Runtime select is gone; the side card keeps Default Models.
   Redesigned 2026-12-09 (#445): the card states the rule in one line above the list
   ("Flow tries runtimes top to bottom"), every card has one layout with a status chip
   (Connected, Expiring soon, Sign-in required, Limit reached) and the vendor's raw error
   behind the ⓘ details, and the up and down arrows gave way to dragging: a card is picked
   up from anywhere but its buttons (on a touch screen after a press and hold, so a swipe
   still scrolls), and its handle also moves it with the keyboard (space to pick up, arrow
   keys, space to drop).
3. **No switch to keep a connected runtime out of the order.** Every connected runtime
   takes part; moving it last, or disconnecting it, is how a member keeps it out of the
   way.
4. **The order is of runtime types, not of credentials.** A runtime disconnected and
   connected again keeps its place. A runtime connected for the first time joins the end.
5. **A runtime that cannot start is passed over at launch.** "Cannot start" is the test
   the launch preflight already applies (inactive, or an expired login that no refresh
   can save) plus a quota hold (`quota_exhausted_until`, set by `QuotaHold` when a run
   stopped on quota). When no runtime can start, the first in order is used anyway, so
   its launch says what is wrong, as it did before there was an order.
6. **A step that stops on quota or login runs again on the next runtime** in its owner's
   order, without spending a retry. Only a step that pins no runtime, in a run not
   started on a chosen runtime, moves: a runtime someone chose is used alone.

## Data model

`company_memberships.runtime_order` — `string[]`, default `[]`, not null. Each element is
an `AgentRuntime` id; the model refuses unknown ids and duplicates.

The migration fills it from what each member had: the default credential's runtime
first, then the rest newest first — the order the old fallback picked them in.

`AgentCredential after_create :join_runtime_order` appends the runtime when it is not
listed yet (one `UPDATE … array_append`, so two logins finishing together cannot drop
each other's runtime). Removing a credential leaves its runtime in the list.

## Resolution

`Agents::RuntimeOrder` (`app/services/agents/runtime_order.rb`):

- `sort(credentials, order)` — the listed runtimes in order, then any credential whose
  runtime is not listed, newest first;
- `pick(credentials, order)` — the first of them that is `AgentCredential#launchable?`,
  else the first;
- `runtime_for(user_id:, company_id:)` — `pick` for one member in one company.

A workflow step's runtime is, in order: the step's `required_agent_runtime`, the run's
`agent_runtime` (picked when the run was started by hand), the run owner's
`RuntimeOrder.runtime_for`, `claude_code`. `SessionService.build_for_workflow_step` and
`SessionConfigResolver#resolve_agent_runtime` both use it; the resolver's trace reports
the source as `runtime_order`.

`CompanyMembership#credentials` (and so `configured_agents` and the current user's
`agentCredentials`) come in the member's order, and `default_agent_runtime` is
`pick` over them. Everything that preselects a runtime — the new-session form, the Run
drawer, the Aixle Builder — starts on that one.

`AgentCredential#launchable?` is asked on every page (the current-user props), so a login
whose expiry `#sync_expires_at` keeps in the clear says it has not passed is answered
without decrypting the credential.

## Teams

`ProjectTeams::Picker` takes the runtime of a step that pins none from the member's own
order (`RuntimeOrder.pick`) instead of their default. Consequences:

- a member whose first runtime is on hold or signed out, but whose next one can run, is
  a candidate, and the run goes to them on that next runtime. Before, they were skipped;
- each member is judged by their own order, so two members of one team may run the same
  unpinned step on different agents;
- the preview names the runtime as well as the member: the Teams page shows
  **Next · Cursor CLI**, and each member's runtimes are listed in their order.

What a team hands on after a step stops (`ProjectTeams::Handoff`) is unchanged.

## Rollout

The page and the API ship together, but a rolling deploy can serve an older page from a
newer pod and the other way round. For one release:

- `default_agent_credential_id` stayed on `company_memberships` and in the current-user
  props, where it named the credential of `default_agent_runtime`;
- `PATCH /profile` still took `default_agent_credential_id` from an older page and moved
  that runtime to the front of the order.

Both shims and the column were removed in the release after (2026-12-08). The column was
dropped without an `ignored_columns` release, so a membership created on a pod of the
previous release during that rollout fails once.

## Moving a stopped step

When `CompleteStepActivity` reports `quota_error` or `auth_error`,
`WorkflowExecutionWorkflow#recover_from_step_completion_failure` (behind the
`next-runtime-after-stop` patch) asks `workflow_move_to_next_runtime_activity`
(`Agents::NextRuntime.move!`) first:

1. the step pins a runtime, the run was started on a chosen runtime, or the stopped
   session is unknown → not moved;
2. the next runtime is the first in the owner's order, leaving out every runtime in
   `WorkflowRun#runtimes_stopped_on` (the runtimes the current owner's sessions in this
   run stopped on, quota or login), that is `launchable?`. None → not moved;
3. otherwise append to the stopped step run's `error_message` which runtime stopped, why,
   and which one it runs on now; clear the run's `failure_reason` and
   `failed_agent_credential_id`; and the workflow runs the step again in a new step run,
   whatever its `on_failure` says and without counting toward `max_retries`.

The new step run's session gets its runtime from the same resolution as any step:
`SessionService` and `SessionConfigResolver` pass `runtimes_stopped_on` to
`RuntimeOrder.pick` as `except`, so it lands on the runtime the activity named. Later
steps of the run that pin none leave those runtimes out too. A step pinned to a runtime
the run stopped on still starts on it, unless that login is on a quota hold: then it
fails as a quota stop once it gets a worker, before its container starts
([project-teams.md](project-teams.md), "Quota exhaustion").

A model is named for one runtime. A step whose runtime the stops changed runs on the
new runtime's default model: its `preferred_model` and the run's requested model are
dropped (`SessionService.workflow_step_runtime` reports the move).

When the step is not moved, what came before runs unchanged: a team run goes to the
team's next member (`ProjectTeams::Handoff`), then a quota stop fails the run and a login
failure goes to the step's `on_failure`. A new owner starts from the top of their own
order: `runtimes_stopped_on` counts only the current owner's sessions.

The run never goes back to a runtime it stopped on, so the moves end after one per
runtime the owner has.

### Where the build departs from the proposal

- The handoff guard stays "once per member". A run is handed to the next member only
  after its owner's order has nothing left, so a member the run has left has nothing it
  could go back to.
- The Run drawer still sends the runtime picked in it, and a run started from it never
  moves. "Use my order" in the drawer was proposed and dropped (decided 2026-12-08): a
  run started by hand stays on the runtime picked for it, which is used alone.
- The move is written into the stopped step run's error message, not into a new column
  or an audit: the step run already shows the session, and so the runtime, it ran on.
