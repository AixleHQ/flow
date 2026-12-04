# Reviews: an agent submits work for review and waits

**Status:** Proposal, 2026-12-04; narrowed and decisions recorded 2026-12-05 (§4). Not
built. Written after reading [Loopback](https://github.com/LoopBackTools/loopback) (§12),
together with the interactive pages design ([interactive-pages.md](./interactive-pages.md)):
a review page (§6.9 there) is a review with a page attached.

It started as *asks*, where an agent could put any question to a person. On 2026-12-05 it
was narrowed to reviews (§14): an agent allowed to ask always finds something to ask,
and what a team needs from a person is a look at the work, not answers to questions.

An agent in a workflow step submits a piece of work for review: a plan, a diff, a
document, a page. A person approves it or asks for changes, with notes. The verdict goes
back to the same agent, in the same conversation, and the agent carries on. While nobody
reviews, the step holds no worker.

## 1. Why

- **An automatic step cannot get a person's eyes on its work.** It can post to chat
  (`chat_post_message`), but nothing brings a verdict back: `chat_read_thread` reads a
  thread once and says not to poll it.
- **The approval gate does not hold.** A step with `allow_non_interactive: false` is
  meant to wait for a person, but `StepRun#mark_waiting!` has no callers, so
  `waiting_input` is never set and the **Approve / Skip / Retry** bar never renders. The
  agent can end the step itself with `finish_session` (`inject_when :any_session`), and
  the run goes on with no person involved. This was found by the company audit-trail
  work.
- **Review pages need a wait.** A review page (interactive-pages.md §6.9) is a review
  whose attachment is a page. The waiting, the verdict's shape and the rule that only a
  person reviews are the same for every review, so they are designed once, here.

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
- **Approving from outside the UI.** The personal MCP has `approve_step_run`,
  `retry_step_run` and `skip_step_run`, authorized by the project policy.
- **Notifications.** Mailers only (`SessionMailer`, `TeamMailer`, …). There is no in-app
  notification or inbox.

## 3. Terms

- **Review.** One piece of work an agent submits: a title, a summary of what was done
  and what to look at, and attachments (a plan, a diff, a file, a page). It has a state
  and an audience.
- **Audience.** Who may review: one person or one project team.
- **Verdict.** A person's reply: *approve* or *changes*, their own words, and notes on a
  page attachment. Only a person gives one (§7.2).
- **Reviews screen.** A project's screen in Flow listing the reviews waiting, grouped by
  the session that asked. (The pages design calls the files that carry a visitor's text
  into a session "message files", so the words do not meet.)

## 4. Decisions

Proposed 2026-12-04; those marked *decided* were agreed on 2026-12-05.

| # | Decision |
|---|---|
| 1 | *Decided.* **Reviews only, no questions.** One tool, `request_review` (§5). An agent cannot put a free question or a request for action to a person: one that may always finds a reason to, and it hands people decisions the step's instructions should make (§14) |
| 2 | *Decided.* **One review at a time.** A session has at most one open review. Requesting one **stops the agent's turn**: no "submit and keep working" |
| 3 | **No new run state.** The step stays `running` while its session is live, and becomes `suspended` when the session is suspended. "Waiting for review" is a label derived from an open review. `waiting_input` and `mark_waiting!`, which nothing uses, are removed |
| 4 | *Decided.* **Suspended at once**, automatic steps included: once the agent's turn ends on an open review, its session is suspended; the verdict restores it. No live wait (§6.1). A session without `request_review` is never suspended for one |
| 5 | **The verdict goes back to the same agent** as a message file and a fixed prompt (§6.2). This is the one home of "deliver text into a session and wake it if suspended"; pages link here |
| 6 | *Decided.* **Only a person reviews**: a signed-in member in Flow, or the person's own agent through their personal MCP (§7.2). No tool of a Flow session reviews. Page visitors never do |
| 7 | **Audience**: the run's person by default; a step may name a project team. The agent cannot choose its reviewer |
| 8 | *Decided.* **Expiry**: 7 days by default, set per step. An expired review wakes the agent with "no verdict", and the step's instructions decide what follows: go on, request again, or fail (§6.4) |
| 9 | *Decided.* `request_review` is **a tool of its own, attached to a step like any other** ([tool-attachment.md](./tool-attachment.md)), as `page_create` is; it is not injected into every session. A step with both can attach the page it made: that is a review page. It is **never given to a page agent**, even when its step has it (§7.1) |
| 10 | Verdicts are **typed data, size-capped**: approve or changes, free text, and notes on a page attachment whose anchor is an opaque string the page defines (§8) |
| 11 | *Decided.* **A Reviews screen per project**, grouped by the session that asked; every member who sees the runs sees it, the audience reviews (§7.3) |
| 12 | *Decided.* **Agents know their reviews' links.** `request_review` returns the review's link, so the agent can post it wherever its instructions say (a Slack channel, a tracker comment). Beyond the Reviews screen, the run's chat thread and one email, where people hear of a review is up to the workflow (§7.4) |
| 13 | *Decided.* **Approval steps hold** (§9): in a step that needs a person, the agent's `finish_session` requests a review "Ready to finish" instead of ending the step; the approver is written to the task's activity |

## 5. The agent's tool

`request_review`: "I finished a piece of work a person should approve or mark up before I
go on." It returns `Review #12 requested (<link>). End your turn now; the verdict arrives
as a new message.` The link opens the review in Flow; an agent whose instructions name a
place to tell people posts it there with the tools it already has. The tool list never
changes during a session.

Inputs:

- `title`: what is being reviewed ("Migration plan for billing").
- `summary` in Markdown: what was done, what the reviewer should look at, what the agent
  proposes to do next.
- `attachments`: Markdown, code or a diff (with a file name), an image or file from
  `/workspace` (uploaded as a run asset), or a page (§8).
- `follows`: the review this one continues, after *changes* (§8).
- Limits: a review at most 256 KiB; one open review per session (a second call while
  one is open is refused: "review #12 is still open"); at most 20 reviews per session per
  hour. Above them the tool refuses with a reason the agent can act on.

The context builder adds one short paragraph to a session that has the tool: who will
review, that the turn must end after requesting one, and that verdicts arrive as files.

## 6. Waiting and waking

### 6.1 Suspended at once

```
agent calls request_review ──▶ review open, people notified, link returned
        │
agent ends its turn
        │
   suspend the session (checkpoint, container deleted, step `suspended`)
        │
     verdict ──▶ restore the step's session ──ready──▶ delivered (§6.2)
```

- **No live wait** (decided 2026-12-05). A short live wait before suspending, so that a
  quick verdict skips the minutes a restore takes, was proposed and dropped: it holds a
  worker for every review, and most reviews take longer than a few minutes.
- **Automatic steps** (decided 2026-12-05). `Sessions::Suspension.supported?` gains: an
  automatic workflow step session with an open review. A step without `request_review`
  cannot open one, so it is never suspended this way. Everything else about suspend
  stays as built: same archive, same `suspended` step, same V2 wait, no Temporal change.
- **Interactive steps and sessions.** A review never suspends them: an interactive
  session is a person's working space, and putting it to sleep under them would surprise
  them. It keeps the worker as any interactive session does, until its 23-hour limit or
  its Suspend button. If it is suspended that way while a review is open, the verdict
  restores it as for an automatic step.
- **Who restores.** Flow restores on the verdict, with the session owner's credential,
  as the Restore button does today (`SessionService.restore_step`). A restore that fails
  leaves the review answered and fails the step with the restore's error.
- **The CLI cannot resume.** Restore then starts the CLI fresh, with the old
  conversation left as files (session-suspend-restore.md §5.3). The delivered message
  repeats the review's title and summary with the verdict, so a fresh agent can carry on.

### 6.2 Delivering a message into a session

One mechanism for reviews and for pages:

1. The text is written to a file in the session's container, never typed. Each feature
   has its own folder: reviews write `/workspace/.aixle/reviews/<review>.md`; pages
   write their message files.
2. When the agent's turn has ended (`TurnEndDetector`), a fixed short prompt is typed with
   `Sessions::PaneInput`, naming the file: `Aixle: <name> reviewed #12 (changes). Read
   /workspace/.aixle/reviews/12.md and continue.` No text from a person goes through
   tmux.
3. If the agent is mid-turn, the file waits and the prompt is typed at the next turn end.
4. If the session is suspended, it is restored first (§6.1) and the prompt is typed once
   it is `ready`.
5. One delivery at a time per session, in order, under the session's row lock. A wake
   that is already under way is not started twice.

### 6.3 Checks that stand aside

A session waiting on an open review is waiting on purpose:

- `TurnEnd` does not type its reminder (as it already skips `AuthPause.paused?`);
- `NoOutput` does not fail it.

Both resume once the review is answered, cancelled or expired.

### 6.4 Expiry

- Default 7 days, set per step from 1 hour to 30 days, and never past the step's
  suspend window (`Sessions::Suspension.window_end`, under the run's 40-day ceiling).
- An hourly sweep expires reviews past `expires_at`: the review becomes `expired`, and
  the agent is woken (§6.2) with "Review #12 expired without a verdict". What follows is
  the step's instructions' call: go on, request again, or end the step as failed. An
  agent with no such instruction is told by the context paragraph to fail the step with
  the reason.
- The audience is reminded one day before expiry.

## 7. Who reviews, and how

### 7.1 Audience

- **Default:** the run's person (`WorkflowRun#user`, whose credential the run uses), or
  the owner of a standalone interactive session.
- **Per step:** a project team ([project-teams.md](./project-teams.md)). Anyone in the
  team may review; the first verdict wins and the others see who gave it.
- The agent cannot name people. An injected agent must not be able to message anyone it
  likes in the company.
- **Not in page sessions.** A page agent takes its setup from a workflow step, but its
  messages come from page visitors, who could make it send the owner reviews whose
  verdicts every visitor would read; and with no run, it has no audience.
  `request_review` is left out of a page agent's session even when its step has it
  (interactive-pages.md §6.5).
- Project members who can see the run can read its reviews.

### 7.2 Only a person reviews

- **Allowed:** a signed-in member in Flow (web session, CSRF), and the person's own
  agent through their personal MCP.
- **Refused:** every tool of a Flow session (no session reviews); a page visitor.
  Visitors hold only a page password, and their chat and canvas messages are untrusted
  text, not a person's verdict (interactive-pages.md §6.5). The pages origin has no route
  to reviews.
- **The personal MCP reviews** (decided 2026-12-05). It gets `list_my_reviews`,
  `list_project_reviews` and `submit_review`, so a person can ask their own agent (Claude
  Code, Cursor, …) "what am I blocking?" and give verdicts through it.
  `list_my_reviews` lists the open reviews whose audience includes the person;
  `list_project_reviews(project_id)` lists every review of a project, as the Reviews
  screen does (§7.3), including those addressed to someone else: they can see who is
  holding a run up. `submit_review` still works only on reviews whose audience includes
  the person. Its token is the person's own, issued to them by OAuth, and never reaches
  a Flow session; the verdict is recorded as theirs, `via: mcp`. Loopback refuses this
  (`reply.not_a_person`); we accept it as the person's choice, as `approve_step_run`
  already is.

### 7.3 In Flow

- **Run page.** The step shows "Waiting for review by <audience> · #12 · 6 days left",
  the summary, the attachments and the verdict form inline.
- **Reviews screen** (decided 2026-12-05). One per project, at
  `/company/<slug>/projects/<id>/reviews`, in the project's navigation with the count of
  open reviews. It lists reviews grouped by the session that asked: each group shows the
  run, the step and the task, the open review with its verdict form, and the reviews it
  follows above it. Every project member who can see the runs sees it; only the
  audience gives a verdict, and a filter shows "waiting for me". Answered and expired
  reviews are in a second tab. A review with a page attached opens the page review screen
  (interactive-pages.md §6.9), which issues the page's signed URL; the list does not
  frame pages itself.

### 7.4 Notifications

- **Run thread.** When the run started from Slack or Teams (`shared_context.chat`), a
  message in its thread with the title and a link to the review. No buttons: a verdict
  needs the work in front of the reviewer, which is in Flow.
- **Email.** The audience gets one email with the title and the link. A reply by email
  gives no verdict: a sender address proves nothing.
- **Elsewhere** is the workflow's: its agent posts the review's link where its
  instructions say (decision 12). Flow sends no direct messages.

## 8. Verdicts and follow-ups

- **Verdict shape.** `approve` or `changes`, free text, and on a page attachment, notes:
  each `{anchor, text}`, where the anchor is an opaque string of at most 512 bytes that
  the page's comment mode defines (a DOM or canvas id). Flow stores and returns anchors;
  it never parses them. Other attachments take no notes in the first build: the text says
  where.
- **Follow-ups.** After *changes*, the agent revises and requests again with `follows`
  set; Flow shows the reviews as one thread.
- **Verdict size.** At most 64 KiB, 200 notes.
- **Review pages.** A review with a page attached. Its frame, the postMessage bridge, the
  origin check and the Submit button in Flow's own footer stay in interactive-pages.md
  §6.9; it submits through the same endpoint as every verdict.

## 9. Approval steps

With reviews, the approval gate can hold:

- In a step that is not allowed to run without a person (`allow_non_interactive: false`),
  the agent's `finish_session` does not end the step. It requests a review, "Ready to
  finish", with the agent's summary.
- The step finishes when a person approves it: the verdict, or **Finish session**.
  *Changes* goes back to the agent as any verdict does.
- The approver is recorded on the review, and the board task's activity says it in plain
  words: "Step "Deploy plan" approved by Dana Kim". A run without a board task shows it
  on the run page only.

Decided here on 2026-12-05. The company audit trail work found the gap and needs "who
approved a step"; until it is built, the task's activity is the record, and its rows can
be migrated into the audit trail later.

**Activity rows.** `BoardActivity` gains `review_requested`, `review_submitted` and
`step_approved` (actor: the person).

## 10. Data model

**`reviews`**: `company_id`, `project_id`, `workflow_run_id` (null for a standalone
session), `step_run_id`, `terminal_session_id`, `board_task_id` (null when the run has
none), `follows_review_id`, `state` (`open`, `answered`, `expired`, `cancelled`), `title`,
`audience_user_id` or `audience_team_id`, `expires_at`, timestamps. A cancelled run or
skipped step cancels its open reviews.

**`review_entries`**: `review_id`, `author` (`agent` or `person`), `user_id` for a
person, `via` (`web`, `mcp`), `body` (jsonb: the summary and attachments, or the
verdict), `created_at`. The verdict and who gave it live here.

## 11. Threats

| # | Threat | Answer |
|---|---|---|
| R1 | An agent approves its own work | No tool of a Flow session gives a verdict; verdicts need a web session or the person's own personal MCP token, which never enters a Flow session |
| R2 | An injected agent floods people | Audience fixed by the step; one open review per session; 20 per hour; size caps |
| R3 | Review content leaks the reader | Markdown rendered sanitized, no remote images or scripts (an image URL tells its host who read the review and when), links shown with their target |
| R4 | A page visitor gives a verdict | No route from the pages origin; visitor text never becomes a verdict |
| R5 | A visitor steers a page agent into requesting reviews | Page agents never get `request_review` (§7.1) |
| R6 | A verdict as prompt injection | The reviewer is an authorized member, recorded by name; the verdict arrives as a file the agent reads, not as typed text |

## 12. Prior art: Loopback

[Loopback](https://github.com/LoopBackTools/loopback) (MIT, read 2026-12-04, version
0.8.6) is an MCP server and web inbox for coding agents, deployed as one Cloudflare
Worker. Its agent tools are `ask_question`, `request_review`, `request_action`,
`send_update`, `update_ask`, `close_ask`, `search_asks` and `read_ask`. A call blocks
until the person answers, kept open by MCP progress every 25 seconds or run as an MCP
Task.

Taken from it: `request_review` and its intent; replies that say what to do next;
follow-ups that carry only what is still open; notes tied to what they are on; a fixed
tool list for the prompt cache; and above all the split between a person's credential
and an agent's, under which an agent can never answer.

Not taken: questions, actions and updates (§14); the blocking call (a waiting agent
holds its container, and our agent MCP is served by Rails, which must not hold a request
for minutes); Cloudflare as the host; its inbox UI (React outside Mantine). We do what it
cannot: suspend the waiting agent and wake it with the verdict.

## 13. Phasing

1. **Core.** `reviews` and `review_entries`; `request_review` with Markdown, code, diff
   and file attachments and `follows`; suspend for automatic steps; delivery (§6.2);
   checks that stand aside; expiry; the run page panel, the Reviews screen, the run
   thread message and the email; the personal MCP tools.
2. **Approval steps** (§9).
3. **Review pages**: a page as an attachment, notes from its comment mode
   (interactive-pages.md phase 4).

## 14. Rejected

- **Asks: an agent puts any question to a person** (questions with options in
  `AskUserQuestion`'s shape, requests for action, updates). Proposed 2026-12-04, dropped
  2026-12-05: an agent that may ask always finds a question, and each one moves a
  decision from the step's instructions to a person. Reviews keep people looking at
  results. A step that needs a fact from a person names it in its instructions or its
  inputs.
- **Slack and Teams buttons that answer.** Dropped with questions: a verdict needs the
  work in front of the reviewer.
- **A live wait before suspending** (§6.1).

## 15. Open questions

None at the moment.

## 16. Related

- [interactive-pages.md](./interactive-pages.md): review pages, message files, page
  visitors.
- [session-suspend-restore.md](./session-suspend-restore.md): suspend, restore, the
  run's wait.
- [tool-attachment.md](./tool-attachment.md): how a step gets its tools.
- [project-teams.md](./project-teams.md): teams as an audience.
