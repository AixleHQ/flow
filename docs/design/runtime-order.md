# Runtime order

**Status:** built 2026-12-07 (#1036) — the order and the pass-over at launch. Handing a step
that already stopped on quota or login to the next runtime is the next phase
([below](#next-moving-a-stopped-step-to-the-next-runtime)), not built.
The user-facing description is on the docs portal's **Getting started** page
("Your profile") and in the `required_agent_runtime` row of **Workflows**.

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
   first, numbered, with up and down arrows; agents not connected follow under their own
   heading. The Default Runtime select is gone; the side card keeps Default Models.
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
6. **A step that already stopped is not moved to another runtime** in this phase.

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

- `default_agent_credential_id` stays on `company_memberships` and in the current-user
  props, where it now names the credential of `default_agent_runtime`;
- `PATCH /profile` still takes `default_agent_credential_id` from an older page and moves
  that runtime to the front of the order.

Both shims and the column go in the release after this one.

## Next: moving a stopped step to the next runtime

What the customer also asked for: when a session fails to start or stops on quota or
login, try the next runtime. The shape, for when it is built:

- in `WorkflowExecutionWorkflow#recover_from_step_completion_failure`, a step that stopped
  on `quota_error` or `auth_error` and pins no runtime runs again on the next runtime in
  its owner's order, behind a new Temporal patch, without spending a retry;
- in a team run, the owner's order is walked first and the run is handed to the next
  member after it; the handoff guard moves from "once per member" to "once per member and
  runtime", recorded in the audit, so two failing logins cannot pass a run back and forth;
- a step with a `preferred_model` of one runtime drops it on another;
- the step run records the runtime it moved from and why;
- a run started by hand pins `agent_runtime` today (the Run drawer always sends one), so
  it never moves; offering "my order" in the drawer is part of this phase.
