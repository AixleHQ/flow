# User Guide

> info Using Flow rather than installing it? Start with
> [What Flow is](/docs/using-flow). This section describes how Flow works
> underneath — containers, DAGs, credentials — for the people who run it.

Aixle Flow turns AI coding agents into a team workflow. Every run, whatever
started it, takes the same path:

```
 card enters a column · schedule · Slack/Teams · email · webhook · tracker
                               │ event
                               ▼
      trigger, or Run ── gates may hold it ──► workflow run ──► steps (a DAG)
                                                                     │
                                                                     ▼ one per step
  container ◄── session queue ◄── agent session: persona × runtime × credential
      │
      └──► status, files and cost go back to the source — card, tracker issue,
           chat or email thread — and into Assets, Sessions & Runs and Analytics
```

Read in any order:

- **[Board](/docs/board)** — projects, columns, cards, and column → workflow bindings.
- **[Workflows](/docs/workflows)** — DAG steps, retries, approval gates, parallel runs.
- **Token-efficient workflows** (`docs/user-guide/token-efficient-workflows.md` in the repository) — proportional spec-first delivery, focused context and measuring cost per accepted task.
- **[Triggers and gates](/docs/triggers-and-gates)** — every way a run starts, who it runs as, and the CI gates that hold one back.
- **[Email triggers](/docs/email-triggers)** — a workflow started by an email to the trigger's own address, and the agent replying in the thread.
- **[Pages and reviews](/docs/pages)** — pages agents publish behind a password, their chat and page agent, and reviews with notes on places of a page.
- **[Partner agencies](/docs/partner-agencies)** — partners who bring workspaces and work inside them: the agency console, who works in which client, agency agent logins, Settings → Partner, and Needs attention across workspaces.
- **[Prompt guide](/docs/prompt-guide)** — writing session instructions an agent can run.
- **[Agents](/docs/agents)** — personas, the container, and how session context is built.
- **[Runtimes](/docs/runtimes)** — the nine LLM CLIs (Claude Code, Cursor CLI, Codex, Gemini CLI, Antigravity CLI, Grok, Kiro CLI, Copilot CLI, OpenCode), their images, credentials, and cost tracking.
- **[Connecting an agent](/docs/connecting-agents)** — signing in to each agent, step by step, and what to do when you are stuck.
- **[Tools](/docs/tools)** — platform and custom tools, where a tool runs, the built-in board tools, and resource resolution.
- **[MCP servers](/docs/mcp)** — transports, the internal `aixle-tools` server, Config Items credentials, and the personal token that turns Aixle itself into an MCP server.
- **[Integrations](/docs/integrations)** — GitHub, GitLab, Bitbucket, Azure DevOps, Jira, Linear, YouTrack, Slack, Microsoft Teams, Coder, [Cloud access (OIDC)](/docs/cloud-access) for AWS, Google Cloud and Azure, [Google Workspace](/docs/google-workspace) for people's own mail, calendar and meetings, the trackers they provide, and webhooks.
- **[Session queues](/docs/session-queues)** — why a session waits before its container starts, and the limits behind it.
- **[Inbox & notifications](/docs/notifications)** — the Inbox, what you are notified about, muted projects and how long items stay.
- **[Configuration](/docs/configuration)** — env vars, OAuth, agent credentials, and other knobs.
- **[Configuring sign-in methods](/docs/configuring-sso)** — Google, Microsoft Entra and per-company OpenID Connect on your installation.

If you've just installed Aixle Flow and want to see something move, see the [Quick start](/docs/quick-start) page first.

## Mental model

**Three levels.** A **Company** is the workspace: members and their roles, how
people sign in, capacity and billing, company templates, company-wide
assets, and the chat apps one install serves to every project (Slack,
Microsoft Teams). A **Project** owns everything a run uses — one board, its
workflows and their triggers, agents, tools, skills, MCP servers,
repositories, trackers, secrets — and none of it crosses into another
project. A person's **Profile** holds what is theirs: the agent credentials
they connected, and their usage.

**Triggers start runs.** A workflow declares how it launches. A card entering a
bound column is one way. The others are **Run** on a task or a workflow (or an
agent calling the MCP tools), a cron schedule, a Slack or Teams message, an
email to the trigger's address, an inbound webhook, an event in a connected tracker (Jira, Linear, YouTrack,
Azure Boards, GitHub Projects or GitLab issues), a review or comment on a pull
request, and a run that stopped on its owner's agent quota. A run that does not start from a card is about
no card, an existing one, or a card it creates. **Gates defer runs:** a card waiting on CI — a
GitHub check or Actions workflow, a GitLab pipeline, an Azure build or PR
policies, or Bitbucket pull request statuses — does not set
off its column's workflow until the check reports or goes stale.

**A workflow is a DAG of steps.** Each step is one **Agent** session — a
persona on one of the nine runtimes — in its own isolated container.
Sub-steps are a checklist inside that session, not sessions of their own. Steps
run in parallel where nothing connects them, wait for the steps they depend on,
retry or skip on failure, or pause until a person approves them.

**A session runs on a person's credential.** A run belongs to someone. A
card's run belongs to its assignee when they have a connected agent, else to
whoever moved the card or pressed **Run** on it; a workflow started by hand
belongs to whoever pressed **Run**; any other trigger runs as its creator, or
whoever it was pointed at, because nobody is at the keyboard when it fires. A
card assigned to a [team](/docs/project-teams), or a trigger that runs as one, hands each run to
one member whose agent can take it. Each step uses that person's
credential for its runtime, and acts as that person: the agent's board
comments, attachments, moves and gates, and its tracker uploads, are recorded
under their name. Before its container starts, a session can wait in the
**session queue** until the project and the installation have a free slot.

**Results go back where the run came from.** A card shows the run's status,
comments and files. A chat thread gets a status card that follows the run; a
tracker issue gets a comment if the run fails; an email thread gets the agent's
reply, and the sender a short note if the run fails. Deliverables are kept in
Assets; the full log, tokens and cost in Sessions & Runs and Analytics.
