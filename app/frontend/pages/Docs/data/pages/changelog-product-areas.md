# Aixle Flow Product Snapshot — Changelog Taxonomy

> A user-facing map of Aixle Flow as it exists
> today, frozen as the changelog taxonomy: after a release, every user-visible
> change is tagged with one **product area** from the tables below, so each
> release reads as a change to a named part of the product — not as a list of
> tickets.
>
> **Snapshot date:** 2026-10-08 (the 1.0.0 baseline). Area names are verified against the product
> UI itself (sidebar labels, page titles, and on-screen control copy),
> not internal engineering names.

## What Aixle Flow is

Aixle Flow is the team layer on top of personal AI coding agents. A person puts
work on a board. An agent picks it up, does the work, and the team sees the
run, the output, and the cost — without anyone opening a terminal.

A **Company** is the workspace. Inside it, each **Project** has its columns and
tasks, shown on one or more boards. Move
a card into a column that is bound to a workflow, and the workflow starts. A
workflow is a sequence of steps; each step is one agent doing one job. Steps
can run in parallel, wait for each other, retry, or pause for a human. Every
run leaves a trail: status, log, artifacts, tokens, and cost.

Supported agent runtimes: Claude Code, Cursor CLI, Codex, Gemini CLI,
Antigravity CLI, Grok, Kiro CLI, GitHub Copilot CLI and OpenCode.

## Product areas (changelog taxonomy)

Use the names in **bold** in changelog entries. They match what people see in
the product — or, where no single sidebar label exists (sign-in, triggers),
they name a flow users would recognize.

### Workspace

| Area | What it covers |
| --- | --- |
| **Companies & projects** | Workspaces, switching between companies, creating and listing projects |
| **Sign-in & onboarding** | Login, invitations, first-run setup: role, language, connecting an agent |
| **Profile** | Personal agent credentials (connecting a runtime account), personal usage, personal access so Aixle can be used from an external agent |
| **Inbox** | The **Inbox** item at the top of the sidebar: one person's notifications from every workspace (runs, tasks, teams, logins, join requests), what still needs their action, and the switches for what they are notified about (**Profile → Notifications**) |

### Project — Work

