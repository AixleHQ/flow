# Project teams

Every run belongs to one person and uses their own agent subscription, so when
that person's quota runs out, every run they own stops. A **team** spreads the
work over several people: a named group of project members that a card can be
assigned to and a trigger can run as. Each run goes to one member, picked when
it starts. From there the run is that member's: their agent credential,
their connections, and their name on everything the agent does.

This page is about teams of project members. Connecting Flow to Microsoft
Teams chats is [Microsoft Teams](/docs/teams).

**Teams**, next to **Members** in the project's sidebar, shows one card per
team: its strategy, its members in order, the member the next run goes to and
the agent it would start on (marked **Next · Claude Code**, for a run whose steps
pin no runtime), and what uses the team — triggers and cards. Each member
carries a status:

| Status | Meaning |
| --- | --- |
| **Ready** | Can take a run now |
| **On hold until** a date | Their agent ran out of quota; they are passed over until it resets |
| **Login expired** | Their agent's login can no longer be renewed; they are passed over until they sign in again from Profile |
| **Paused** | Switched off in this team by whoever manages it; they are passed over until switched on again |
| **Can't take runs** | Hover for the reason — no agent connected, a viewer, or no longer in the project |

## Strategies

The strategy decides who the next run goes to:

| Strategy | The run goes to |
| --- | --- |
| **Priority** | The first member down the list who can take it. One subscription is used up before the next is touched |
| **Round robin** | The next member after the one picked last, going around the list |
| **Most quota left** | The member whose agent has the most quota left. Members with no usage reading come after the ones with one, in turn |

Whatever the strategy, a member who is already running a session on the
runtime the run needs is passed over for one who is free, so parallel runs
spread over several accounts instead of piling onto one. When every member is
busy, the strategy's first choice takes the run anyway.

## Who can take a run

A member is picked only when they:

- are not paused in the team;
- can still start runs in the project — not a viewer, not removed;
- have an agent connected for **every** runtime the run needs — each step's
  pinned runtime, and for steps that pin none the first agent in their own
  order (Profile → Agent Runtimes) that can run;
- have a working login on each of those agents — one whose token can no longer
  be renewed is skipped, the same login a run of their own would be refused on;
- have none of those agents on hold.

An agent goes on hold when a run stops on its quota: until the usage window
resets, as the provider reports it, or the date the CLI's own message gives,
else for an hour. Signing in to that agent again from Profile clears the hold.
A step that pins no runtime passes over an agent on hold for the next one in
its owner's order, in a team or not. A step pinned to that agent waits for a
worker like any other step, then fails before its agent starts, with *Kiro CLI
account limit reached: Anna's account is on hold until …*, and a team hands it
on as it would any quota stop.

**When nobody can take the run, it fails at once**, before any agent starts,
and spends nothing. Its error names every member and why they were skipped —
*Anna: Kiro CLI quota exhausted until …; Pavel: has no GitHub Copilot CLI
connected* — and shows wherever a failed run does: the card, the runs list,
the chat thread's status card. There is no fallback to the person who
triggered it.

**When the quota runs out in the middle of a run**, or the agent's login
fails, a step that pins no runtime first runs again on the member's next agent
in their order that can run. Only when they have none left does the step run
again as the team's next member: that step and every step after it run as them,
starting from the top of their own order, and the handover is recorded. This does not depend on the
step's **On Failure** setting and does not use up its retries, so a team needs
no retry on its costly steps to survive a quota stop. A run never goes back to
a member it has left. When nobody is left to take it, a quota stop fails the
run; a login failure is then handled by the step's **On Failure**, as it would
be for anyone.

## Pausing a member

To steer runs by hand — one person's subscription is nearly spent and another's
is not — pause a member instead of taking them out. Open the team with **Edit**,
turn off the switch next to their name and save. Turn it on again to resume.

- A paused member stays in the team and keeps their place in its order. New
  runs go to the others, whatever the strategy, and a run stopped on a quota or
  a login is not handed to them.
- A run they already own carries on as theirs.
- Nobody is mailed or notified. The member shows as **Paused** on the Teams
  page, and the audit trail records who paused or resumed them.
- The pause is for this team only: cards assigned to the person, and their
  other teams, are not affected. They still hear about the team's cards.
- With every member paused, the team's runs fail at once, as when nobody can
  take them.

## Using a team

- **Cards.** Pick the team under **Teams** in the card's assignee list, or
  assign several cards at once from the selection bar. Every run of the card —
  from its column, from **Run**, or **Retry run** — picks again, so one card's
  runs can go to different members. The card's Runs tab and Sessions & Runs
  show who a run went to: *Planner → Anna*. The board's **Assignee** filter
  takes a team.
- **Triggers.** A trigger that does not start from a card — schedule, chat,
  webhook, task tracker, email, event — can run as a team: pick the team under
  **Runs as**. A column trigger's run follows the card, so a card assigned
  to a team goes to the team. See [Triggers & gates](/docs/starting-work).
- **Agents.** A workflow can hand a card to a team itself: `board_list_members`
  lists the project's teams next to its people, and `board_create_task` and
  `board_update_task` take `assignee_team_id`.

Every quota stop, in a team or not, also raises the
`workflow_run.quota_exceeded` event. An event trigger listening for it — set up
over the API or the personal MCP server — can start a workflow that tells
someone or deals with it.

## Who manages teams

| Action | Who |
| --- | --- |
| Create, rename or delete a team; set its strategy, members and their order; pause or resume a member | The project owner and company admins |
| Set a trigger's **Runs as** to a team | The project owner and company admins |
| Assign a card to a team | Anyone who can assign the card to a person |
| Leave a team | The member, from the Teams page or their profile |

- Only the project's members can be added. Someone without an agent can be
  added; they are skipped, with the reason, until they connect one.
- Adding someone mails them, with a link to leave. Taking them out mails them
  too, unless they left themselves.
- Losing access to the project — removed from it or from the company, or made
  a viewer — takes a person out of the project's teams.
- Deleting a team clears it from its cards. A team that a trigger runs as
  cannot be deleted; the error lists those triggers.
- Members added, removed, paused, resumed or leaving, a changed strategy, and a run handed to
  another member on a quota stop or a failed login are all in the audit trail.

Over the personal MCP server the same management is `list_project_teams`,
`create_project_team`, `update_project_team` (its `paused_member_ids` pauses
members) and `delete_project_team`.

## Staying out of teams

**Profile → Account → Teams** lists the teams you are in, each with
**Leave**. **Don't let anyone add me to a team** keeps you out of all of
them: turning it on takes you out of every team you are in — each project's
owner is told — and adding you is refused while it is on.
