# Asks: an agent asks a person and waits

**Status:** Proposal, 2026-12-04; decisions recorded 2026-12-05 (§4). Not built. Written after reading
[Loopback](https://github.com/LoopBackTools/loopback) (§12), and together with the
interactive pages design ([interactive-pages.md](./interactive-pages.md)): a review page
(§6.9 there) is an ask with a page attached.

An agent in a workflow step can put a question, a piece of work to review, or a
request to do something to a person, and wait for the answer. The person answers in
Flow, or with a button in Slack or Teams. The answer goes back to the same agent, in
the same conversation, and the agent carries on. While nobody answers, the step holds
no worker.

## 1. Why

- **An automatic step cannot ask anything.** It can post to chat (`chat_post_message`),
  but nothing brings an answer back: `chat_read_thread` reads a thread once and says not
  to poll it. An agent that needs a decision ("which database?", "may I delete these
  branches?") guesses, fails, or stops at the end of its turn, where `TurnEnd` nudges it
  and `NoOutput` fails it after 30 minutes.
- **The approval gate does not hold.** A step with `allow_non_interactive: false` is
  meant to wait for a person, but `StepRun#mark_waiting!` has no callers, so
  `waiting_input` is never set and the **Approve / Skip / Retry** bar never renders. The
  agent can end the step itself with `finish_session` (`inject_when :any_session`), and
  the run goes on with no person involved. This was found by the company audit-trail
  work.
- **Chat buttons start new runs; they do not answer.** Since #924 a Slack button starts a
  workflow (`chat.action`). [chat-button-triggers.md](./chat-button-triggers.md) §2 names
  "pausing a run until a person answers" as a separate feature. This is that feature.
- **Review pages need the same wait.** A review page (interactive-pages.md §6.9) is a
  request for review whose body is a page. The waiting, the answer's shape and the rule
  that only a person answers are the same for every ask, so they are designed once, here.

## 2. What exists today

- **Runs wait by polling.** `WorkflowExecutionWorkflowV2` waits on no signal or timer. It
  polls the step's current session through `StepSessionStatusActivity`, backing off from
  30 seconds to 15 minutes, and decides only when that session is `finished`, `failed` or
  `cancelled`. Signals only wake it up. A step waiting a week costs a handful of polls.
- **Suspend and restore** ([session-suspend-restore.md](./session-suspend-restore.md)).
  An interactive session or interactive workflow step can be suspended: its conversation,
  files and unpushed git work go into an archive, and the container is deleted. A
  `suspended` step keeps its run waiting with no worker (§13 there). Restore starts a new
  session that resumes the same conversation with each CLI's resume flag. Restore
  re-provisions the container, so it takes minutes, not seconds.
  `Sessions::Suspension.supported?` is true for `interactive` sessions only.
- **Typing into a session.** `Sessions::PaneInput` types a message into the agent's tmux
  pane and submits it. `TurnEndDetector` reads from the screen whether the turn has ended.
- **Checks on automatic sessions.** `Sessions::Checks::TurnEnd` types a reminder when an
  automatic session ends its turn without `finish_session`, at most three times, then
  fails it. `Sessions::Checks::NoOutput` fails an unattended step whose terminal has not
  changed for 30 minutes.
- **Chat identities.** `ChatIdentity` ties a Slack or Teams sender to the Flow account
  that proved it through the messenger's own sign-in (`slack_sign_in`,
  `microsoft_sign_in`). `ChatIdentity.user_id_for` resolves a sender.
- **Approving from outside the UI.** The personal MCP has `approve_step_run`,
  `retry_step_run` and `skip_step_run`, authorized by the project policy.
- **Notifications.** Mailers only (`SessionMailer`, `TeamMailer`, …). There is no in-app
  notification or inbox.

## 3. Terms

- **Ask.** Questions an agent puts to a person, with what they are about attached: a
  plan, a diff, a file, a page. A review is an ask whose question is "accept this?"; an
  action is an ask with a "Done" option. It has a state and an audience.
- **Audience.** Who may answer: one person or one project team.
- **Answer.** A person's reply: the options they chose, their own words, and notes on a
  page attachment. Only a person gives one (§7.2).
- **Inbox.** A project's screen in Flow listing the asks waiting for an answer, grouped
  by the session that asked. (The pages
  design calls the files that carry a visitor's text into a session "message files", so
  the two words do not meet.)

## 4. Decisions

Proposed 2026-12-04; those marked *decided* were agreed on 2026-12-05.

| # | Decision |
|---|---|
| 1 | *Decided.* **One tool, `ask`** (§5). A review is a question with a proposed answer and the work attached; an action is a question with a "Done" option. Loopback's separate tools per intent were considered and folded into one: one thing for people and agents to learn (§12) |
| 2 | *Decided.* **All questions at once, then wait.** A session has at most one open ask: the agent puts every question it has now into one `ask` (up to 6) and only then waits and is suspended, so a person answers once and the session sleeps and wakes once, not once per question. Every ask **stops the agent's turn**. No "ask and keep working", and no update that needs no answer: an agent tells people things with `chat_post_message` or the board, as today |
| 3 | **No new run state.** The step stays `running` while its session is live, and becomes `suspended` when the session is suspended. "Waiting for an answer" is a label derived from an open ask. `waiting_input` and `mark_waiting!`, which nothing uses, are removed |
| 4 | *Decided.* **Suspended at once**, automatic steps included: once the agent's turn ends on an open ask, its session is suspended; the answer restores it. No live wait (§6.1). A session without the `ask` tool is never suspended for one |
| 5 | **The answer goes back to the same agent** as a message file and a fixed prompt (§6.2). This is the one home of "deliver text into a session and wake it if suspended"; pages link here |
| 6 | *Decided.* **Only a person answers**: a signed-in member in Flow, a linked chat identity, or the person's own agent through their personal MCP (§7.2). No tool of a Flow session answers. Page visitors never answer |
| 7 | **Audience**: the run's person by default; a step may name a project team. The agent cannot choose who it asks |
| 8 | *Decided.* **Expiry**: 7 days by default, set per step. An expired ask wakes the agent with "no answer", and the step's instructions decide what follows: go on with a default, ask again, or fail (§6.4) |
| 9 | *Decided.* The `ask` tool is **a tool of its own, attached to a step like any other** ([tool-attachment.md](./tool-attachment.md)), as creating a page is; it is not injected into every session. A step with both can attach a page it made to an ask: that is a review page, and it behaves as any ask. It is **never given to a page agent**, even when its step has it (§7.1) |
| 10 | Answers are **typed data, size-capped**: chosen options, free text, and notes on a page attachment whose anchor is an opaque string the page defines (§8) |
| 11 | *Decided.* **An inbox per project**, grouped by the session that asked; every member who sees the runs sees it, the audience answers (§7.3) |
| 12 | *Decided.* **Agents know their asks' links.** `ask` returns the ask's link in Flow, so the agent can post it wherever its instructions say (a Slack channel, a tracker comment). Beyond the inbox, the run's chat thread and one email, where people hear of an ask is up to the workflow (§7.4) |
| 13 | *Decided.* **Approval steps hold** (§9): in a step that needs a person, the agent's `finish_session` opens an ask "Ready to finish?" instead of ending the step; the approver is written to the task's activity |

## 5. Agent tools

The descriptions follow Loopback's rule: the intent first, one trigger per case, then
what comes back. The tool list never changes during a session.

One tool, `ask`: "I need a decision, an approval, a fact or an action only a person
has. Put every question you have now into this one call: you cannot ask again until it
is answered." It returns `Asked (ask #12, <link>). End your turn now; the answer arrives as a new
message.` The link opens the ask in the project's inbox; an agent whose instructions name
a place to tell people posts it there with the tools it already has.

Inputs:

- `questions[1..6]` in the shape of Claude Code's `AskUserQuestion`: question, short
  header, 2–4 options with a description each, `multi_select`, one option may be marked
  recommended. The person can always answer in their own words instead.
- `context` in Markdown: why the agent asks, what it proposes.
- `attachments`: Markdown, code or a diff (with a file name), an image or file from
  `/workspace` (uploaded as a run asset), or a page (§8).
- `follows`: the ask this one continues, after "needs changes" or a question asked back
  (§8).
- Limits: an ask at most 256 KiB; one open ask per session (a second call while one is
  open is refused: "ask #12 is still open; add to it next time"); at most 20 asks per
  session per hour. Above them the tool refuses with a reason the agent can act on.

Examples: a review is `"Accept the migration plan?"` with options *Accept
(recommended)* and *Needs changes* and the plan attached; an action is `"Add the
STRIPE_KEY config item"` with the option *Done*.

The context builder adds one short paragraph to a session that has the tools: who will
answer, that the turn must end after a blocking ask, and that answers arrive as files.

## 6. Waiting and waking

### 6.1 Suspended at once

```
agent calls ask ──▶ ask open, people notified, link returned
        │
agent ends its turn
        │
   suspend the session (checkpoint, container deleted, step `suspended`)
        │
      answer ──▶ restore the step's session ──ready──▶ delivered (§6.2)
```

- **No live wait** (decided 2026-12-05). A short live wait before suspending, so that a
  quick answer skips the minutes a restore takes, was proposed and dropped: it holds a
  worker for every ask, and most answers take longer than a few minutes.
- **Automatic steps** (decided 2026-12-05). `Sessions::Suspension.supported?` gains: an
  automatic workflow step session with an open ask. A step without the `ask` tool cannot
  open one, so it is never suspended this way. While an ask is open, the session is
  treated as one with a person in the loop. Everything else about suspend stays as built: same
  archive, same `suspended` step, same V2 wait, no Temporal change.
- **Interactive steps and sessions.** An ask never suspends them: an interactive session
  is a person's working space, and putting it to sleep under them would surprise them. It
  keeps the worker as any interactive session does, until its 23-hour limit or its
  Suspend button. If it is suspended that way while an ask is open, the answer restores
  it as for an automatic step.
- **Who restores.** Flow restores on the answer, with the session owner's credential, as
  the Restore button does today (`SessionService.restore_step`). A restore that fails
  leaves the ask answered and fails the step with the restore's error.
- **The CLI cannot resume.** Restore then starts the CLI fresh, with the old conversation
  left as files (session-suspend-restore.md §5.3). The delivered message repeats the
  ask's question with the answer, so a fresh agent can still carry on.

### 6.2 Delivering a message into a session

One mechanism for asks and for pages:

1. The text is written to a file in the session's container, never typed. Each feature
   has its own folder: asks write `/workspace/.aixle/asks/<ask>.md`; pages write
   their message files.
2. When the agent's turn has ended (`TurnEndDetector`), a fixed short prompt is typed with
   `Sessions::PaneInput`, naming the file: `Aixle: <name> answered ask #12. Read
   /workspace/.aixle/asks/12-1.md and continue.` No text from a person goes through
   tmux.
3. If the agent is mid-turn, the file waits and the prompt is typed at the next turn end.
4. If the session is suspended, it is restored first (§6.1) and the prompt is typed once
   it is `ready`.
5. One delivery at a time per session, in order, under the session's row lock. A wake
   that is already under way is not started twice.

### 6.3 Checks that stand aside

A session waiting on an open blocking ask is waiting on purpose:

- `TurnEnd` does not type its reminder (as it already skips `AuthPause.paused?`);
- `NoOutput` does not fail it.

Both resume once the ask is answered, closed or expired.

### 6.4 Expiry

- Default 7 days, set per step from 1 hour to 30 days, and never past the step's
  suspend window (`Sessions::Suspension.window_end`, under the run's 40-day ceiling).
- An hourly sweep expires asks past `expires_at`: the ask becomes `expired`, and the
  agent is woken (§6.2) with "Ask #12 expired without an answer". What follows is the
  step's instructions' call: go on with a stated default, ask again, or end the step as
  failed (decided 2026-12-05). An agent with no such instruction is told by the context
  paragraph to fail the step with the reason.
- The audience is reminded one day before expiry.
- The 30-day archive of a suspended session outlives the 7-day ask, so the ask always
  ends first.

## 7. Who answers, and how

### 7.1 Audience

- **Default:** the run's person (`WorkflowRun#user`, whose credential the run uses), or
  the owner of a standalone interactive session.
- **Per step:** a project team ([project-teams.md](./project-teams.md)). Anyone in the
  team may answer; the first answer wins and the others see who answered.
- The agent cannot name people. An injected agent must not be able to message anyone it
  likes in the company.
- **Not in page sessions.** A page agent takes its setup from a workflow step, but its
  messages come from page visitors. With the `ask` tool, visitors could make it ask the page's
  owner anything, and the owner's answer would reach every visitor; and with no run, it
  has no audience. The `ask` tool is left out of a page agent's session even when its step
  has it (interactive-pages.md §6.5).
- Project members who can see the run can read its asks.

### 7.2 Only a person answers

- **Allowed:** a signed-in member in Flow (web session, CSRF); a chat click or form from a
  sender whose `ChatIdentity` resolves to a Flow user in the audience.
- **Refused:** every tool of a Flow session (no session answers an ask); a chat sender with no linked
  identity (told how to link, nothing recorded); a page visitor. Visitors hold only a
  page password, and their chat and canvas messages are untrusted text, not a person's
  answer (interactive-pages.md §6.5). The pages origin has no route to asks.
- **The personal MCP answers** (decided 2026-12-05). It gets `list_my_asks`,
  `list_project_asks` and `answer_ask`, so a person can ask their own agent (Claude Code,
  Cursor, …) "what am I blocking?" and answer through it. `list_my_asks` lists the open
  asks whose audience includes the person; `list_project_asks(project_id)` lists every
  ask of a project, as the project's inbox does (§7.3), including those addressed to
  someone else or to a team the person is not in: they can see who is holding a run up.
  `answer_ask` still answers only asks whose audience includes the person. Its token is the person's own, issued to them by
  OAuth, and never reaches a Flow session; the answer is recorded as theirs, `via: mcp`.
  Loopback refuses this (`reply.not_a_person`); we accept it as the person's choice, as
  `approve_step_run` already is. A person who lets their agent answer unattended answers
  for it.

### 7.3 In Flow

- **Run page.** The step shows "Waiting for <audience> · ask #12 · 6 days left" and the
  answer form inline.
- **Inbox** (decided 2026-12-05). One per project, at
  `/company/<slug>/projects/<id>/inbox`, in the project's navigation with the count of
  open asks. It lists asks grouped by the session that asked: each group shows the run,
  the step and the task, the open ask with its questions and answer form, and the asks it
  follows above it. Every project member who can see the runs sees the inbox; only the
  ask's audience can answer, and a filter shows "waiting for me". Answered and expired
  asks are in a second tab. An ask with a page attached opens the project's review screen
  (interactive-pages.md §6.9), which issues the page's signed URL; the inbox does not
  frame pages itself.

### 7.4 Slack and Teams

- **Where.** In the run's thread when the run started from chat (`shared_context.chat`).
  Elsewhere only when the step names a channel. Direct messages are an open question.
- **Buttons.** A question with one question and at most four options is posted with a
  button per option and an **Answer in Flow** link. Anything larger posts the summary and
  the link. Teams uses an Adaptive Card with `Action.Submit`.
- **Handling a click.** Asks use a reserved action id prefix (`aixle_ask:`), handled
  before `chat.action` trigger matching, so a click on an ask's button never starts a
  workflow. The request's own signature is checked as today; then the ask must belong to
  the integration's company, the sender must resolve through `ChatIdentity`, and the user
  must be in the audience.
- After an answer, the message is updated to say who answered and what.

### 7.5 Email

The audience gets one email with the ask's title and a link to it. Direct messages in
Slack or Teams are not sent by Flow: a workflow that wants them has its agent post the
ask's link (decision 12). A reply by email does
not answer: a sender address proves nothing.

## 8. Answers, reviews and follow-ups

- **Answer shape.** For each question, the chosen option or options and free text. On a
  page attachment, notes as well: each `{anchor, text}`, where the anchor is an opaque
  string of at most 512 bytes that the page's comment mode defines (a DOM or canvas id).
  Flow stores and returns anchors; it never parses them. Other attachments take no notes
  in the first build: the free text says where.
- **Follow-ups.** After "needs changes", the agent revises and asks again with `follows`
  set; Flow shows the asks as one thread. A person can ask something back in their own
  words; the agent answers by asking again the same way.
- **Answer size.** At most 64 KiB per answer, 200 notes.
- **Review pages.** An ask with a page attached. Its frame, the postMessage bridge, the
  origin check and the Submit button in Flow's own footer stay in interactive-pages.md
  §6.9; it submits through the same answer endpoint as every ask.

## 9. Approval steps

With asks, the approval gate can hold. Proposed, as its own phase:

- In a step that is not allowed to run without a person (`allow_non_interactive: false`),
  the agent's `finish_session` does not end the step. It opens an ask, "Ready to
  finish?" (*Finish* / *Needs changes*), with the agent's summary.
- The step finishes when a person approves it: the answer, or **Finish session**.
  *Needs changes* goes back to the agent as any answer does.
- The approver is recorded on the ask, and the board task's activity says it in plain
  words: "Step "Deploy plan" approved by Dana Kim". A run without a board task shows it
  on the run page only.

Decided here on 2026-12-05. The company audit trail work found the gap and
needs "who approved a step"; until it is built, the task's activity is the record, and
its rows can be migrated into the audit trail later.

**Activity rows.** `BoardActivity` gains `step_approved` (actor: the person) and
`ask_answered`. An ask opened on a task's run writes `human_help_requested`, an event type
that exists today and that nothing writes yet.

## 10. Data model

**`asks`**: `company_id`, `project_id`, `workflow_run_id` (null for a standalone
session), `step_run_id`, `terminal_session_id`, `board_task_id` (null when the run has
none), `follows_ask_id`, `state` (`open`, `answered`, `expired`, `cancelled`), `title`,
`audience_user_id` or `audience_team_id`, `expires_at`, timestamps.
A cancelled run or skipped step cancels its open asks.

**`ask_entries`**: `ask_id`, `author` (`agent` or `person`), `user_id` for a person,
`via` (`web`, `slack`, `teams`, `mcp`), `body` (jsonb: the questions and attachments, or the
answer), `created_at`. The answer and its answerer live here.

Chat messages an ask posts go into the existing `chat_messages` ledger, so a click can be
traced back to its ask.

## 11. Threats

| # | Threat | Answer |
|---|---|---|
| A1 | An agent answers or approves its own ask | No tool of a Flow session answers; answers need a web session, a linked chat identity, or the person's own personal MCP token, which never enters a Flow session |
| A2 | An injected agent floods people | Audience fixed by the step; 3 open asks per session; 20 per hour; size caps |
| A3 | Ask content leaks the reader | Markdown rendered sanitized, no remote images or scripts (an image URL tells its host who read the ask and when), links shown with their target |
| A4 | A forged or replayed chat click | Provider signature, ask in the integration's company, sender resolved through `ChatIdentity`, sender in audience, ask still open |
| A5 | A page visitor answers | No route from the pages origin; visitor text never becomes an answer |
| A5b | A visitor steers a page agent into asking the owner | Page agents never get the `ask` tool (§7.1) |
| A6 | An answer as prompt injection | The answerer is an authorized member, recorded by name; the answer arrives as a file the agent reads, not as typed text |

## 12. Prior art: Loopback

[Loopback](https://github.com/LoopBackTools/loopback) (MIT, read 2026-12-04, version
0.8.6) is an MCP server and web inbox for coding agents, deployed as one Cloudflare
Worker. Its agent tools are `ask_question`, `request_review`, `request_action`,
`send_update`, `update_ask`, `close_ask`, `search_asks` and `read_ask`. A call blocks
until the person answers, kept open by MCP progress every 25 seconds or run as an MCP
Task. Its Claude Code plugin sends plan approval and permission prompts to the inbox
through hooks.

Taken from it: questions in `AskUserQuestion`'s shape; replies that say what to do next;
follow-ups that carry only what is still open; notes tied to what they are on; a fixed tool list for the prompt cache; and above all the split between a
person's credential and an agent's, under which an agent can never answer.

Not taken: one tool per intent (folded into one `ask`, §4); the blocking call (a waiting agent holds its container, and our agent MCP is
served by Rails, which must not hold a request for minutes); Cloudflare as the host; its
inbox UI (React outside Mantine); plan mode and permission prompts (agents in Flow
containers run without them). We do what it cannot: suspend the waiting agent and wake it
with the answer.

## 13. Phasing

1. **Core.** `asks` and `ask_entries`; the `ask` tool with questions, context, file
   attachments and `follows`; suspend for automatic steps; delivery (§6.2);
   checks that stand aside; expiry; the run page panel, the inbox and the email.
2. **Chat.** Notifications in the run's thread, buttons and cards, `aixle_ask:` actions.
3. **Approval steps** (§9).
4. **Review pages**: a page as an attachment, notes from its comment mode
   (interactive-pages.md phase 4).

## 14. Open questions

None at the moment.

Decided on 2026-12-05 and moved into the text: approval steps are designed here, recorded
in the task's activity (§9); suspend at once (§6.1), expiry wakes the
agent (§6.4), notifications beyond the inbox, the run's thread and one email are the
workflow's (decision 12), and the personal MCP answers (§7.2).

## 15. Related

- [interactive-pages.md](./interactive-pages.md): review pages, message files, page
  visitors.
- [session-suspend-restore.md](./session-suspend-restore.md): suspend, restore, the
  run's wait.
- [chat-button-triggers.md](./chat-button-triggers.md): buttons that start runs.
- [tool-attachment.md](./tool-attachment.md): how a step gets its tools.
- [project-teams.md](./project-teams.md): teams as an audience.