| Area | What it covers |
| --- | --- |
| **Overview** | Project home: activity, task distribution, token and session-time usage, workflow run status |
| **Tasks** | Boards and the Column map, the Tasks list and saved views: columns, cards, subtasks, comments, attachments, gates, activity. Column → workflow binding (auto or manual). Board templates (Simple Kanban, Dev Team, Full SDLC) offered on an empty board |
| **Workflows** | Named processes made of steps: instructions, which agent runs, dependencies, on-failure behavior (fail / retry / skip), human approval, inputs/outputs. Publishing and duplicating |
| **Triggers & gates** | When a workflow starts (task enters column, manual run, schedule, Slack or Teams message, Slack button click, email to a trigger's address, incoming webhook, task tracker event, pull request review or comment) and what can pause a run: a gate waiting on CI (waiting / passed / failed / stale) or a step waiting on a person |
| **Sessions & Runs** | One list for both: workflow runs (step timeline, parallel waves, approve / retry / skip, cost) and the agent sessions inside them (status, live terminal and chat, log, tokens, artifacts, cost) |
| **Assets** | Files the team uploads and files agents produce; versioning and review |
| **Pages** | Pages agents publish on the pages domain: the page's screen, its password, versions, the chat answered by a page agent, live apps, and the list of pages that need a review |
| **Reviews** | Pages open for feedback, on the page's own screen: notes on places of a page, verdicts, the review gate on a task |

### Project — Resources

| Area | What it covers |
| --- | --- |
| **Agents** | Personas (who the agent is, how it talks, what rules it follows). The same persona can run on any supported runtime |
| **Wrappers** | Custom tools the team writes so agents can call services that have no connector |
| **Skills** | Reusable know-how installed from a catalog or written by hand |
| **Connectors** | External tool servers agents can call, from a catalog or added by hand |
| **Repositories** | Linked Git repos the agent can work in and push to |
| **Trackers** | Task trackers the project works with — GitHub Projects, GitLab issues, Azure Boards, Jira, Linear, YouTrack — primary or read-only, mapped to board columns |
| **Integrations** | Connected accounts: GitHub, GitLab, Bitbucket, Azure DevOps, Jira, Linear, YouTrack, Slack, Microsoft Teams, Coder, Cloud access (AWS, Google Cloud, Azure), Google Workspace (people's own mail, calendar and meetings) |

### Project — Admin

| Area | What it covers |
| --- | --- |
| **Secrets & Variables** | Credentials and config values agents and connectors use |
| **Members** | Who is on the project and with what access (roles: Admin, Employee, Viewer) |
| **Teams** | Named groups of project members a card can be assigned to and a trigger can run as; each run goes to one member, picked by the team's strategy |
| **Analytics** | Spend, sessions, tokens, success — by project, agent, and source |
| **Settings** | Project name, language, workers, archive, delete |

### Build with AI

| Area | What it covers |
| --- | --- |
| **Aixle Builder** | Describe a process in plain language; the product creates workflows, steps, tools, and board setup. (Sidebar entry point is labeled "AI Builder" / "Build with AI"; the feature's pages are titled "Aixle Builder" — this taxonomy uses **Aixle Builder**) |

### Company library & monitoring

| Area | What it covers |
| --- | --- |
| **Templates** | Community and company templates: projects, workflows, boards and resources to install into a project, and publishing them |
| **Workflow Catalog** | Shared workflows the team could copy into a project, until company templates replaced it |
| **Company analytics** | Spend and activity across projects (admins) |
| **Company sessions** | Cross-project run visibility (admins) |
| **Company assets** | Workspace-level files (admins) |
| **Company members** | Who belongs to the company |
| **Company settings** | Company name, branding and workers; sign-in access, SSO connections, domain verification and directory sync; the Google Workspace client; billing (admins) |

### Partners

| Area | What it covers |
| --- | --- |
| **Partner agencies** | Partners who bring workspaces and work inside them, where we host: the agency console at `/agency/<slug>` (the dashboard of the agency's clients, its clients with proposals and requests, its staff and the clients and role each person has, the person's agency agent logins, the agency's own templates), **Settings → Partner** in a client workspace, and **Needs attention** across every workspace a person is in |

### Platform admin

| Area | What it covers |
| --- | --- |
| **Admin** | The superadmin area: the dashboard (the platform at a glance, and worker hours with the billable, trial, managed and not billed part of them, the expected revenue and managed cost at the list price, busy hours, peak workers, queue wait and session outcomes per company and period, with each company's creation date, account status, account type and billing method, filters on them and on the segment, and a breakdown of one company's queue) and the administration of companies (their segment, and marking one for deletion), users and the rest |

### Help

| Area | What it covers |
| --- | --- |
| **Docs** | The in-product documentation, linked as **Docs** from the public site header, the app footer and the **Library** group of the All Projects sidebar |
| **Feedback** | **Send feedback** in the user menu: a bug, a feature request or a support question sent to the team that runs the installation |

## How the pieces fit (for changelog writers)

Tasks (board) → card enters a bound column → Workflow starts → each Step is one
Agent session → results, status, and cost come back to the board and to
Sessions & Runs.

Agents do not work in a vacuum. A run can receive: the card (title,
description, comments, files, column purpose), workflow instructions, skills,
wrappers, connectors, repositories, and secrets.

## Changelog rules

1. One entry maps to **one product area** from the tables above. If a change
   spans two areas, split it or pick the one users notice first.
2. Write for a user who never opens a terminal. Say what they can do now, not
   how it was built.
3. Preferred shape: **Added / Changed / Fixed / Removed** × product area, e.g.
   `Added — Tasks: attach files directly to a card`.
4. Do not mention implementation. If the only change is internal and users
   cannot see it, it does not belong in the product changelog.
5. Repository-level changes that a *contributor* must know about — licensing,
   governance, community health files, contribution rules — stay in
   `CHANGELOG.md` untagged. They are not product areas, and forcing one on
   them would be a lie about where the change shows up.
6. Keep this snapshot as the baseline. When a release adds a new area (a new
   nav item or a new first-class object), update this snapshot in the same
   change as the changelog entry — and add the matching chapter to
   the [user guide outline](/docs/user-guide-outline).

## Area → guide chapter

Every area above is documented in one chapter of the
[user guide outline](/docs/user-guide-outline). Keep the two in step.

| Area | Chapter |
| --- | --- |
| Companies & projects | 20. The company workspace |
| Sign-in & onboarding | 2. Your first session |
| Profile | 2. Your first session |
| Inbox | 21. Inbox & notifications |
| Overview | 4. Overview |
| Tasks | 5. Tasks — the board |
| Workflows | 6. Workflows |
| Triggers & gates | 7. Triggers & gates |
| Sessions & Runs | 8. Sessions & Runs |
| Assets | 9. Assets |
| Pages, Reviews | 22. Pages & reviews |
| Partner agencies | 23. Partner agencies |
| Agents | 10. Agents |
| Wrappers | 11. Wrappers |
| Skills | 12. Skills |
| Connectors | 13. Connectors |
| Repositories, Trackers, Integrations | 14. Repositories & Integrations |
| Aixle Builder | 15. AI Builder |
| Members, Teams | 16. Team |
| Secrets & Variables | 17. Secrets & Variables |
| Analytics | 18. Analytics |
| Settings | 19. Settings |
| Templates, Company templates, Workflow Catalog, Company analytics / sessions / assets / members / settings | 20. The company workspace |
| Docs | Not a chapter — the operator portal at `/docs` is a separate document set |

## Out of scope

Internals, APIs, ops, and anything not visible in the product.
