# Sessions & Runs

One sidebar item, one list. A **run** is one execution of a workflow; a
**session** is one agent working. A run is made of the workflow's sessions, and
a session can also stand on its own, with no workflow behind it.

## The list

Three tabs:

- **All** — everything, and both create actions: **New Session** and
  **Run workflow**.
- **Standalone** — sessions started by hand. Only **New Session** here.
- **Workflow runs** — runs. Only **Run workflow** here.

Filter by agent, status, type, workflow, board task, the person who started
it, or the days it started on, or search by name. Click the **Tokens**, **Cost**,
**Duration** or **Started** header to sort by that column — most expensive or
longest first; click again to flip it. A run sorts by what its sessions add
up to.
A session from a workflow links back to the run it belongs to; a standalone
session has nothing to expand. A run that a
[team](/docs/project-teams) handed out names both:
*Planner → Anna*. A run started for a board task names the task — *#12 Fix
the login redirect* — and links to it, here and in the run's header.

A run that went on past a failed step — one whose **On Failure** is *Skip* —
still ends **Completed**, and its row carries a warning chip beside the status:
*⚠ 1*. Hover it to see which steps failed and were skipped. A step someone
skipped by hand, or one its skip policy left out, is not counted.

Sessions someone kept private show as locked. You can see that they exist and
what they cost; you cannot read them.

## Starting a session by hand

**New Session** asks for a name and an agent runtime — the Start control stays
disabled until you pick one you actually have a credential for — and drops you
straight into the session it creates. Finished a session and want another like
it? A finished session offers to start a fresh one from the same setup.

## Suspending and restoring a session

An interactive session you started by hand, an Aixle Builder session included,
can be **suspended** instead of finished. Its container stops, and what it was
working on is kept for 30 days:

- the files under `/workspace`, apart from the repositories, the assets the
  session was given, and rebuildable folders such as `node_modules`;
- each repository's branch, its commits that were not pushed, its uncommitted
  changes and its untracked files;
- the agent's conversation.

A session is suspended in two ways:

- **Suspend** next to **Finish session**, when you want to come back to it
  later. An admin or owner of the company can suspend a colleague's session too,
  on the run's or the session's page and on **Workers**, for example to free a
  slot held for someone who is away;
- **the 23-hour limit** an interactive session runs for, which used to finish it.
  An hour before the limit the session warns you.

You get an email when a session of yours is suspended, naming whoever did it if it
was not you, and again three days before its 30
days are up. A suspended session holds no slot and costs nothing while it waits.
Only the person it belongs to can restore it.

**Restore**, on the session page or on its row in the list, starts a new session
with the same agent, model and resources. It puts the files and the
repositories' work back, and the agent picks up the same conversation. The new
session's page says what it continues and anything that could not be put back.
A resource that has been archived since is left out. Work the agent could not
reapply is left in `/workspace/.aixle-restore`.

**What is not kept:** running processes (a dev server, a watcher), and anything
outside `/workspace` — packages installed globally, caches, `/tmp`. The agent is
told so and installs what it needs again.

After 30 days the saved files are deleted and the session is finished. Anything
the agent had put in `outputs` becomes an asset of the session, as when a session
finishes.

**An interactive workflow step** is suspended the same way, and its run waits for
it: the next steps do not start. The run page shows the step as *Suspended* with the
days left, and whoever the step's session belongs to can **Restore** it there. The
restored session continues the same step, and when it finishes the run carries on.
A step can be suspended and restored more than once; its session page links each
session to the one before. **Skip** moves the run on without it. A suspended step
that is not restored in time fails, and the run goes on as the step's *On failure*
setting says. A run waits for a suspended step for at most as long as the run itself
may last, so a step suspended late in a long run has a shorter window.

## Watching a run

Open a run and you get one card per session, in run order, with the run's
status, id, and totals in the header.

- **Collapse all** and **Expand all**, above the cards, fold or open every session
  at once. Collapse them to find the one you need in a long run.
- A **running session shows live**, embedded in the page: as its
  [chat](#sessions-that-run-as-a-chat) if it runs as one, otherwise as its terminal.
  Before the container is ready it reads *Session starting…*, then *Connecting to
  terminal…*, then you are watching the agent work. When the session ends it
  reads *Session finishing…* until the run moves on. Someone else's session
  reads *Live view is private* when its owner has turned off *Show my active
  sessions* in their profile.
- A **parallel run shows every active session at once**, each with its own
  console and its own action bar.
- **Only the person who started a session can type into it.** Everyone else it
  is shared with — colleagues on the project, and every session of a run
  someone else started — watches a read-only terminal, and the editor is not
  offered to them: the container holds its owner's agent login and repository
  access.
- Expand a session card for its prompt, its steps, and the note it left
  behind. A failed session shows its error there, and the header names
  *where* the run stopped rather than when it started.

## Sessions that run as a chat

A session's agent runs one of two ways, picked when the session starts:

- **Chat**: Aixle drives the agent CLI over its own protocol (ACP, or for Claude
  Code and Codex the one their vendor offers) instead of through the screen the
  CLI draws in a terminal, and the session page shows the conversation: what was
  asked, what the agent answered, and the steps it took on the way — commands,
  files read and changed (with the change), searches, tool calls, its plan.
  Everything the agent asks permission for is granted, as it is in the terminal,
  where the CLIs run with their skip-permission flags.
- **Terminal**: the CLI runs its own screen, and the session page shows that
  terminal.

A session shows the way it runs, from start to end (**Interface** in its header
says which), and a restored session runs as the one it continues. **Session
interface** on your profile picks the way, unless the session or its workflow
step says otherwise. Until you pick one, people who gave Engineering or QA as
their area at sign-up get the terminal, everyone else the chat. **Interface** on
the new-session form starts on your profile's choice. On a workflow step,
**Interface** set to **Chat** or **Terminal**
runs the step's sessions that way whoever runs the workflow; **Profile setting**
leaves it to the person the run belongs to. A session on a runner that runs the
CLI on its own machine always runs in the terminal.

In a chat:

- Once the agent moves on, the steps it took fold under what they came to. The
  stretch it is working on stays open, so you see it move.
- A grey note says what nobody wrote in the chat: that the turn was stopped, that
  the earlier conversation was summarized, an error from the model, or what Aixle
  itself told the agent (a page visitor's message, a reminder that an automatic
  session is not finished, a renewed sign-in).
- **While the session runs, its owner can write to the agent** from the box under
  the chat, and **Stop** interrupts the agent's turn. A message goes in while the
  agent waits for one; while it works, the chat says so and keeps what you wrote.
  Everyone else reads the chat without the box.
- **A `/` at the start of the box lists the CLI's commands**, as the CLI itself
  lists them (its own, such as `/compact`, and for most CLIs its skills too), with
  what each does. Type to narrow the list; the arrows move through it, **Enter**
  or **Tab** takes a command and **Esc** closes the list. The CLI runs the command
  sent, and what it answers is in the chat, where the command stands out in your
  message. A command that works only on the CLI's own screen, such as one that
  opens a menu, may not work there.

## Steering a run

| Action | When |
| --- | --- |
| **Finish session** | A session is waiting for a person, because **Auto-run available** is off on it, and its work is done. The run goes on to the next sessions |
| **Retry session** | The run has ended and a session in it failed |
| **Skip** | A suspended session is no longer needed, and the run should go on without it. You are asked for a reason, which stays on the record |
| **Cancel run** | The whole run should stop. Offered only while it is still active |

If a run stopped because the workspace hit a usage limit, the run says so in a
banner and offers to run it again once there is room.

## What a run leaves behind

The **Assets** tab of a run lists the files the agents produced, with download
and **promote** controls — promoting lifts a file out of the run and into the
project's [Assets](/docs/assets), where the rest of the team can find it.

Once a run has ended, anyone who can edit the project can **Delete** a file
there. The file is gone for everyone, and that cannot be undone; a copy already
promoted to Assets stays, and so does the session log.

A finished session with files waiting for review shows an **Outputs** panel on
its page, with **Review outputs**: tick what to keep and **Save selected**, or
**Dismiss all** if the session produced nothing worth keeping.

Every run keeps its status, log, artifacts, tokens, and cost — including the
runs that failed. That record is what [Analytics](/docs/analytics) counts.
