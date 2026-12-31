# Changelog

All notable changes to Aixle Flow are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project follows [Semantic Versioning](https://semver.org/) from 1.0.0 —
what each kind of bump promises, and how a release is cut, is in
[docs/operations/releasing.md](docs/operations/releasing.md). Entries a *user*
sees in the product carry a product area from
[docs/product/changelog-product-areas.md](docs/product/changelog-product-areas.md)
as their prefix; repository-level entries a *contributor* needs — licensing,
governance, community health — carry none.

## [Unreleased]

## [3.0.0] - 2026-12-31

### Added

- **Sessions & Runs**: a company admin or owner can suspend a colleague's interactive session, on its page, its run's page or **Workers**. The worker goes back to the queue, the work is kept, and the session's person gets a message naming who suspended it; only they can restore it.
- **Companies & projects**: the **Workers** page names the person each running and waiting session belongs to, also for a project you cannot open, so you know whom to ask. Suspend your own interactive sessions there too.
- **Inbox**: company admins and owners are told when sessions have waited 15 minutes for a worker while an interactive session holds one. The item says how many wait and whose sessions hold the workers, and closes by itself once the queue moves on. **Workers** also shows when a session's person was last active in its terminal.
- **Workflows**: a step with the `session_list` tool can read all of its project's sessions for a period, for example for a usage report. It takes `created_from` / `created_until` and a sort, and pages with `offset`, `total` and `has_more`; before, it saw only the newest 100.
- **Company analytics**: on flow.aixle.com, **Waiting for workers** shows how long sessions waited because every worker of the company was busy, by day, hour of the day and project, so you can tell whether you need more workers. It appears only when a session in the period waited 5 minutes or more.
- **Sessions & Runs**: on Kubernetes, agent and tool containers can run with a root user that has no rights on the node. For operators: set `K8S_AGENT_USER_NAMESPACES=true`; it needs Kubernetes 1.33 and nodes with Linux 6.3 and containerd 2.0 or newer.
- **Admin**: on the dashboard, **Compare with** sets what every change is measured against: the period before, the same weekday of the previous week, or as many days from a start day you choose. The choice stays in the page's URL. An agency's dashboard has it too.

### Changed

- **Sessions & Runs**: a session's IDE runs on VS Code 1.151 from code-server, which carries the security fixes OpenVSCode Server never released. The editor looks slightly different and works as before. For operators: an open IDE takes about 150 MB more memory in the agent container.
- **Sessions & Runs**: the `list_sessions` and `session_list` tools list and count the sessions their owners keep private, as the Sessions & Runs list does, so their totals match it. Such a row has `viewable` false and no error text; its prompt and log stay closed.
- **Agents**: signing in to Antigravity uses Google's new sign-in, where you also choose the plan or a Google Cloud project. Existing connections keep working. For operators: set `ANTIGRAVITY_UNIFIED_OAUTH_CLIENT_ID` and `ANTIGRAVITY_UNIFIED_OAUTH_CLIENT_SECRET` to have Flow renew the new logins; the old pair stays for logins made before this release.
- **Sessions & Runs**: agent CLIs raised to Claude Code 2.1.358, Codex 0.180.0, Cursor 2026.12.23, Grok 1.0.116, Kiro CLI 3.14.0, Copilot CLI 1.0.129, Antigravity CLI 1.6.4 and OpenCode 2.6.7.
- **Sessions & Runs**: a session with no model chosen now runs the vendor's newer default: Claude 5.6 in Claude Code and `gpt-6.3-astra` in Codex. To keep the previous one, choose the model on the step or the agent.
- **Sessions & Runs**: Claude Code may run up to 64 subagents at once instead of 20, or 32 in a container with 4 GB of memory or less.
- **Sessions & Runs**: Copilot CLI can search code on GitHub with the connected account, beyond the session's own repositories, and Grok also follows a repository's `.cursor/rules/*.mdc`.

### Fixed

- The Compose stack runs Traefik 3.8.3, Temporal 1.11.0 and Temporal UI 2.61.0. The new Traefik fixes a way to exhaust its memory through the compression used on a session's IDE route. Run `docker compose up -d` to replace the containers.
- **Profile**: **Sign out everywhere else** works when only an Aixle app, such as Aixle Work, is signed in besides this browser. The Sessions block counts signed-in apps too, and the confirmation says that MCP clients and the personal MCP token are cut off as well.
- **Profile**: an operator impersonating someone can no longer press **Sign out everywhere else** for them, which also cut off their apps, MCP clients and personal MCP token. **Sign out everywhere** in the admin panel still does it, and is recorded.
- **Sessions & Runs**: a running OpenCode session takes a renewed or replaced sign-in. Before, it kept the old token and stopped when that one expired.
- **Sessions & Runs**: Flow recognizes more usage-limit, sign-in and confirmation messages of the agent CLIs, so a session stopped by one says why sooner.
- **Sessions & Runs**: an Antigravity session on Gemini Helium, Hydrogen, Carbon or Neon shows its cost. Before, it showed $0, also on the free plan's default model.
- **Sessions & Runs**: **Finish session** on a run's page works for a company admin who did not start the run. It was offered to them and failed.
- **Partner agencies**: an agency's people no longer reach a client's Billing page, whatever their role there. Its tab is hidden from them, and the banner about a trial, an unpaid invoice or an ended AWS Marketplace subscription still says where the workspace stands but offers them no way to pay.
- **Sessions & Runs**: a large output file no longer holds up a company's queue. The container now uploads each output to storage itself, up to 1 GB a file; an output that could not be kept is named, with the reason, in the session's `log-collection-report.txt`. A collection cut short three times ends the session as failed instead of repeating.
- **Triggers & gates**: someone who clicks a Slack button meant for a certain Aixle user, and has not linked their Slack account, is now offered the link. They used to be told that the button isn't connected to a workflow. Someone the trigger's conditions leave out is told that the button is for other people.
- **Reviews**: a verdict on an older version of a page no longer closes the review without a warning. When a newer version is out, Flow, the page itself and the MCP tools say so, and the reviewer opens it or confirms the verdict for the version they reviewed. An accepted visitor's verdict keeps the version the visitor saw. Over MCP, `submit_review` and `review_complete` take `confirm_older_version`, and a verdict has to name `page_version` once the page has a newer version than the review opened on.
- **Pages**: typing in the **Show** list always replaces the shown name. After Escape and another click, the text used to join it ("Pagesheet"), so no document was found.
- **Workflows**: the builder opens a session that runs after one with an output given only by a name pattern, as agents can set over MCP. It used to crash.
- **Workflows**: saving in the builder keeps an output's minimum size and required sections, which can be set only over MCP. It used to drop them.
- **Wrappers**: a custom tool whose files cannot be written into its container says why, and what the image needs. On Kubernetes, an image that does not run as root has to own `/workspace`.
- **Wrappers**: on Kubernetes, a custom tool waits for the cluster to find room for its container. It used to fail when a node took longer than a minute to appear.
- **Sessions & Runs**: on Kubernetes, a session no longer fails to start because one file write into its container got no answer: the write is sent again.
- A page no longer reloads by itself when a content blocker refuses the analytics script.
- **Admin**: the dashboard compares today, and a week or month that includes it, with the same hours of the other day. Before, a few hours of today were set against a whole day and read as a fall. A day still under way says how many of its hours are measured.

### Removed

- **Agents**: Gemini CLI is no longer an agent you can connect or choose. Past sessions keep its name, logo, logs and cost. A step set to it now runs on the runtime order of the person the run belongs to, a suspended Gemini session goes on with another agent, and saved Gemini API keys are deleted. For Google's models, connect Antigravity CLI. The API and the MCP tools refuse `gemini_cli`, and a company template with a step set to it has to be published again. For operators: `AGENT_IMAGE_GEMINI_CLI` and `RUNNER_AGENT_IMAGE_GEMINI_CLI` do nothing any more, and the `flow-gemini-cli` image is not published.

## [2.5.0] - 2026-12-27

### Added

- **Company members**: the Members page shows the projects each person is on and their teams in them. It names only projects you can open yourself.
- **Pages**: a page's agent can move the page's own task to another column, and that column's workflow starts, when its setup step has `board_move_task`. This applies to existing pages too: if a page's setup step already has the tool, anyone who can write in its chat can now ask for a move.
- **Pages**: a workflow step can show its page to everyone in the company: ask for it in the step's instructions, and the agent passes `shared_with_company` to `page_create` or `page_publish`. A page's own agent cannot change it.
- **Sessions & Runs**: a deployment can serve each session's terminal, IDE and files on an address of its own, apart from Flow and from other sessions. For operators: set `SESSIONS_DOMAIN` to a separately registered domain with a wildcard DNS record and certificate. Unset, nothing changes. Reload open session pages after switching; the IDE then needs Chrome or Edge 114, Firefox 141 or Safari 26.2.
- **Workflows**: a workflow has a **Runs** tab that lists its own runs, so you no longer look for them in the project's whole list. Filter them by status, sort by cost or duration, and open one from there.
- **Teams**: the project owner or a company admin can pause a member of a team, so new runs go to the others while the member stays in the team. Nobody is notified; the member shows as **Paused** on the Teams page. Over the personal MCP server, `update_project_team` takes `paused_member_ids`.
- **Tasks**: a board card has a ⋯ menu that moves it to the top or bottom of its column, or to another column by name.
- **Sessions & Runs**: **Collapse all** and **Expand all** on a run's page fold or open every session card at once.

### Changed

- **Tasks**: when an agent moves a task into a column and its automatic workflow does not start, `board_move_task` now says why, as `board_create_task` does.
- **Integrations**: where the deployment checks who connects a GitHub installation, the connection covers the repositories that person can push to, no longer the ones they can only read. Someone with read access alone cannot connect it. Connecting an installation again adds repositories to a working connection and never takes any away; to narrow it, remove it and connect again.
- Sentry receives less from the Rails app and the Temporal worker: no Rails log lines, no values written into SQL statements, no query strings, and `[token]` in place of a path segment that works as a credential (sign-in, reset, invitation, share and chat account links, webhook addresses). For operators: Sentry Logs keep one entry per web request, so a search or alert built there on Rails log lines has to move to the application logs.
- **Wrappers**: a custom tool receives only the arguments its input schema declares, plus `repository_id` and `BRANCH`. In a command with a here-document, `$(…)` or backticks, a `{{placeholder}}` takes only a plain word: quote the parameter's variable there instead (`"$RANGE"`).
- **Sign-in & onboarding**: Getting started and the product tour are on for every company. New members land on Getting started after onboarding, and **Start product tour** is in everyone's user menu. An existing member who has no project yet lands there too, until they finish or turn down their tour; one who has a project counts as having finished it. For operators: a migration sorts existing members, and `FEATURE_PRODUCT_TOUR` no longer does anything and can be removed.
- **Sessions & Runs**: the IDE in a session opens faster, because its files now reach the browser compressed: about 4 MB instead of 14. For operators: `K8S_READY_INTERVAL` is 0.25 seconds by default, so a session's start is noticed sooner.

### Fixed

- **Wrappers**: a custom tool whose input schema MCP clients refuse can no longer be saved, and one saved earlier is left out of sessions. The schema needs `type: object` at its root and an object for each parameter under `properties`; one tool without them could cost an agent every Flow tool in its session, `finish_session` included.
- **Workflows**: a run that finishes while it is being cancelled keeps the outcome it reached first. A late cancel used to overwrite a completed run, record "cancelled" on its task and tell its owner both that it finished and that it was cancelled.
- **Workflows**: `skip_step_run` over the personal MCP server skips the step the run is on. It used to skip the run's last step while an earlier one was running. It takes an optional `step_run_id`, needed when several steps run side by side.
- **Workflows**: retrying a run that is still going is refused with that reason. `retry_step_run` over the personal MCP server starts a new run once the run has failed.
- **Pages**: a page version with more than 20 documents shows all of them, in the **Show** list and in the agent's `page_publish` answer. The ones past the 20th by name used to be left out without a word, so a review could miss them. In Flow, type in the list to find a document.
- **Workflows**: skipping a step that has already ended is refused, and says so, instead of overwriting the step's result. A step whose run was cancelled while it was finishing stays cancelled.
- **Workflows**: skipping a running step stops its session. The agent used to keep working, and spending credits, for up to a day after its step was skipped.
- **Workflows**: a run whose execution breaks before its first step ends as failed. It used to stay pending forever.
- **Workflows**: a step whose session could not be launched ends as failed and says why. It used to stay running, even after its run had finished.
- **Workflows**: a step skipped before the run reached it no longer fails the run when an input it requires is missing.
- **Profile**: a Claude Design connection that can no longer be renewed does not switch off the Claude Code login it was added to. Sessions and workflows used to stop with "Your Claude Code login has expired", minutes after a new sign-in too.
- **Admin**: the dashboard's billable hours and expected revenue no longer include hours from before a company added a card. They count only what Stripe took for that company.
- **Sessions & Runs**: a session no longer watches the files of its workspace. Nothing used those events, and once a large project had installed its packages the watcher could take more than 1 GB of the session's memory, so the session could be stopped for using too much. The browser IDE shows new files as before.
- **Admin**: the dashboard's billable hours now include the last usage of a subscription that ended, by card or through AWS Marketplace.
- **Admin**: the part of an hour before a company starts paying shows as trial on the dashboard, not as not billed.
- **Admin**: a company taken off **Managed by Aixle** in the middle of an hour is not billed for the part of that hour it was managed.
- **Triggers & gates**: for a sender whose domain has no DMARC record, an email trigger reads the signing domain from the whole DKIM identity. An address quoted inside that identity no longer counts as the signer.
- **Workflows**: going back in the browser to a workflow you have just saved shows it as you saved it. It used to show the version from before, and the next save was refused as if someone else had changed the workflow.
- **Sessions & Runs**: a long start time, such as "about 11 hours ago", no longer runs into the open icon beside it.
- **Profile**: when a switch for what agents may do as you cannot be saved, the message says why, such as a project you no longer have access to, instead of "Request failed (404)".
- **Sign-in & onboarding**: the email step of sign-in accepts at most 30 requests a minute from one address, so a list of emails can no longer be checked for their sign-in methods at speed.
- **Sign-in & onboarding**: rate limits on sign-in and on Flow's other endpoints count a request however its address is written.
- **Sign-in & onboarding**: a first sign-in creates an account only for an email address its provider proved, or one at a domain the Microsoft tenant owns.
- **Sign-in & onboarding**: in the product tour, the step "A company name" no longer leaves the Create task form dimmed and out of reach when its drawer opens slowly.
- **Sign-in & onboarding**: the product tour no longer gets stuck on "Your one-pager" when the card opens slowly: the step waits for the card and then highlights its **Assets** tab. The next step, "Open the picture", opens that tab by itself. **Continue product tour** pressed on the page where the tour was paused no longer leaves that page dimmed.
- **Sessions & Runs**: someone a session is shared with read-only can no longer open its terminal, IDE or upload on Kubernetes. Flow repairs the `terminal-auth` middleware of every session namespace within ten minutes of an update, without waiting for its next session.
- **Pages**: a page's content can no longer register a service worker.
- **Agents**: Flow no longer stores the Claude Code or Antigravity tokens a session's container reports, and renews those logins itself. If a container refreshes a Claude Code login without going through Flow, that login has to be connected again.
- **Triggers & gates**: an email whose DMARC check failed no longer counts as coming from an authenticated sender.
- **Company members**: when a member is removed or leaves, a project open only to the company's owners goes to another owner. While the company has no other owner, it stays with the person who left, with its triggers off and its runs cancelled.
- **Pages**: a page's live app no longer opens for a link or a connection from before its password changed or password access was switched off. Opened from Flow, it now lasts an hour, after which **Reload app** opens it again.
- **Integrations**: a GitHub App connection covers only the repositories the person who linked it can reach on GitHub, where the deployment checks who connects an installation (`GITHUB_APP_VERIFY_INSTALLATION_OWNER`). Such a connection cannot use GitHub Projects; connections made before are unchanged.
- **Triggers & gates**: an email that names an existing thread joins it only when its sender wrote in that thread or was written to in it.
- **Reviews**: a page's review is closed from its chat only on a message a person typed after the review opened.
- **Pages**: wrong page passwords are counted per IPv6 /64.
- **Templates**: publishing a template that names another project's tool, MCP server or file no longer shows that resource's name.
- **Company settings**: the notice after saving a project's workers no longer shows the real name of a project hidden from you.
- **Sessions & Runs**: a session's terminal, IDE, file panel and read-only view can no longer register a service worker in the viewer's browser.
- **Sessions & Runs**: pasting an image into the terminal and detecting a finished agent login work when sessions are served from another host than Flow.
- **Partner agencies**: on the agency's dashboard, a client's p95 wait and its breakdown now follow the days the company was the agency's client, as the companies table does. The first and last of those days open into their hours in every time zone.
- **Integrations**: several changes made at once in a tracker workspace connected to more than one project no longer get lost. Their webhooks could block each other and fail before the change was recorded.
- **Companies & projects**: the project switcher at the top of the sidebar lists your projects on **Workers** and on a template's install page. It used to be empty there.
- **Companies & projects**: an admin's sidebar keeps **Analytics**, **Sessions & Runs** and **Assets** on **Community templates**, the Inbox and the profile. They used to disappear there, and a viewer was offered **New project**.
- **Sessions & Runs**: an interactive session opens about 6 seconds sooner on every agent except Claude Code, which never had the delay. The launch waited for a prompt that the other agents' shells do not show.

### Removed

- **Workflows**: the `approve_step_run` personal MCP tool and the `approve_step` run endpoint are removed. They marked a step done while its session kept running, before its outputs were collected. End the step's session instead: **Finish session** on the run page, or `stop_session` over MCP.
- **Profile**: the **Claude Design** connection of Claude Code is gone, because Anthropic closed standalone Claude Design. The migration deletes the stored Design tokens; the Claude Code login stays as it is.
- For operators: the plaintext columns that held GitLab webhook secrets, connector header and env values, and session keys are dropped, and `bin/rails maintenance:purge_plaintext_mcp_secrets` with them: the migration encrypts whatever plaintext is left first. A rolling upgrade has to finish rolling out the previous release first: its older pods still read those columns. Once this release has migrated the database, it cannot be rolled back to an earlier one.

## [2.4.0] - 2026-12-23

### Added

- **Triggers & gates**: an email trigger's address can start with a name you choose, such as `deck-review-k7f3q9m2xa@in.flow.aixle.com`. Ten random characters still follow it, so nobody can guess the address. Set **Address name** when you add the trigger, or in **Change address** on an existing one; personal MCP clients pass `address_name` in `email`. Without a name the address is random, as before.
- **Pages**: choose the day a page expires, or that it never does, when you make it and at any time later. The date is in **New page** and in **Page settings**, where it replaces **Renew**; agents set it with `expires_at` on `page_create`, `create_page` and `update_page`. A page made without one still expires after `PAGES_EXPIRY_DAYS` (30 days).
- **Tasks**: several archived tasks can be unarchived at once: show **Archived** on the board, select them in **Bulk** and press **Unarchive**.
- **Pages**: a page can open in Flow only, for people signed in who can open its project: turn **Open with a password** off in the page's settings. Its password and every link with it stop working, and its address offers **Open in Flow** instead. Personal MCP clients set it with `password_access` on `update_page`.
- **Reviews**: ask about a place while you review: **Question** goes to the page's agent at once, its answer comes under your question, and **Make it a change** turns it into a note. Places with comments are marked on the page. When a page's chat is off, Flow asks before it turns it on.
- **Pages**: **Send now** on a comment sends it to the page agent alone, to ask about one place while the other comments wait. The page's chat in Flow also says what the agent is doing (starting, working, asleep), as the page itself does.
- **Sign-in & onboarding**: a guide to connecting each agent, step by step, for people new to a terminal: **Connecting an agent** in the docs. The login terminal links to the section for its agent, during onboarding and in **Profile**.

### Changed

- **Sign-in & onboarding**: connecting Claude Code opens its terminal on the choice of account, during onboarding and in **Profile**. It used to ask for a color theme first.
- **Triggers & gates**: `email_reply` sends formatted email. The agent's Markdown arrives with its headings, lists, tables and links, where it used to arrive as typed; a long URL can now sit behind a link's title. Mail programs that show plain text still get the Markdown.
- **Pages**: every project has pages, with nothing to turn on: **Allow pages in this project** is gone from project settings, and so is the **Turn on** item of a template's setup checklist. An installation still needs a pages domain. Pages of projects that had the switch off are now **Disabled**; turn one back on in its settings.
- **Reviews**: a review happens on the page itself, in Flow and on the page's own address: comment, ask, then **Finish review** sends your notes and verdict together. The **Reviews** section is gone; **Pages** has **Needs review** and **Reviewed** tabs, and old review links open the page. Notes you had not submitted before the upgrade are not carried over.
- **Pages**: messages, answers, reviews and versions of a page are in one **Discussion**. A new version no longer replaces the page while you have notes you have not sent: it offers **Show version 3** or **Stay on 2**.
- **Company settings**: a self-hosted installation has no worker limits: sessions start when they are asked for instead of four at a time per project. Company settings no longer show **Workers**, and project settings no longer show **Reserved workers**. `SESSION_PROJECT_CONCURRENCY_DEFAULT` still caps every project when an operator sets it.
- `DEPLOYMENT_MODE` left unset now means `self_hosted` rather than `saas`. A hosted installation must set `DEPLOYMENT_MODE=saas`; one that sets `STRIPE_SECRET_KEY` without it refuses to boot.
- Local setup: `make setup` no longer prints every SQL statement while it seeds the database, and it ends with where to sign in.
- TRADEMARK.md no longer names the project's former codename.
- `/api/v1` and the web app's other JSON requests answer an error with `code`, `message` and, when it carries data, `details`, instead of `error` or `errors`. "Errors" in the API reference lists the codes.
- **Integrations**: the secret of a GitLab webhook that Flow registers on a repository is now stored encrypted, like the other integration credentials. Existing hooks keep working; the plaintext copy of their secrets stays for this release, so that a rolling upgrade loses no delivery, and the next release removes it.
- **Sessions & Runs**: the key a session's agent uses to reach Flow's own tools is no longer stored in the database. It is worked out when needed, and the stored copies are cleared on upgrade.

### Fixed

- **Pages**: on a phone, a page with no chat and no review fills the screen, where the lower third used to stay empty. An iPhone no longer zooms in when you tap a field.
- **Pages**: the **Review** tab on a page's screen no longer shows "(0)" while a review is open: the number counted responses, not reviews.
- **Pages**: a page's own chat shows at once that a message waits for the agent and that the agent has finished. It used to keep saying "The agent is working…" for a while after the reply.
- **Connectors**: the Playwright browser in agent images is Chromium 160 (from 151), which closes the Chrome use-after-free and origin-policy CVEs fixed in 159.0.8154.112. Self-hosted installs pick it up with the new agent images.
- **Companies & projects**: when part of any page still fails to load after the automatic reload, the notice says so, stays open and has a **Reload** button. It used to say "Failed to load page" even when only the styles were missing, and closed after a few seconds with no way to retry.
- **Pages**: a link on a page to another site opens in a new tab, after the visitor sees its address and confirms; a link to Flow opens at once. Such a link used to replace the page with a browser error.
- **Docs**: the in-app **Runners** page describes the current **Add machine** dialog: a **Docker** tab with one `docker run` command and a **Linux service** tab with a one-line install.
- **Templates**: a template that limits the tools of a server not on http (`stdio`, `sse`) is refused, with the server and its transport, as the step editor and the personal MCP server refuse such a limit. It used to install, and a limited `stdio` server was then left out of the step's sessions.
- **Workflows**: a server that had a tool limit and has since moved off http (to `sse` or `stdio`) is left out of the step's sessions, and its row in the step or the workflow's base resources says agents don't get it, with **Remove limit**. An `sse` server used to keep its limit, on a transport where the limit cannot hold.
- **Sessions & Runs**: when a Flow tool fails in a session (a board, chat or pull request tool, a wrapper), the agent's client now gets the call marked as an error. It used to arrive as a normal result that only began with `Error (exit N):`.
- **Integrations**: a Jira, Azure DevOps, Bitbucket or GitLab that is throttling or not answering no longer holds a page for minutes. A web request now waits at most 5 seconds in all between retries of a provider call, and a GitLab 429 is not waited out on a page; **Test connection** and the **Repository** picker report the failure instead. The **Repository** picker says "… is rate limiting this connection" or "… did not answer" where it used to show an empty list; for GitHub and Azure DevOps it keeps the repositories it had read, and for Azure DevOps it stops at the first project that fails instead of trying every one. **Test connection** no longer marks an Azure DevOps connection as failed because Azure was throttling or not answering, and names a GitLab rate limit instead of blaming `GITLAB_ENDPOINT`. Connecting an Azure DevOps organization the company already uses says when Azure is throttling or not answering instead of offering no projects. Background work waits as before.
- **Integrations**: a page that calls a code host or tracker now spends about 30 seconds in all on those calls, so a slow or silent GitHub, GitLab, Azure DevOps, Bitbucket, Jira or Linear cannot hold it for minutes; what is left after that fails as the provider not answering. The **Repository** picker says when GitHub is rate limiting or did not answer instead of showing an empty list, and **Source branch** of the add dialog says so for every code host instead of offering no branches. An agent's tool call, connecting, editing or testing a connection, and inspecting an Azure DevOps organization get 90 seconds in all for their provider calls, so a tool call ends before the agent's MCP client gives up on it. A token refresh is never cut short, so a Jira, GitLab or Linear connection does not lose its rotated refresh token.
- **Sessions & Runs**: a session no longer fails to start when one connection to the Kubernetes API is lost on the way. Flow tries that call again, up to three times, and gives up on a connection after 5 seconds instead of 60.
- **Workflows**: a run started over the personal MCP server without a `mode` runs each step the way the step is set, instead of making every step wait for a person. Such a run could sit at an empty prompt for hours and hold a worker. Pass `mode: interactive` to get the old behavior.
- **Tasks**: a board card that could not be drawn and showed only its number and title comes back as the full card once the task changes or the board refreshes. It used to stay that way until the page was reloaded.
- **Triggers & gates**: during an outage, triggers that keep failing no longer hold up newer ones: a failing trigger event is retried after 1, 2, 4 … minutes, at most an hour apart, and given up about a day after its first failure, while newer events go first. Before, up to 50 failing events took every retry pass until each had failed 1,000 times. Two overlapping retry passes no longer route the same event, and a chat message retried after a crash is not answered a second time.

## [2.3.0] - 2026-12-19

### Added

- **Workflows**: a step can be limited to some tools of a remote MCP server, for example only the tools that read, and Flow refuses every other tool: the agent does not see it, and a call to it is refused. Set it with **Limit** on the server's row under the step's **MCP Servers**, on the workflow's **Base Resources** (a step's limit only narrows the workflow's), or in a new session; agents set it through the personal MCP as `mcp_tool_limits`. The picker lists the server's tools with their descriptions, read when you ask: **Read the tool list**, or **Also read its tool list** when you connect an OAuth server. A server that runs inside the container (`stdio`) cannot be limited.
- **Connectors**: agents reach remote MCP servers through Flow's MCP proxy, which holds the servers' credentials, so none is written into an agent's container any more, and the agent cannot read a config item a remote server's headers name unless the step attaches it too. Operators: run the new `flow-mcp-proxy` image and set `MCP_PROXY_URL` and `MCP_PROXY_INTERNAL_TOKEN` on web and the worker (see Configuration); on Kubernetes, run it in the app's namespace as `app: mcp-proxy` on port 8080, and set `MCP_PROXY_URL` only once it is up. Without the proxy, sessions get server credentials as before, and a server with a tool limit is left out of the session.
- **Tasks**: a project can hold several boards. A board is an ordered selection of the project's columns: a column can sit on several boards, where its tasks show on each, or on none. Task numbers, task fields and saved views belong to the project, and column names are unique in it. A project with one board works as before; its board is named "Default" with the key DEF.
- **Tasks**: deleting a column that holds tasks, archived ones included, is refused with how many tasks to move first. It used to move them to the first column.
- **Tasks**: **New board**, at the top of the board page and on the Column map, adds a board to a project, from columns the project already has and new ones. A switcher above the board moves between boards, each at `/board/<KEY>`; Board settings change a board's name, key and columns, and **Remove from board** takes a column off one board only. **Delete board** removes the grouping and keeps its columns, tasks and workflows; the last board cannot be deleted.
- **Tasks**: the **Column map** shows every column of the project once, the boards that hold it, and how tasks moved between columns over the last 7, 14 or 30 days: by workflows, by people, or by automation, and where pending gates will send them.
- **Tasks**: a **Tasks** list in the sidebar shows every task of the project across its boards, with its board and column, filtered by board, column, assignee, type, epic, task fields or a saved view. **Boards** in the sidebar opens the board.
- **Tasks**: a task's **Journey** tab lists the columns it went through, who moved it and the workflow run that did. The task shows the boards its column is on, and the Column choice groups the columns by board.
- **Tasks**: a board search that finds nothing on the open board lists the matches on the project's other boards, and `#12` with Enter opens task 12 wherever it is. A task moved to another board's column says where it went, with a link to that board.
- **Profile**: the personal MCP server manages boards. `list_boards`, `create_board`, `update_board` and `delete_board` add and shape them; tools that change one board's layout take `board` (its key) once a project has more than one, and `create_board_task` always names the column.
- **Workflows**: an agent creating a task in a step always names the column. Left out, the tool answers with every board of the project and its columns; the step's instructions carry the same list.
- **Templates**: a template carries every board of its project, with each board's name, key and columns, and installs them all into a new project. Into a project that already has boards, the install page asks for each template board **New board** or **Merge into** one of yours, and for another name or key when the project uses the template's; columns of the same name are shared, and a shared column that already runs another workflow keeps the one you choose. A whole-project template can now go into an existing project, and `install_template` over the personal MCP server takes the same choices.
- For operators: the release migrates every board to the project model in eight migrations, `20261218111755` to `20261218111818`, and keeps every task's number and column. To roll back, stop the new pods, then run the down migrations with the new image, newest first: `bin/rails db:migrate:down VERSION=…` for `20261218111818`, `20261218111815`, `20261218111812`, `20261218111808`, `20261218111805`, `20261218111802`, `20261218111758`, `20261218111755`. They glue each project's boards into its first board. Then deploy the previous images.
- **Admin**: the dashboard splits worker hours into billable, trial, managed and not billed hours, per company and in the total, and shows the expected revenue of the billable hours and what the managed hours are worth at the list price. Billable hours are what the meter sent Stripe and AWS Marketplace, split between the two, so they can be checked against the providers' reports. Operators: the price is `PRICING_QUEUE_HOURLY_RATE`.
- **Admin**: a **Columns** menu on the dashboard hides the columns you do not need, such as the money for an engineering lead or the queue for finance, and your browser remembers the choice.

### Changed

- SECURITY.md supports the latest release and `develop`, and the out-of-date ROADMAP.md is removed.
- For operators: `/api-docs` lists the installation's own address, from `PROTOCOL` and `DOMAIN`, as its API server instead of Aixle's development, staging and production hosts.
- For operators: the runtimes guide describes the logging proxy in every session container: which calls it logs, what it redacts, where its `http.log` goes and who can download it.
- Code of Conduct reports go to `legal.flow@aixle.com`, and GOVERNANCE.md names the `@AixleHQ/maintainers` team as the project's maintainers.
- **Workflows**: a step, a workflow's **Base Resources** and a new session give pages in one **Pages** list, where each page is set to **Read** or **Edit**, instead of two lists, **Pages to read** and **Pages to edit**. A page can no longer be picked for both. A step's list also shows the pages it gets from Base Resources and, as **Pages this run makes**, the pages it may edit without listing them.
- **Tasks**: task fields are set in a Task fields card on the project's Settings page instead of from the board toolbar; members who may only view the project see them there read-only. The board page is titled Boards.
- **Sign-in & onboarding**: the product tour tells one story: you set up a small assistant that researches a company and makes a one-page profile. It opens with a welcome, walks the project's sidebar while the agents work, opens the finished one-pager on the card, and ends with what to do next. Its 13 steps count as 13, buttons do the drag and the typing for you, and popovers no longer cover what they point at.
- **Templates**: a click anywhere on a template's card in the catalog opens the template, not only its name.
- **Sign-in & onboarding**: Getting started says how long the tour takes and what it builds, and marks a finished tour as **Completed** with **Replay tour**.
- **Sessions & Runs**: a run's Mode and Sessions figures explain what they mean on hover. While the product tour is on, the run page shows each live session as one line, with the agent's terminal behind **Show details**.
- Runners: for operators, the separate runner gateway process is gone. The web app serves `/runner/v1/*` itself, on its own port, and `RUNNER_GATEWAY_PORT`, `RUNNER_GATEWAY_MAX_THREADS`, `RUNNER_GATEWAY_MIN_THREADS`, `RUNNER_GATEWAY_PIDFILE` and `AIXLE_PROCESS_MODE` no longer do anything. An installation that routed `/runner/v1` to the gateway's port routes it to the web port instead. The web app no longer caps request bodies on that path, so cap them at 2 MiB in your reverse proxy. Compose's `RUNNER_RELAY_GATEWAY_URL` points at the web port. The ops wait and the callback proxy's forward stay in the web app for setups with no relay in front.
- **Workflows**: the **Suggest models** window shows again what the workflow needs: a line above the runtime tabs lists each kind of work its steps call for (coding, reading documents, writing…) with how many steps need it. Clicking one marks those steps and says how sure the rating is that each needs it; Why shows that probability too.
- **Triggers & gates**: where we host Flow, the Slack slash command is `/flow` (`/flow run`, `/flow status`) instead of `/aixle`. In a workspace where another app also registers `/aixle`, Slack sent the command to that app and answered that the app did not respond; the 2.2.0 entry put this down to Slack's certificate check. A self-hosted Slack app keeps the name it registered, and *Connecting Slack* now asks for a name no other app in the workspace uses.

### Fixed

- **Workflows**: the pages a step reads or edits are now saved from the builder, kept in a draft and brought back by a revert. The builder's **Save** used to drop them, so a step kept the pages it had before and only the personal MCP server could change them.
- **Admin**: on the dashboard, the hours just before a trial converted, a subscription ended or a company was made managed now keep the billing class they had, instead of the one that followed. A migration corrects the hours already measured.
- **Tasks**: dropping a card on the board no longer reloads the page and opens that card. It happened when the card was released quickly or the board was slow to draw.
- **Tasks**: a card dragged down onto the card below it in the same column now stays where you dropped it. It used to jump back to its old place until the server answered, and only then moved.
- **Tasks**: a card dragged into another column and back to its own, or dragged and then cancelled with Escape, now goes back to its place. It used to stay at the bottom of its column, or in the other column, until the board refreshed, though it had not moved.
- **Tasks**: Enter on a card reached with Tab opens it, instead of picking it up to move. Space picks a card up.
- **Workflows**: a step on an agent account already stopped at its usage limit now fails as soon as it gets a worker, before its agent starts, with a message that names the account, its owner and when the hold ends (*Kiro CLI account limit reached: …'s account is on hold until …*). Before, it started the agent, only for the provider to refuse it minutes later. A team still hands the run to its next member, and the owner gets the Inbox item a quota stop sends. A Claude Code account held after its 5-hour or weekly limit is no longer held until a full per-model weekly resets.
- **Integrations**: a member who is not an owner of a GitHub organization can now connect the GitHub App an owner installed there: **Connect → GitHub → The app is already installed on my organization** asks GitHub which installations of the app they can see and connects the one they pick. Before, GitHub never sent them back to Flow, and the project stayed with no GitHub connection. Flow also says what to do when GitHub returns someone who only requested the app.
- **Integrations**: connecting one Linear workspace through Aixle's Linear app in several projects, even in different companies, no longer disconnects the others. Linear keeps one installation of an app per workspace and replaces its authorization on every connect, so each connect used to leave every other connection to that workspace on *"Linear no longer accepts this connection's authorization"*. Now they all share the latest authorization, and the ones that broke this way come back by themselves.
- **Connectors**: an installation served over plain http (local development, a self-hosted install without TLS) can now connect an MCP server whose OAuth server accepts client ID metadata documents. Flow registers with the server instead, since such a document must be served over https. Before, every authorization failed there. A client left from an earlier failed attempt is replaced on the next connect.
- **Integrations**: a Slack workspace that stops answering no longer holds a request or a run for a minute or more: calls to Slack give up after 15 seconds, and an agent is told that a message Slack did not confirm may still have been posted.
- **Integrations**: a file from Slack or Teams whose download is cut off is no longer saved to the project as if it were whole. A Slack download is tried again up to twice before the file is left out.
- **Tasks**: on a filtered board, a column whose refresh fails keeps the cards it showed instead of emptying.
- Local setup: a fresh `make setup` fills the template catalog while it seeds the database, so the templates are there at the first sign-in instead of after the worker's hourly sync.
- Local setup: `make setup` and `make up` replace the example's placeholder `ADMIN_PASSWORD` in a `.env.development` copied by hand with a random password, so no local install signs in with the password published in `.env.example`. A password you set yourself stays.

## [2.2.0] - 2026-12-16

### Added

- **Triggers & gates**: a schedule trigger can skip a time while the run it started before is still going: tick **Skip while the last run is still going** on the trigger, or pass `skip_while_running` in `schedule_config` through the MCP tools or a template. It is off by default, so a run that outlasts the gap between two times is still joined by the next one.
- **Admin**: a company can be marked Pending Deletion from its admin page: nobody can sign in to it, its owners are emailed once, and it is deleted six months later unless an operator activates it again. A company that ever paid, or one a subscription still bills, is refused. Its members see on the sign-in page that the workspace is pending deletion and whom to write to.
- **Admin**: each company has a segment — Customer, Internal or Partner — set on its admin page. The dashboard opens on customers only, with a Segment filter to show the others, and reads an internal or partner account in good standing as Active Internal or Active Partner.
- **Admin**: where we host, a customer whose trial ended, or whose AWS Marketplace subscription was never confirmed, 90 days ago without ever paying is marked Pending Deletion by a daily sweep, which also deletes the companies whose six months are up. Operators: `SUPPORT_EMAIL` (default `support@aixle.com`) is the address members of such a workspace are told to write to.
- **Sessions & Runs**: a session can run as a chat: Aixle drives the agent CLI over its own protocol (ACP, Claude Code's stream-json, Codex's app-server) for all nine runtimes, and the session page shows the conversation — what was asked, what the agent answered and the steps it took on the way (commands, file changes with their diff, searches, tool calls, its plan). Its owner writes to the agent from the chat, where a `/` lists the CLI's commands with what each does, and **Stop** ends the agent's turn. A chat session's quota stops, refused logins and silent turns are caught as a terminal session's are.
- **Sessions & Runs**: **Interface** on the new-session form and on a workflow step picks chat or terminal for that session or step; unset, **Session interface** on the profile decides, and until that is set Engineering and QA people get the terminal, everyone else the chat. A session shows the way it runs, its chat or its terminal, from start to end, and its header says which. A session on a runner that runs the CLI on its own machine runs in the terminal.
- Self-hosting: building the web image with a `SENTRY_AUTH_TOKEN` build secret and the `SENTRY_ORG` and
  `SENTRY_PROJECT` build arguments uploads the frontend's source maps to that Sentry project, so frontend
  errors in Sentry show the original source. The image itself carries no source maps.
- **Reviews**: reviewers can read and comment on a page's documents (Word, PDF, sheets and images in the version's `documents/` folder) as the files themselves, on Flow's review and page screens and on the page's own address. Each note names the file and its page or cell, and the agent gets it that way. A Word file shows its tracked changes marked, and a sheet keeps its column widths, hidden rows and columns, and cell formats. An agent's page tools return the page's, the task's, the run's and the review's screens in Flow for it to link, and the `flow-canvas` skill uses documents, notes for reviewers and Flow links only when a step's instructions or the person ask.

### Changed

- **Integrations**: Aixle Insights now learns how each exported session's agent is paid for: on a subscription (with the plan, such as Claude Max or ChatGPT Pro, when the login names it) or per token through an API key or Amazon Bedrock. Flow reads this from the login the session started on and sends no part of the login itself.
- **Workflows**: the **Suggest models** window is simpler: each runtime tab lists every step as now → suggested model, with how much cheaper it is, the steps with nothing to change last, and the reasons under Why. A step whose model is below its bar is now offered the cheapest model that is enough, marked *costs more*.
- **Profile**: calls your own AI assistant makes to Flow's MCP server now count in product analytics wherever it is on: which tool, how long it took, whether it failed and which assistant called. What was asked and what Flow answered is never sent.
- Runners: a `coder` runner's workspace is no longer stopped by the template's autostop while a session runs on it. The platform moves the workspace's autostop deadline forward through the Coder API while the environment is in use, so the template's autostop can stay on. An idle workspace still stops by the autostop, and the next session then builds a new one.
- **Reviews**: the review screen keeps the page and its review panel in one window. A verdict is optional: **Looks good** and **Needs changes** are toggles, and **No verdict** is gone. Your unsent notes are on **Review**, the feedback sent so far on **Submitted** (a note's place there shows it on the page), earlier reviews on **History**, and the run and step behind **Review details**. The page's screen in Flow puts its chat and review on the right, as the review screen and the page itself do, and the page itself shows the agent's review note as formatted text.

### Fixed

- **Sign-in & onboarding**: a password sign-in that finds no workspace to let the person in no longer shows "Welcome back!" beside the screen that says so.
- **Sessions & Runs**: an automatic step on Claude Code, Codex, Gemini CLI or Grok whose agent ends its turn without calling `finish_session` now gets the reminder Kiro, Copilot, Antigravity, Cursor and OpenCode agents already got, up to 3 times, and then fails with a message saying so, instead of staying running until someone cancels it. The 30-minute silence limit now judges a Codex step by its screen, so a terminal that only redraws an unchanged screen, as it does when someone opens it, no longer keeps a parked step alive.
- **Sessions & Runs**: an OpenCode session started without a model runs on a model of the provider you signed in
  with. OpenCode could pick its default from OpenCode Zen instead, which a Go subscription refuses as "billed from
  your balance".
- **Workflows**: a step whose earlier steps wrote thousands of files gets a count per folder in its context instead of one line per file, and stops copying those files as soon as its start runs out of time.
- **Triggers & gates**: the Slack slash command (`/aixle run`, `/aixle status`) reaches Flow again when the Slack app is publicly distributed, instead of Slack answering that the app did not respond. Flow refused the certificate check Slack sends to such an app's command URL, and Slack then stopped sending the command.
- **Tasks**: a task an agent creates in a column with an automatic workflow now starts that workflow,
  and an agent's new tasks, edits, comments, attachments and tag changes show in the task's activity
  like a person's. Two tag changes at the same moment no longer overwrite each other. An agent that
  creates cards in such a column now starts one run per card, and those runs can create more cards
  that start runs of their own ([#1149](https://github.com/AixleHQ/flow/pull/1149)).
- **Tasks**: a board card that fails to render now shows its number and title instead of replacing the whole board with the crash screen. A card that a filtered board's columns returned twice while it was being moved now shows once.
- **Admin**: **Destroy** on a user refuses a company's only owner or only admin, with the same message as permanent delete, instead of leaving the company with nobody to manage it. A soft-deleted user no longer counts as another owner or admin when a member who can still sign in is demoted, suspended, removed or deleted, and is never picked to inherit a leaving member's projects. The project handover dialog no longer preselects a partner agency's admin as the heir.
- **Sign-in & onboarding**: confirming a company's sign-in requirement with a passkey or a redirect provider right after signing in no longer fails until the page is reloaded. Those buttons sent the security token of the session before the sign-in; so did the SSO choice page, the passkey and sign-in method buttons under **Profile → Security**, the provider check under **Settings → Access** and the Azure DevOps connection dialogs.

## [2.1.2] - 2026-12-15

### Fixed

- Runners: in host mode, `gh` in a session with GitHub repositories attached now works with the session's GitHub credential, as in container mode: the session kit puts Aixle's `gh` wrapper first on the agent's PATH, ahead of the machine's own `gh` ([#1150](https://github.com/AixleHQ/flow/pull/1150)).

## [2.1.1] - 2026-12-15

### Changed

- Runners: the platform now recommends `aixle-runner` 0.7.2 and pins its `linux-amd64` and `linux-arm64` binaries of [runner-v0.7.2](https://github.com/AixleHQ/flow/releases/tag/runner-v0.7.2) by their SHA-256. `container.start` now refuses an explicit null in its optional fields ([#1111](https://github.com/AixleHQ/flow/pull/1111)). In host mode, `host.start` creates `/workspace/repo` and `/workspace/outputs`, owned by the agent user, on a new or reset workspace, so the first session on it can write its outputs ([#1126](https://github.com/AixleHQ/flow/pull/1126)).

### Fixed

- **Sessions & Runs**: a Kiro session that stops on a dialog now fails with a reason that names the dialog and the last command Kiro ran ([#1119](https://github.com/AixleHQ/flow/pull/1119)). A session that ends now releases its Coder workspace locks at once, instead of holding them until they expire when it was stopped before its container was cleaned up.

## [2.1.0] - 2026-12-15

### Added

- **Tasks**: a board can define its own task fields (text, number, date or a choice from a list)
  under **Task fields** in the board header, and every task of the board shows and edits them.
  Workflow steps and the Flow MCP read them, set them by key and find tasks by them
  (`board_list_tasks` / `list_board_tasks` with `fields`), so a start date or a stage no longer
  has to live in tags or the description.
- **Workflows**: **Suggest models** in the workflow builder suggests, for each step and each runtime
  you have connected, the cheapest model that is enough for it, with why, and sets it on the step in
  the editor. Operators turn it on with `JEV_API_KEY`; step text is then sent to TypeSafe.
- **Sessions & Runs**: a file a run produced can be deleted from the run's **Assets** tab once the
  run has ended, by anyone who can edit the project. The file and its stored copy are removed; the
  session log stays.
- **Sessions & Runs**: a run that went on past a failed step (**On Failure**: Skip) shows a warning
  chip beside its **Completed** status in the list, naming the skipped steps on hover.
- **Profile**: Aixle's own apps, starting with Aixle Work, can sign in with your Aixle account and show your companies, projects and Inbox, updated live. They are listed under **Profile → Security → Signed-in apps**, where you sign each one out; the consent screen asks to **Sign in to Aixle Work** and lists the companies the app will reach.
- **Inbox**: each time one of Aixle's own apps, such as Aixle Work, signs in to your account, your Inbox says which app and from which browser and address, with a link to sign it out.
- **Tasks**: a link to a comment opens the task on the **Comments** tab, scrolled to that comment
  and highlighted, and a new-comment notice in the Inbox opens on its comment. Agents get the
  comment's link as `url` from `board_add_comment` and `board_get_comments`, to post it to Slack.
- **Tasks**: type `@` in a task comment to ask a project member or team; they get the question in
  their Inbox under **Needs your action** until they reply to the comment or someone marks it answered.
  Agents can ask too, and `board_list_mentions` (workflows) and `list_mentions` (MCP) list the open
  questions waiting on each person, with links, for a status report; `board_answer_mention` and
  `answer_mention` mark one answered when the answer came from elsewhere.
- **Tasks**: **Reply** under a task comment answers in its thread, shown under the comment. A reply
  from the person asked closes only the questions of that thread. Agents reply with `reply_to` on
  `board_add_comment` and `add_board_comment`; a comment that has replies can no longer be deleted.

### Changed

- **Profile**: **Disable all MCP access** no longer signs Aixle's own apps out. It takes the MCP server away from them, and they stay signed in for your companies, projects and Inbox.
- **Profile**: when you connect an app, a company that needs another sign-in method, such as its SSO, has a link on the consent screen that signs you in with that method and brings you back, so the app reaches that company too.
- **Profile**: an app connecting to Aixle may no longer call itself by a name starting with "Aixle", so a consent screen that names Aixle, in bold, is always one of Aixle's own apps.

### Fixed

- **Tasks**: **Copy link** under a comment copies the task page's address for that comment; it
  added a second `#comment-…` when the page was already open on a comment.
- **Inbox**: a task comment quoted in the Inbox reads as plain text, without markdown marks such as
  `**` or `[link](…)`.
- **Sessions & Runs**: usage of an OpenCode session started on a model picked in Flow is recorded
  under that model, not as `unknown`.
- **Sessions & Runs**: a run's line under its name (id, session count, task) no longer runs over
  the Agent column on a narrow window; it ends in "…" instead, and the Name column is wider.

## [2.0.1] - 2026-12-14

### Fixed
- Images: the 2.0.0 release published no agent images: `flow-agent-base-core` and the `flow-<runtime>` images have no `2.0.0` tag, so an installation on `flow-web:2.0.0` cannot start a session. Install 2.0.1 instead; the agent base image now builds its arm64 half on an arm64 runner, where the build under emulation failed.
- **Sessions & Runs**: an OpenCode model picked for a session or a workflow step is accepted.
  OpenCode names its models by provider (`opencode-go/minimax-m4`), which Flow refused as an
  invalid model ID.
- **Sessions & Runs**: hosted OpenCode sessions record the usage OpenCode totals itself when they
  end, so model calls whose telemetry never left the container are counted too.
- Runners: a host-mode session always finds `/workspace/repo` and `/workspace/outputs`, owned by the agent user, also on a new workspace and after a reset. The session's results written to `/workspace/outputs` are collected as outputs, as in container mode.

## [2.0.0] - 2026-12-14

### Added
- Runners: the runner form offers the host execution mode for a `coder` runner, when the `external_runners_host` flag is on for the company. The mode is chosen when the runner is created and shown read-only afterwards, `host.agent_sudo` appears in host mode, and the container options host mode ignores are hidden (the image override stays). The runner page shows the mode and the agent sudo, and the user guide has a Host mode section with the template's requirements and the risks.
- **Inbox**: when Flow is updated to a new release, everyone gets an Inbox item that lists what changed for them and links to that release in the changelog. It shows the first sentence of each change with its area, five at first and the rest on **Show more**, and covers every release skipped since the last one. Turn it off with **What's new when Aixle Flow is updated** on **Profile → Notifications**; muting a workspace does not hold it back.
- **Docs**: each release on the changelog links to itself. A link to one, such as `/changelog#v1.30.0`, opens the page at that release and marks it.
- **Companies & projects**: the hosted product sends PostHog heatmaps: where people click and move the mouse on each page, with no text, and with the page addresses scrubbed like every other URL. PostHog's exception capture stays off whatever the PostHog project says; browser errors go to Sentry as before.
- **Templates**: each company has its own template catalog, **Company templates**, beside the public one, now **Community templates**. Everyone in the company sees its templates and installs them into the company's projects; the publisher, the owner of the source project or an admin withdraws one, and **Publish new version** opens Aixle Builder in the project it came from.
- **Templates**: **Publish as template** on a workflow's card opens Aixle Builder to publish it, and an agent publishes through the personal MCP's `publish_template`: the whole project, workflows, the board, agents, skills, tools, MCP servers, files or variables, for the company, an agency the person administers, or the public catalog. A company or agency template is previewed — who sees it, variables with their values, secrets by name, files with their sizes — and published only once the person confirms.
- **Companies & projects**: a project's owner decides who besides its members sees it: the company's admins and owners (as before, the default), only the company's owners, or only the owner, a private project with no members. Pick it in **Create New Project** or later on the project's **Settings → Visibility**; elsewhere in the company a hidden project shows only as "Private project · its owner". A private project stays with an owner who leaves the company, with its triggers off, and goes with them if their account is deleted.
- **Profile**: connect OpenCode and run sessions and workflow steps on the model provider you
  sign in to in its own login screen: an API key, or a ChatGPT, xAI, GitLab (gitlab.com or a
  self-managed instance), OpenCode Console, Snowflake Cortex, GitHub Copilot or Poe sign-in, or
  a company's own LiteLLM proxy with its address and key.
  Flow keeps the OAuth sign-ins renewed, offers the provider's models in the model picker and
  records each model call's tokens and cost as OpenCode reports them, while the session runs. A
  suspended OpenCode session continues its conversation when restored. Sessions run OpenCode's
  minimal interface, so the session log keeps the whole conversation. Operators can override
  the image with `AGENT_IMAGE_OPENCODE` and `RUNNER_AGENT_IMAGE_OPENCODE`.

### Changed
- **Templates**: the Workflow Catalog became Company templates. The release moves every workflow it listed into a company template under its publisher, in the background; a name two projects shared gets the project's name added. A workflow that cannot be moved stays in its project and its publisher, or the company's admins once the publisher has left, gets an Inbox item saying why. The old catalog's address leads to Company templates.
- **Templates**: the personal MCP's `export_template` is replaced by `publish_template`, which takes a required `target` (`community`, `company` or `agency`). A connected agent finds the new tool on its own; a saved prompt or script that names `export_template` must name `publish_template` with `target: community`.
- **Partner agencies**: the agency console no longer has a **Publish a project** form. An agency admin publishes from a client's project with **Publish as template** or their own agent, choosing the agency's catalog, and any kind of agency template installs in a client as a new project.
- **Tasks**: a task's Edit limits panel shows only the limits in effect; other workflows and measures are added on demand, and "No limit for this task" is a button under the field.
- Runners: the platform now recommends `aixle-runner` 0.7.1 and pins its `linux-amd64` and `linux-arm64` binaries of [runner-v0.7.1](https://github.com/AixleHQ/flow/releases/tag/runner-v0.7.1) by their SHA-256. In host mode, the directories the runner creates under an agent's home belong to the file's owner, not root, so Cursor no longer fails with `EACCES` on `~/.cursor` and claude_code can write its transcript ([#1094](https://github.com/AixleHQ/flow/pull/1094)). It also updates Go dependencies ([#1108](https://github.com/AixleHQ/flow/pull/1108)).

### Fixed
- **Pages**: a hundred wrong passwords no longer close a page to everyone for 15 minutes. Past that count the page refuses the addresses that got the password wrong, and a visitor who has not can still unlock it; past 500 it refuses every address, so guessing from many addresses stays bounded.
- **Reviews**: visitors with a page's password can leave 100 pieces of feedback on one review, down from 500. Members' feedback is not counted.
- **Pages**: a small archive that unpacks past the 20 MiB limit of a page version is refused before it is read. Publishing one could exhaust the memory of the process that took it.
- **Triggers & gates**: a webhook delivery over its sender's limit is answered 413 before it is parsed: 25 MiB from GitHub, 2 MiB from GitLab, 512 KiB to the tracker, Azure DevOps and Stripe endpoints. GitHub and GitLab deliveries had no limit, and the others were checked only after the parse.
- Requests: a JSON body over 8 MiB, or over 64 MiB to the MCP server, is answered 413 before it is parsed. A request of any size was parsed before the app knew who sent it.
- Rate limits: the per-address limits count the client address the load balancer appends to `X-Forwarded-For`. A client could name any address in a `Forwarded` header and start a fresh count with every request. A proxy in front of a self-hosted installation must append to `X-Forwarded-For`.
- Request logs: `ip` is the client address resolved through the trusted proxies, also when a request carries `Forwarded` or `Client-IP`. It was the `X-Real-IP` header, which a load balancer passes on as the client wrote it. Webhook deliveries, MCP calls and agents' credential requests now carry `host`, `ip` and `ff` too; their lines had none.
- **Companies & projects**: session recordings of the hosted product reach PostHog. Since 1.30.0 none was recorded: the browser never read the PostHog project's replay setting, and without it PostHog does not record.
- **Sessions & Runs**: the agent images ship mitmproxy 12.3.1, which fixes CVE-2026-111497 (Brotli out-of-bounds write, in CISA KEV) and the other advisories in 12.2.2's dependencies, except four in tornado 6.5.10 that mitmdump never loads. Self-hosted installations: pull the new agent images.

## [1.30.0] - 2026-12-12

### Added
- Runners: a `coder` runner takes `execution_mode` (`container` or `host`, default `container`) and `host.agent_sudo` in its config. A host runner's sessions start with `host.start` and end with `host.stop`, and its workspaces are installed with `--host-sessions`. `execution_mode` is set when the runner is created and refused with `execution_mode_locked` on a later change; `manual` and `kubernetes` runners refuse both keys. The `external_runners_host` flag, off by default, will hide the form's host option; the form itself comes in a later change.
- **Integrations**: agents can read a person's own Gmail, Google Calendar and Google Meet in that person's own tasks. A company admin pastes the company's Internal OAuth client into **Company settings → Google Workspace** and picks the permissions people may grant (reading only by default). Each person connects their Workspace account under **Profile → Connected accounts**, turns it on per project, and a step gets the token from the **Google as me** tool (`google_user_token`). The card lists every time an agent took the token, and admins see who connected and can remove a connection.
- **Profile**: the personal MCP server manages runners. `list_runner_types`, `list_runners`, `get_runner` and `list_runner_environments` read them, and `create_runner`, `update_runner`, `disable_runner`, `enable_runner`, `check_runner`, `add_runner_machine`, `revoke_runner`, `delete_runner` and `revoke_runner_environment` change them, for company and project runners, with the rules of the runner pages and behind the `external_runners` flag. A machine's registration token is never returned over MCP; `add_runner_machine` gives the runner's page.
- Runners: the runner relay can hold a runner's ops long-poll and serve it, with the callback proxy, as a second Deployment of the same image (`RUNNER_RELAY_ROLE=stateless`; `RUNNER_RELAY_REDIS_CHANNEL_PREFIX` is required in both roles). The web app marks an idle `wait=0` answer with `X-Aixle-Runner-Wake`, and `RUNNERS_TRUSTED_PROXIES` names extra in-cluster proxy ranges whose `X-Forwarded-For` the runner gateway's per-address throttle trusts. Nothing changes until the ingress routes `/runner/v1/ops` to the relay.
- Runners: the runner of a host-mode machine starts a session with `host.start`: it places the runtime's CLI on the machine, starts a support container with the terminal, the IDE, the file watcher and the MITM proxy on `127.0.0.1`, installs the proxy's CA in the agent's own trust stores and starts the agent's pane on the machine. Nothing sends `host.start` yet: the setting that turns host mode on comes in a later change.
- **Feedback**: the feedback Slack channel (`FEEDBACK_SLACK_CHANNEL_ID`) hears when a company starts paying — by card through Stripe Checkout or through AWS Marketplace — with who paid and the billing email, and when a paying company changes its number of workers, from what to what, who changed it and the total workers across all paying companies. Nothing is posted with the Slack variables unset.
- **Profile**: the personal MCP server sets up a custom tool completely. `get_custom_tool` reads one in full (files, required config items, and whether sessions are served it), `create_tool_file_upload` takes a binary up to 50 MB through an upload URL, and `create_custom_tool` and `update_custom_tool` take `files` and `required_config_items`.
- **Pages**: a link can open a page's canvas on a view of its own. The query and fragment of the page's address (`/?from=2026-12-01&to=2026-12-07`) reach the canvas, on the pages domain and on the page's screen in Flow, so a report or dashboard a workflow links to opens filtered. A link with password keeps its password from the canvas.
- **Pages**: a page can be shared with the whole company from its settings (**Show to everyone in the company**, or `shared_with_company` on `update_page`). Shared pages are listed under **Pages** in the company sidebar for every member of the company, except people from a partner agency, and open in a new tab on the pages domain without the password, to read.
- **Companies & projects**: the hosted product reports how it is used to PostHog —
  pages visited, clicks, and masked session recordings, which start only once a
  person has accepted the current Terms of Use. Self-hosted installations send
  nothing.
- **Admin**: a company's page has an **Analytics enabled** setting, on for every
  company. Turned off, nothing about its people is sent to PostHog and Sentry
  does not record their sessions. Each change is kept in the audit trail.
- Operators: product analytics is configured with `POSTHOG_KEY`, `POSTHOG_HOST`,
  `POSTHOG_INTERNAL_DOMAINS` and `POSTHOG_ENABLE_IN_DEV`; with no key, nothing
  is sent.

### Changed
- Runners: the platform now recommends `aixle-runner` 0.7.0 and pins its `linux-amd64` and `linux-arm64` binaries of [runner-v0.7.0](https://github.com/AixleHQ/flow/releases/tag/runner-v0.7.0) by their SHA-256. It adds host mode on Coder workspaces: the machine, the runner's host backend and the support container with the MITM proxy. A restart of the runner service no longer kills the session container, the callback proxy moves into the relay and the relay serves the ops long-poll. Machines update themselves unless they opted out; the Docker variant does not update itself.
- **Wrappers**: a custom tool's files are pinned like its definition. A file changed straight in the database hides the tool from sessions until it is saved again, and a binary whose stored bytes no longer match the SHA-256 taken at upload does not run. A migration stamps the files of existing tools.
- **Profile**: the Agent Runtimes card says how run order works ("Flow tries runtimes top to bottom") and shows every runtime in one layout, with a status of Connected, Expiring soon, Sign-in required or Limit reached, and a note when a skipped runtime hands steps to the next. Drag a runtime to reorder it, from anywhere on its card but its buttons (on a phone, press and hold it first), or use the keyboard on its handle. **Sign in again** appears only when a login needs it (and the usage limits card points to it), a failed login says in plain words what happened with the vendor's error under the ⓘ details, **Disconnect** asks first, Claude Design moved into the Claude Code details, and dates are in English whatever the browser's language.

### Fixed
- **Wrappers**: a custom tool saved with an input schema whose keys were not in the order Postgres stores them no longer disappears from agents' sessions. A tool already hidden this way comes back once it is saved again.
- **Profile**: on a phone or tablet, switches such as **Show my active sessions** are a pill again, not a circle. The same applies to every switch in the app.
- **Sessions & Runs**: a worker that starts while a Temporal server is restarting no longer reports `Schedule sync left 1 schedule(s) unconverged … Not enough hosts to serve the request`. The schedule sync at worker start repeats a call Temporal refuses for a moment, at most twice in one sync, and reports only what still fails.

## [1.29.0] - 2026-12-11

### Added
- Runners: the machine side of host mode on Coder workspaces. `machine-install.sh --host-sessions` (and `aixle-runner configure` and `service install` with the same flag) creates the agent's user and directories, runs the service as root, and reports `facts.host` at registration and every check-in; a workspace that cannot host sessions fails with the reason. Nothing installs with the flag yet: the setting that turns it on comes in a later change.
- Runners: the runner of a host-mode machine runs the session ops (`exec`, files, `status`, `logs`) on the machine as the agent user, ends the session with `host.stop`, and scrubs or resets by uid and label: the agent's processes, its home, its compose stacks and its checkouts for a reset. A bare `docker run` container is not touched. Nothing selects host mode yet: the setting that turns it on comes in a later change.
- **Company members**: a workspace has owners. An owner is an admin who also manages billing, the number of workers, how people sign in (sign-in methods, the workspace's own identity provider, directory sync, domain verification and joining by domain) and who else is an owner. Whoever creates a workspace is its first owner. Only an owner makes another member an owner, or an owner an admin again, and admins cannot change, suspend or remove an owner. A workspace always keeps one active owner: the last one cannot leave, be removed or deleted, and directory sync cannot switch them off.
- **Admin**: a company's members page in `/admin` has **Make owner** and **Make admin**, and a company made in `/admin` invites its **Owner email** as its owner.
- **Tasks**: task budgets cap the time, cost, tokens and runs a task may spend, over all its runs or over one workflow's runs. Set a default in the project settings, a workflow's budget from its column in the board settings, and change or switch off a limit on the task's Runs tab. The card shows a bar for the limit nearest its cap, and a used-up limit stops the task's next run. Behind the `task_budgets` flag, which the platform turns on per company.

### Changed
- **Profile**: `list_assets` on the personal MCP server no longer returns `kind`, which was always empty.
- **Company settings**: cancelling or resuming the subscription, applying an AWS Marketplace subscription, the number of workers and the controls on **Settings → Access** are the owners' now. Admins who are not owners still see Billing and Access, and Billing names the owners to ask. Billing emails, and the trial and billing items in **Needs attention**, go to owners only. Anyone who can make changes can still add a card or pay an open invoice.
- **Admin**: upgrading names each company's first owners from its active admins of its own (never a partner agency's): the earliest of them, and every one whose address is at the company's email domain. A company that already has an owner is left alone, and one without such an admin has no owner until an operator names one with **Make owner** on its members page in `/admin`, which is also where an operator moves the role to someone else.

### Fixed
- **Workflows**: an automatic step with no instructions of its own, its work in its sub-steps, starts with the prompt "Execute step: <step name>". Its agent was launched with an empty prompt, and on Cursor the step failed with "Could not give the agent its prompt: no buffer aixle-prompt".
- **Sessions & Runs**: in Sentry, each workflow activity's errors and logs carry a trace of their own. Activities that ran one after another on a worker thread shared one trace id, so Sentry linked unrelated sessions' issues as the same trace.
- **Reviews**: feedback on a review an interactive session opened no longer gets lost on the way. A delivery that gave up, or one that met a session being restored, is tried again within five minutes, and so are page chat messages left waiting. Each feedback on the review's screen says whether it reached the session, and submitting says so too. When the session that asked ends for good, its open review closes and says why, instead of taking feedback no agent reads.
- **Sign-in & onboarding**: the `flow-web` image runs oauth2 2.1.0, which Google and Microsoft sign-in use to exchange the code for a token. oauth2 2.0.25 followed a redirect from the token endpoint to another host and sent the request body, the authorization code with it, there too (GHSA-h4fh-g8xf-8255); 2.1.0 refuses such a redirect.
- **Inbox**: a step waiting for your decision no longer shows a stray " · " before its run when the project's name is missing.
- **Reviews**: review feedback and page chat messages no longer cut into an agent's turn or join words someone left half typed in the session's terminal. Flow types its prompt only when the agent is between turns and its input box is empty, and waits while someone is typing there. Codex and Kiro used to drop the work they were doing for the feedback.

## [1.28.0] - 2026-12-09

### Added
- **Partner agencies**: where we host, a partner agency can bring workspaces and work inside them. Its people open the agency console at `/agency/<slug>` from the agency's square at the top of the workspace rail, or from the user menu, and it keeps the app's sidebar, with its own **Needs attention** over its clients: a dashboard of its clients like the admin one, its clients with the proposals and requests it sent, its staff and its own templates. Each of its people connects their agency agent logins once, on their profile inside any client, and they serve every client. An agency admin proposes a new workspace, which the client's admin creates from the emailed link, or asks an existing workspace's admins to accept the agency; gives each person a list of clients or all of them, and one role in them (Viewer, Employee or Admin). Those people are in each client at once, with no invitation and no onboarding, and out of it when they leave the agency or the client is released. They run agents on logins connected once for the agency, and never reach a client's billing, workers, sign-in settings or its own people.
- **Partner agencies**: a client's admins see the agency that works in their workspace on **Settings → Partner**: since when, its people here and their role, the triggers that still run as them and who of the client's people has no agent connected. They accept or decline an agency's request there. A workspace already paying us joins an agency once we approve it. The agency's people show in **Members** marked as the partner's, and only the agency or we can change them.
- **Partner agencies**: an agency admin publishes a project, with the files its steps use, as a template only the agency's people see, installs it in many clients at once, and brings the clients on an older version up to the new one in place; what a client had before stays in its version history.
- **Partner agencies**: **Needs attention** (`/attention`) lists, across every workspace you are in, the runs that failed, steps waiting for an answer, runs stopped by a provider quota, agent logins that need a new sign-in and, for admins, a trial ending or a workspace stopped for billing. The workspace switcher lists pinned and recently opened workspaces first and groups an agency's clients under the agency. The personal MCP server has `list_attention` and `list_agency_clients`.
- **Inbox**: mute a whole workspace under **Profile → Notifications**, and turn on a daily email of what reached your Inbox unread.
- **Admin**: **Agencies** in `/admin`: create, suspend, reactivate and terminate an agency, add its staff, attach a workspace to it or move one between agencies, end an attachment, record its own workspaces and take one person out of one client. **Agency client requests** is the queue of accepted requests for workspaces already paying us, approved or rejected there. The dashboard has a **Channel** column and filter, the agency a company came through or Direct, and its tiles are split between Direct and agencies.
- **Sessions & Runs**: agent containers have PyYAML, so an agent's Python script that reads YAML (BMad's ticket tree script among them) runs with plain `python3`.
- **Pages**: make and change pages through the personal MCP: `create_page` (a canvas from one HTML file, or from a folder uploaded with `create_page_upload`), `publish_page_version`, `update_page` and `get_page`. They return the page's password and its link with password, as its settings in Flow show them.
- **Reviews**: a member can accept a visitor's verdict. On the review's screen in Flow, **Accept verdict** on feedback given on the page closes the review with that verdict, recorded as the member's. The page's review panel now tells reviewers that the team that asked closes the review.

### Changed
- **Admin**: moving a project to another company no longer waits for its agents to finish. Confirming the move cancels every run and session still at work in the project, live agents included, and then moves it; the report names each cancelled session and whose it was. A move that is blocked says why beside **Move project**.
- **Admin**: the project move page says what taking people off costs: each person's assigned tasks and teams, and which teams would be left with no one to run their triggers. It lists the workflows and steps that lose each integration, and a company-wide Slack or Teams that the target company has connected for the same workspace now stays attached to them through the target's integration.
- **Reviews**: the first verdict on a review an interactive session opened closes it, whoever gives it, a visitor on the page included; notes alone leave it open. The session still gets that last feedback, told that a verdict closed the review. The review's screen says who asked and who decides ("asked by Dana · any member decides"), and the page's review panel says what a verdict does.
- **Pages**: every member who can write in the project changes a page's settings, its password and its chat, not only the project's owner and company admins, so whoever makes a page can share it.
- **Pages**: chat runs on steps of every runtime, not only Claude Code.
- **Pages**: a page's chat turns on without a setup step. Its page agent then runs on your first runtime with only the page's brief and the page's own tools; pick a setup step to give it a workflow step's instructions, tools, skills and repositories. Clearing a page's setup step no longer turns its chat off.

### Removed
- **Reviews**: the `/review-complete` command. The person of an interactive session closes a review by telling the agent in their own words, on every runtime.

### Fixed
- **Companies & projects**: the projects list no longer fails with an error when the last session waiting for a worker gets one while the page loads.
- **Pages**: browser automation, an agent checking a page among it, can reach the comment box on a page's canvas by its role; it sat in a closed shadow root.
- **Templates**: `templates:validate` no longer warns that a step names a tool it does not list when the step says it does not have that tool.
- **Reviews**: each feedback records the page version its reviewer had open. The review screen shows it beside the feedback and says when the page has moved on since the review was opened ("opened on version 1 · showing version 2"), and the feedback an agent reads names it per reviewer, so a verdict given on an older version is no longer taken for the latest.
- **Pages**: a page whose setup step has a GitHub, GitLab, Bitbucket or Azure DevOps repository starts its page agent. The start was refused with "Integrations contains integrations of a provider that cannot be attached".
- **Pages**: a page whose agent cannot start is paused, with the reason on its screen in Flow and **Turn back on**, instead of showing the chat as starting for ever. Turning it back on sends the agent the messages that waited.
- **Skills**: A hand-written skill that a template installs with scripts now brings those scripts into sessions, not only its `SKILL.md`.
- **Reviews**: feedback on a review opened by an interactive session on a runtime other than Claude Code now reaches the session.
- **Templates**: installing a template into a new project whose name has an underscore no longer fails with "Slug only allows lowercase letters, numbers, and hyphens"; the underscore becomes a hyphen in the project's slug.
- **Reviews**: an interactive session given `request_review` gets `review_complete` with it, so its person can close the review it opened even when the step attached only `request_review`.
- **Sessions & Runs**: Gemini CLI sessions get Flow's tools again, `finish_session` included. Since the agent images moved to Node 26 (October), Gemini could not connect to any HTTP MCP server, so an automatic Gemini step could not end itself.
- **Sessions & Runs**: two sessions of one project or one person starting at the same moment no longer fail one of them with `Phase create_container failed: … already exists`. Both prepare the same Kubernetes namespace, and the session that found its network policy, pull secret, terminal middleware or the namespace itself already created by the other now uses it.

## [1.27.0] - 2026-12-08

### Added
- **Pages**: agents publish pages that run JavaScript, each at its own address on the pages domain behind a password. A step makes one with `page_create` and publishes new versions with `page_publish`; the project's **Pages** section lists them, and a page's screen shows its versions, its link and password, and who can reach what. Pages expire after 30 days unless renewed. Off until an operator sets `PAGES_DOMAIN` and runs the `pages` service, then turned on per project under **Interactive pages** in the project's Settings.
- **Pages**: a page can have a chat. Visitors write on the page and a page agent answers, redrawing it when asked; it takes its tools, skills and access from a workflow step you pick, starts with the first message, and suspends after the page's **Suspend after** time or 23 hours, waking on the next message. A person turns the chat on from the page's screen; a step given the `page_chat_enable` tool turns it on itself and the page's owner is told. The page agent of a page made for a board task starts with that task, as a workflow step does, and the board tools its step has reach that task only. A page agent can show a web app it serves in the page's **App** tab, on the page and on its screen in Flow; its agent reloads the tab for everyone after restarting the app. Comments on the canvas, now on Flow's page screen too, wait above the composer and go with your next message, so a round of comments makes one redraw. A page need not have a canvas, so a page can be just a chat or just that app. Publishing the same files again makes no new version. Chat runs on Claude Code steps.
- **Reviews**: a step opens a review of a page with `request_review`. Anyone the page is shared with marks places on it (an element, a selection, a diagram node) as keep, change, question or remove, adds a note and gives a verdict, on the page, from the project's **Reviews** screen, or through the personal MCP (`list_my_reviews`, `list_project_reviews`, `submit_review`); the notes wait in the reviewer's browser, safe from a reload, until one Submit sends them all. An interactive session gets the feedback as it comes and its person closes the review with `/review-complete`; an automatic step leaves its task waiting on a review gate until a member's verdict closes the review and ends the gate. Anyone writing in the page's chat can also have its page agent close the review, recorded as closed by them. The Inbox asks the task's assignee and the run's owner to review, even from a muted project, and tells whoever asked for a review about each piece of feedback.
- **Workflows**: a workflow and a step can take pages as inputs, to read or to edit (the builder's **Pages to read** and **Pages to edit**, `page_ids` / `edit_page_ids` and `base_page_ids` / `base_edit_page_ids` over the API and MCP, the new `list_pages` MCP tool); a new session picks them in its form. A step that needs a person records who completed it on the task.
- **Tasks**: a task shows the pages made for it beside its assets, and a card waiting on a review shows **Review**.
- **Triggers & gates**: a gate can say where its task goes when it ends. `on_pass` and `on_fail` on `board_create_gate` and `request_review` name a board column: an approved review or green CI moves the task to the `on_pass` column, changes requested, red CI or a stale gate to the `on_fail` one, and that column's workflow starts, without running the gate's own column again. A gate that names no column runs its column's workflow again, as before. The card's gate tooltip, the task's sidebar and the review screen show the route.
- **Templates**: a template whose steps publish pages turns pages on in the project it creates, and leaves a **Turn on** item on the setup checklist of a project where pages are off. The catalog refuses a whole-project template whose steps route a gate to a column its board lacks, or that lists `page_publish` or `page_reply`, which sessions get on their own; installing warns about a route the target board cannot take and a platform tool turned off on the installation. The export notes the pages, runners and run-as teams it leaves behind.
- **Profile**: your connected agents now have an order, set with the arrows under **Profile → Agent Runtimes**, in place of a single Default Runtime. A workflow step that pins no runtime starts on the first agent that can run: one whose login has expired, or whose quota is used up, is passed over for the next, and the card says which agent starts your next step. A step that stops in the middle on its agent's quota or login runs again on the next agent in your order, without using up a retry. A newly connected agent joins the end of the order instead of taking over; one disconnected and connected again keeps its place. Your current default comes first.
- **Teams**: a member whose first agent is on hold or signed out, but whose next one can run, now takes the run on that agent instead of being passed over. The Teams page names the agent the next run starts on (**Next · Cursor CLI**).
- **Tasks**: you can edit a comment you wrote through the personal MCP server (`update_board_comment`), on the same terms as the board: only your own, within 3 hours of posting it.

### Changed
- **Sign-in & onboarding**: where we host, new versions of the Privacy Policy, the Terms of Service and the Terms of Use are published under `/legal`. On their next sign-in everyone accepts the Terms of Use again, and a company's admins the Terms of Service; for 30 days that screen also says when the Privacy Policy was updated. The Terms of Use are now called by their title, Aixle User Terms of Use, on every page that names them.
- **Workflows**: **Use BMAD Method** now installs BMAD Method 7.2.1 (was 6.11.0). BMAD 7 removed most planning skills (`bmad-prd`, `bmad-product-brief`, `bmad-architecture`, `bmad-create-epics-and-stories`, `bmad-sprint-planning` and others): the persona agents write those documents, and the backlog is a ticket tree instead of `epics.md` and `sprint-status.yaml`. Steps that call 6.x skills by name need new instructions. To move a 6.x project's documents and backlog over, copy them into `/workspace/outputs/` in an interactive session and ask the agent to run the `bmad` skill's migration from 6 to 7. BMAD documents and tickets are written in the project's **Artifacts Language**.

### Removed
- **Sessions & Runs**: the background job that priced past Cursor sessions without usage is removed. It ran once, at the deploy of the release that added it; a deployment that skipped that release keeps those sessions without usage.

### Fixed
- **Sessions & Runs**: a Kiro session that pins no model shows the model it ran on under **Models**, `auto` (Kiro's own router, which does not say which model it picked), instead of nothing. Past sessions whose model calls named it are filled in by a migration.
- **Templates**: exporting a project whose steps use the pull request tools, or that has a Slack button trigger, no longer fails validation.
- **Profile**: clicking the sign-in URL in the Antigravity CLI auth terminal opens the whole URL, not only its first row cut off at the first wrap.
- **Tasks**: a card an agent moves (`board_move_task`) shows as moved by the agent in the task's activity, not by a person.
- **Integrations**: choosing **Connect → AWS**, **Google Cloud** or **Azure Cloud** no longer connects Cloud access (OIDC) and creates the project's issuer before you set anything up. The entry opens the dialog on that cloud's tab, and the first time the tab offers **Create issuer**; closing the dialog before that leaves the project's integrations as they were.
- **Inbox**: deleting a task now deletes its Inbox items for everyone. An item about a deleted task (an assignment, new comments) stayed in the Inbox and opened "Page not found"; those already left behind are removed on upgrade.
- **Sessions & Runs**: a failed run's notice in Slack, Teams and the tracker names the step the run failed on and its error. It used to name the last step the failure touched, often one that never started. Steps a failed run never reached now show **Cancelled** with "The run failed before this step started", not **Failed**.
- **Sessions & Runs**: a Cursor session's cost is now what Cursor bills, Cursor's token rate on Teams plans included, instead of the models' token price alone, which read low on most Cursor sessions since Cursor's Router. Past Cursor sessions are corrected on upgrade.
- **Sessions & Runs**: Cursor sessions get their usage and cost when the Cursor login owns its team, or a Cursor model bills a moment after it answers; they were left without either. A session's usage is now matched to the chats it ran, its subagents' included, so two sessions of one login no longer count the same usage. Cursor sessions of the last 60 days that have no usage are priced from what Cursor billed in the background, starting 15 minutes after the upgrade.
- **Sessions & Runs**: restoring a suspended Cursor session resumes the agent's own chat. After the agent had used a subagent, the restore resumed the subagent's chat instead.
- **Companies & projects**: in a company with no worker limit, the **Workers** page no longer says that an empty **Max at once** means all of the company's workers. It shows the number such a project runs at most (4 unless the deployment changes it), and greys out **Priority** and **Guaranteed workers**, which decide nothing without a limit, saying why. A project's settings show the same number and the same note.

## [1.26.0] - 2026-12-07

### Added
- **Companies & projects**: where we host, a company has a **Workers** page (sidebar, Monitoring) for every member: each project's priority, guaranteed workers and maximum, which a company admin edits in place and saves together, what is waiting for a worker in the order it will start and why (a session a person opened says who waits for it), and what each busy worker runs. A session of a project you cannot open shows as "Another project". While sessions wait, the Projects page says how many and for how long, and marks the projects they wait in.
- **Companies & projects**: where we host, each project has a **Priority**, High, Normal or Low. A worker that frees up goes first to a project where someone waits on an agent session they opened, then to one whose session has waited more than an hour, then by priority, then to the longest wait. A project below its guarantee still gets its own workers first. For operators, `SESSION_MAX_WAIT_MINUTES` (default 60) sets that hour.
- **Settings**: where we host, a project's **Queue order** decides which of its waiting sessions gets the next worker it receives: Oldest work first (new projects), Furthest along first on the board, Task priority first, or Order of arrival (existing projects keep it). Anyone who can edit the project sets it. A session someone opened, and one waiting more than an hour, still go first, and moving a waiting task or changing its priority reorders at once.
- **Companies & projects**: on the **Workers** page, anyone who can edit a project can **Move to top** one of its waiting sessions, ahead of the project's other sessions but not of other projects.
- **Companies & projects**: where we host, once sessions have waited 5 minutes because every worker of the company is busy, the Workers page, the Projects page and the waiting session's page suggest adding workers: an admin is taken to the Workers field (or to Billing on the free trial, or to AWS Marketplace), anyone else is asked to ask an admin. Never for a project at its own maximum or workers guaranteed elsewhere; hidden, it stays hidden for 7 days. For operators, `SESSION_ADD_WORKERS_PROMPT_MINUTES` (default 5) sets the wait.
- **Sessions & Runs**: where we host, a session waiting for a worker says why (every worker busy, the project at its maximum, or the free workers guaranteed to other projects) and its place in line, on the session page, the run page and the task's card.
- **Inbox**: Flow now tells you in the app when something needs you or happened to your work. The **Inbox** item at the top of the sidebar, with the unread count also in the browser tab, lists a step waiting for your decision, a run paused on a login, an agent login or connection to renew, join requests (admins), your runs that failed, finished, were cancelled or hit a quota, tasks assigned to you or your team, comments on your tasks, and changes to your teams, role and sessions, across every workspace. Items that need an action resolve themselves for everyone once anyone handles them, and repeats collapse into one. Choose what you get on **Profile → Notifications**, or mute a project. Your own agent reads the Inbox with the new `list_my_notifications` MCP tool. No new email is sent.
- **Integrations**: a workflow step can call Google APIs as a service account in your Google Cloud project, with no key stored anywhere. Pick **Connect → Google Cloud** on a project's Integrations page, point a Workload Identity pool at the issuer it shows, add a role (the service account, its provider and its scopes), run the generated binding command and press **Verify**. Attach the role to steps under **Cloud roles** in the builder (`google_role_ids` and `base_google_role_ids` over the API and MCP, the new `list_google_roles` MCP tool); the step gets a token of an hour at most from `aixle-google-token --role <name>`. The page and the guide say which tasks a service account cannot do (mail, invitations, Meet links, files outside a Shared drive). Works on self-hosted runners too.
- **Integrations**: a workflow step can call Azure as an Entra app registration or user-assigned managed identity of yours, with no client secret or certificate stored anywhere. Pick **Connect → Azure Cloud** on a project's Integrations page, add a role (tenant ID, client ID, optionally a subscription), run the generated `az … federated-credential create` command and press **Verify**, which shows what the identity may do: the subscriptions it sees, its role assignments with the actions each role allows, and its Microsoft Graph application permissions. Attach the role under **Cloud roles** in the builder (`azure_role_ids` and `base_azure_role_ids` over the API and MCP, the new `list_azure_roles` MCP tool). In the step, `aixle-azure-token --role <name>` prints an access token for Resource Manager, Graph (`--resource graph`), Storage or Key Vault, and `--env` sets the workload identity variables the Azure SDKs, Terraform and `az` read. Draft test runs use a role only when it allows them. Works on self-hosted runners too.
- **Integrations**: an exported project sends Aixle Insights, at the end of each session, what its agents' telemetry leaves out: the model replies the proxy logs with their body (`aixle_flow.http_log`: Grok's with the cost xAI reports, Kiro's with the credits of each call, Codex's), and Antigravity's and Kiro's transcripts (`aixle_flow.transcript`: Antigravity's token counts, Kiro's session cost). A Copilot CLI session's last turn reaches Insights too: cleanup stops the CLI, which then sends the turn's telemetry it held until the turn ended.
- **Sign-in & onboarding**: where anyone may sign up, someone already in a workspace (for example, invited into a client's) can create one for their own email domain while that domain has none, through the signup page and its emailed link. The new workspace opens straight away, and the workspaces they are already in stay as they are.
- **Admin**: a feature flag declared `scope: project` takes overrides per project, beside the overrides per company. A super admin sets, audits and removes them on `/admin/feature_flags`. A project's override wins over its company's, on or off. Client flags answer for the current project on project pages, and "Turn off everywhere" removes the project overrides too. No shipped flag is project-scoped yet.
- Runners: a Coder runner can keep its workspace warm between sessions, so a session skips the workspace build and the install of `aixle-runner`. Its **Reuse policy** offers **Reset** (the default for a new runner: the workspace stays, and what Aixle created on it, the workspace and cache volumes included, is removed), **Reuse** (the workspace keeps the checkouts and caches earlier sessions left) and **Fresh** (a new workspace every session, as before), with what each costs. A failed session is followed by a reset, changing the policy deletes the runner's idle workspaces, and the runner list shows the idle ones. An idle workspace keeps costing in Coder until it is deleted. Existing Coder runners stay Fresh.

### Changed
- **Sign-in & onboarding**: a sign-in that finds no workspace to let you in now says why, workspace by workspace, instead of "Your account is pending approval": an invitation not yet accepted (and until when its link works, or that it expired), a request to join that an administrator has not approved, or access suspended or removed. Where your domain has no workspace yet and anyone may sign up, it offers to create one. A wrong password still learns nothing.
- **Settings**: where we host, a project's workers are two numbers, set by a company admin on the company's **Workers** page and shown in the project's settings. **Guaranteed workers** are kept for the project, as a reservation was. **Max at once** caps how many sessions it runs at once and takes nothing from the other projects, so any project can have one whatever the others are guaranteed. A guaranteed project runs above its guarantee while other workers are free, and a project with nothing set can use every worker the company has instead of 4. An existing reservation becomes both numbers, so nothing changes until you change it. Self-hosted and AWS Marketplace installations keep one number. For operators, the migration marks each copied project limit for review in the admin's **Session concurrency limits**.
- **Integrations**: anyone who can write to a project now connects Cloud access and adds, edits, verifies and removes its AWS, Google Cloud and Azure roles, as with the project's other integrations. Before, only the project's owner or a company admin could.
- **Integrations**: AWS roles and Google Cloud roles now live in one project integration, **Cloud access (OIDC)**, with one issuer that every cloud of the project trusts. The Connect menu has an entry per cloud that opens its tab in the Cloud access dialog, and the builder has one **Cloud roles** picker instead of one per cloud. Each tab now says that what a role can do is granted in the cloud, not by its trust, with an example grant command for the role. An existing AWS connection becomes Cloud access with the same issuer, so AWS trust policies keep working.
- **Integrations**: a step's AWS role profiles call `/workspace/.aixle/bin/aixle-aws-creds`, which the platform writes when the step starts, so a role works on a self-hosted runner whose agent image is older than the platform.
- **Integrations**: what Aixle Insights fails to take is sent again for about four hours, and a rate limit is waited out for up to a day; then the batch counts as not accepted in the project's Insights dialog. What Insights refuses is never sent again. `INSIGHTS_RESEND` is gone: operators can drop it from the environment.
- Runners: a new `manual` runner's reuse policy defaults to **Reset** instead of **Reuse**: after every session its workspace and cache volumes are removed. Existing runners keep their policy.
- Runners: for operators, `flow-runner-relay` needs `RUNNER_RELAY_GATEWAY_URL`, the runner gateway's in-cluster address (`http://runner-gateway:4003`), and does not start without it. The relay can now stream the runners' callback proxy, so a long answer no longer holds a gateway thread, once the ingress sends `/runner/v1/proxy/` to the relay; until then the gateway keeps forwarding it.

### Fixed
- **Sign-in & onboarding**: a space typed by accident before or after the email address no longer makes the password sign-in refuse a right password, on the login page and on the administrator sign-in.
- **Integrations**: a link pasted into a Microsoft Teams message that Teams shows as its page's title keeps its address. A run the message starts, its card on the board, and `chat_read_thread` see the title followed by the address in brackets, where before they got the title alone.
- **Sessions & Runs**: a Claude Code step no longer waits 30 minutes on "Managed settings require approval" when the Claude organization's managed settings set a telemetry endpoint, a proxy or a base URL. A Team or Enterprise claude.ai login applies them without the dialog again: Flow's token refresh had dropped the plan Claude Code reads from the login, and now keeps it. On any other login the step fails at once and names the dialog.
- **Sessions & Runs**: an agent's telemetry that reached Flow's collector while Flow was down or overloaded is sent again by the agent. The collector answered 500, which OpenTelemetry exporters do not retry, so the batch, and the usage it carried, was lost. A batch Flow refuses (an unknown session) is answered 400.
- **Triggers & gates**: an email trigger's replies show how their delivery went. SES had never matched its delivery events to a reply, so every reply read **Sent**, and bounces and spam reports never paused replies. Recent emails now marks a reply **Bounced** when any recipient was refused and names that recipient with the receiving server's reason, lists the copied recipients, and shows a bounce report that reached the address as **Bounce report** with the recipient, the reason and the reply's run. An address SES refuses because an earlier reply to it bounced is named too, and counts toward no pause.
- **Integrations**: connecting Microsoft Teams for one project asks for the Microsoft 365 organization, by its domain or tenant id. One the company already approved connects the project at once, with no new administrator approval, now also when the company has approved several organizations; and a project can add a further organization. Leave it empty, or name a new one, to get an approval link as before. The page no longer names the organization the company approved.
- **Company settings**: a company whose workers drop below what its projects reserve (the number was lowered, or the company is back on the free trial's one worker) no longer leaves every project without a reservation unable to start a session. The reservations are paused until they fit again: every project shares the company's workers, and a reserved number only caps its own project. The company's and each project's settings say so, and nothing you set is changed. For operators, the queue health check now logs such a company instead of raising an alert.

## [1.25.0] - 2026-12-04

### Added
- **Integrations**: Azure DevOps can be connected through your own Microsoft Entra app. Register an app in your directory, add a federated credential that trusts your Flow address (`https://<your Flow address>/oidc/azure-devops`), and an Azure DevOps administrator runs a generated script once. No secret, certificate or personal access token is stored and Aixle never receives an administrator credential; deleting the credential or the app stops Flow from signing in (a token already issued lasts up to about an hour). An organization connected through Aixle's app can move to your own. Offered wherever Flow is reachable over public HTTPS, with nothing for an operator to configure.
- **Workflows**: a session of a workflow can run on its own runner. Pick a **Runner** in the session's editor in the workflow builder, to run one session on a machine in your network and the others hosted. A runner on a session beats the one picked when a run starts. Each session of a run page shows where it ran, and a retry runs on the same runner. Needs external runners enabled for the company.
- **Workflows**: trackers are chosen per session. A workflow (its **Base resources** tab) and a workflow step can attach trackers (the builder's **Trackers** list, `tracker_ids` and `base_tracker_ids` over the API and MCP, the new `list_trackers` MCP tool), and a new session picks them in its form, which preselects the project's primary tracker only. A session gets only the trackers in its set: the ones attached, plus the tracker that started the run. The `tracker_*` tools and `tracker_list` work only with that set, and a handle outside it is refused as "not attached to this session". The primary tracker is the default only when it is in the set, and read-only stays a property of the tracker.
- **Integrations**: an agent can mention people in Microsoft Teams and Slack replies, so they are notified. `chat_read_thread` gives each message's author id in `user_id` (a Teams user's Microsoft Entra object id, a Slack user id), and `chat_post_message` takes those ids in `mentions`, or `mention_thread_starter: true` for whoever started the thread. In Teams only people in the conversation can be mentioned. A run started from a chat message also tells the agent its sender's id.
- **Integrations**: an Azure DevOps connection's Azure projects are added and removed in place with **Edit connection** on its row, without connecting again. A project the organization has not approved yet is approved there: on Aixle's app by an administrator signing in with Microsoft or with their token, on your own Entra app by running its setup script for the project; a project that repositories or enabled Boards triggers still use is not removed, and the message names them. The row lists every project the connection covers, the identity it acts as and what agents may do, and the dialog says what Azure granted and whether each project's Service Hooks are in place.
- **Integrations**: one Slack workspace or Microsoft 365 tenant can be connected to several projects of a company — staging, UAT and production each with their own channels on one workspace. A channel is bound to the project it is connected from (or stays company-wide), so only that project's triggers listen there and only its agents post there. Connecting a workspace for a second project reuses the existing bot token (Slack) or the tenant's existing approval (Teams), with no reinstall or fresh Microsoft 365 admin sign-in; only a brand-new tenant for the company still needs the admin.
- **Workflows**: a **Board supervision** tool group (`board_list_activity`, `board_get_task_analytics`, `board_get_task_runs`) lets a workflow read the board's activity feed, a task's Analytics and its workflow runs, so a process review can see which tasks reached Done, how long each stage took and what it cost. **Session supervision** gets `session_log_full`, which saves a finished session's whole log to a file in the workspace, and `session_log` can read up to 2000 lines. The personal MCP server gets `get_session_log_full`, which returns the whole log as a 15-minute download link.

### Changed
- **Workflows**: **an interactive or API session that passes no `tracker_ids` has no trackers**, so its `tracker_*` tools find none. API clients and saved integrations that start sessions with tracker tools must send `tracker_ids` (`POST /api/v1/terminal_sessions`). A migration attaches to each existing workflow that has tracker tools (or inherits every project resource) every attached tracker of its project, and gives the running, queued and suspended sessions the same, so existing workflows keep working. A tracker connected after the deploy is not usable by existing workflows until it is attached.
- **Repositories**: an Azure DevOps repository is shown as `Repository (Project)` instead of its `azure_devops:organization/project/repository` identifier, in pickers, triggers, sessions and tool output.
- **Docs**: search engines are asked to index only the documentation, the changelog and the template catalog, and only on the hosted product. Every other page, the landing page and sign-in included, answers with `X-Robots-Tag: noindex`. A self-hosted or AWS Marketplace installation answers with it on every page.
- **Wrappers**: on Kubernetes with `K8S_AGENTS_NODE_POOL` set, custom tool runs schedule on the agent node pool too, like agent sessions, instead of on the nodes that run the platform.

### Fixed
- **Integrations**: granting Microsoft Teams file access no longer fails with `AADSTS650052` in a Microsoft 365 tenant that has no Azure DevOps. The admin-consent request is now scoped to Microsoft Graph, so it no longer asks for the Azure DevOps permission that the shared app registration also carries. Azure DevOps access is still requested only when connecting Azure DevOps.
- **Integrations**: an Azure DevOps connection is named after its organization and its project, or the number of projects it covers, instead of the organization and a bare slash (`contoso/`). An existing connection takes the new name at its next **Test connection**.
- **Integrations**: connecting Azure DevOps projects in an organization that Aixle's application is already in (another company's connection, or an earlier attempt) adds the application to those projects, instead of failing every time with "cannot read the chosen projects yet". When Azure refuses, the dialog shows Azure's reason and how to add the application by hand, and a failed attempt no longer approves the project for the next one.
- **Sessions & Runs**: the Running status filter no longer lists workflow runs whose row reads Queued (a step waiting for a session slot), and the Queued filter no longer lists a run that has another step still working. Over MCP, `list_workflow_runs` with `state` `running` or `queued` is fixed the same way.
- **Triggers & gates**: an email trigger's filter compares the email's fields without regard to case, and the subject without `Re:`, `Fwd:` and the like, so the replies of a thread pass the filter its first email passed. A later email of a thread lands on the thread's card as a comment. Recent emails tells an email that started a run (linked, a follow-up run included) from one that joined a running run, one the filter left out and one whose run did not start, where all four read "Accepted". `email.json` lists each attachment's size and content type.
- **Triggers & gates**: a run an email or a chat message started no longer tells the agent to answer with `email_reply` or `chat_post_message`, or to read the thread with `email_read_thread` or `chat_read_thread`, when the step does not have that tool. The agent is told instead that nothing it writes reaches the sender or the thread.
- The `flow-web` image runs Rack 3.2.9, Puma 8.1.4 and jwt 3.3.2. Rack 3.2.9 fixes five
  advisories (among them GHSA-58mf-c3jj-277p, a multipart upload that ties up the server by
  naming unknown charsets), and now rejects a multipart request whose `Content-Type` boundary
  is not a well-formed parameter. Puma 8.1.3 fixes five advisories (among them
  GHSA-w67v-xw8r-x55m, a request path that slips past a proxy's URL rules), and 8.1.4 answers
  `400` to a request that carries both `Content-Length` and `Transfer-Encoding`. jwt 3.3.2
  rejects a token whose `exp` or `nbf` is not a number (GHSA-gp6v-qjfx-hrxc).
- **Sessions & Runs**: a Cursor CLI session gets its task only once it has connected to
  Flow's tools, so its board, Slack and session tools no longer answer "Tool not found"
  for the whole turn. A session whose CLI does not connect within the MCP startup timeout
  (`AGENT_MCP_STARTUP_TIMEOUT_MS`, 90 s) fails at once with a message that says so.
- **Sessions & Runs**: an automatic Cursor CLI session that ends its turn without
  `finish_session` is reminded to finish or continue, as Kiro, Copilot CLI and
  Antigravity CLI sessions are, and fails after the third reminder instead of waiting
  30 minutes for the no-output watchdog.
- **Sessions & Runs**: a Cursor CLI agent may chain `rm` with other commands
  (`rm -f x && curl …`): Cursor refused the whole command, a download included.

## [1.24.0] - 2026-12-03

### Added
- `flow-web`, `flow-otlp-ingest` and `flow-runner-relay` are published for `linux/arm64` as well as `linux/amd64`, so every image a release publishes runs natively on arm64 hosts (AWS Graviton, Apple silicon) instead of under emulation.
- **Admin**: the dashboard, in the admin and at `/dashboard`, keeps its period, search, filters and sort in the page's URL, so a reload shows the same view and a copied link opens it for someone else.
- **Sign-in & onboarding**: behind the `product_tour` flag, new members land on a Getting started page after
  onboarding (connect an agent, take the product tour, browse templates, build with AI or set up Personal
  MCP) until they finish or skip their tour. The tour installs the Hello Flow starter template, switches on
  its trigger and runs it from the board: the member adds a card named after a company, drags it to
  Researching and follows the run to the one-page profile. Viewers get a short tour of projects, the board
  and Sessions & Runs. Until an agent is connected the tour, Browse templates and Build with AI wait
  for one; Personal MCP does not. Closing a tour step pauses the tour: **Continue tour** on Getting
  started or **Continue product tour** in the user menu picks it up at the same step, and **I'll
  explore on my own** on Getting started turns it down for good. **Start product tour** in the user
  menu starts it again. Members who finished onboarding before this release count as having seen the tour.
- **Docs**: the app links the documentation portal: a **Docs** link in the footer of every page, next to the legal links (also on installations that publish no legal pages), and a **Docs** item in the **Library** group of the All Projects sidebar. Both open `/docs` in a new tab.
- Runners: a runner can run its sessions on Coder workspaces. **New runner → Coder** is offered where an active Coder integration is connected to the project or company-wide. For each session the platform takes a free workspace of the integration's pool, or creates one from its default template, installs `aixle-runner` on it, and deletes the workspace after the session. A Coder runner's page lists its workspaces under **Environments**, each with its state, its session and a link to it in Coder, and **Rebuild** or **Revoke** deletes one. A Coder integration that a runner uses cannot be removed; the refusal names the runners.

### Changed
- **Sessions & Runs**: agent CLIs raised to Claude Code 2.1.334, Codex 0.173.0,
  Cursor CLI 2026.12.02-5c6ebdc, Grok 1.0.98, Antigravity CLI 1.5.22, Kiro CLI 3.8.1
  and Copilot CLI 1.0.119. Cursor CLI and Grok logins stay plain bearer tokens: both
  CLIs can now bind a login to a key on the login machine when their vendor switches it
  on, and such a login could not be refreshed in a session. More quota stops fail the
  step with the CLI's own message instead of waiting for the no-output watchdog: a Codex
  API key, project or organization spend limit and an empty workspace, a Grok plan's
  credit limit or spending cap, a Kiro hourly, daily or weekly limit, and an empty
  prepaid wallet in Antigravity CLI. A Cursor session back at its sign-in screen, and
  a refused Grok API key, are reported as a failed login. Claude Code, Codex and
  Antigravity CLI keep `finish_session` in the agent's tool list even when a project
  has enough MCP tools for the CLI to hide them behind a tool search, so an automatic
  run can always end itself. Gemini CLI stays at 0.60.0: 0.72.0 still stops `--yolo`
  at a prompt when the agent edits a build file or runs a workspace script.
- **Company settings**: the number of workers on **Settings → General** has its own **Save workers** button, and where workers are billed it asks you to confirm the change first, since it changes your bill. Saving branding, pressing Enter in the field, or leaving the page no longer saves a changed worker count, and each change is recorded in the audit trail.
- **Aixle Builder**: **Build with AI** in the sidebar is disabled, with "Connect an agent first", until you have connected an agent of your own.
- Local development: the Docker Compose `temporal` service is now the Temporal CLI dev server (`temporalio/temporal` 1.10.1), which keeps its data in the `temporal_data` volume instead of the `temporal` databases in PostgreSQL, because `temporalio/auto-setup` is no longer published. Port 7233, the `default` namespace and the Temporal UI are unchanged. Workflow history from before the switch is not carried over; the worker recreates the schedules on start. The old `temporal` and `temporal_visibility` databases can be dropped.
- Local development: `make setup` pulls the agent images that the newest release in the checkout's history published to GHCR, instead of building them, and builds them only when the pull fails. `make pull-agents` fetches them again (`VERSION=X.Y.Z` for another release). To run changes to the images or their CLI pins made since that release, build from the checkout with `make build-agents`.

### Removed
- **Workflows**: the integrations backfill rake tasks and service are removed. Existing workflows and sessions got their integrations once, from the data migration at the deploy of the release that added them, and no second run will be done.

### Fixed
- **Integrations**: the `flow-web` image ships the Coder CLI v2.34.22 instead of v2.34.5. It carries every
  security fix Coder has published for the 2.34 line, among them GHSA-6g9g-vmp7-r45p (a session-token leak in
  `coder open app`) and GHSA-9c6q-59rp-6fcm (an SSH hostname prefix that matches every host in
  `coder config-ssh`). Self-hosted installations: rebuild the image or upgrade to this release.
- The `flow-web` image ships websocket-driver 0.9.2, which fixes three advisories in 0.8.2 in the
  server side of the app's live updates (among them the critical GHSA-pf93-24xc-xgxc). WebSocket
  handshakes of the draft-75 and draft-76 protocols, which no browser has used since 2012, are now
  refused.
- **Sessions & Runs**: the agent images ship mitmproxy 12.2.2, which fixes three advisories in
  11.0.2 (CVE-2025-23217, CVE-2026-40606 and GHSA-63cx-g855-hvv4). The proxy logs each agent
  session's requests and refreshes its tokens. Self-hosted installations: pull the new agent images.
- **Sessions & Runs**: on Kubernetes, a session no longer fails with "Pod failed to start within 60s"
  while its node pulls a new agent image for the first time, as after a deploy. Pulling the image has
  its own budget, `K8S_IMAGE_PULL_TIMEOUT` (240 seconds), and `K8S_READY_TIMEOUT` starts once the
  container exists. A pod that still fails says why, such as `(ImagePullBackOff: …)`, and an image
  name that can never be pulled fails at once.
- **Workflows**: the model pickers offer the Kiro CLI models the account has today, such as Amazon Ergo (`amazon-ergo`), within a day of Kiro adding them and without signing in to Kiro again. They used to list only the models the account had at its last Kiro login or interactive session.

## [1.23.0] - 2026-12-01

### Added
- **Tasks**: the **Analytics** tab of a board task has a **Tools** section: the platform tools its agents called, with calls, failures and duration, in total and for each workflow and step. Only calls from this release on are counted, and only the tool name and the counts are kept, never the arguments or the result.
- **Tasks**: a board task lists the pull requests its agents opened with `pull_request_create` in a **Pull requests** section of its side panel, each with its repository and number, title, link and the workflow it came from, next to those a pull request trigger linked to it. Pull requests agents opened before this release are linked to their tasks by a migration.
- **Triggers & gates**: a workflow can start from an email. An **Email** trigger gets its own random, unguessable address on `in.flow.aixle.com`; each email thread gets one card, the run gets the email in `/workspace/assets/email.json` and its attachments as input assets, and a step given the new `email_reply` and `email_read_thread` tools answers in the thread. **Who can send** is anyone, the project's members, or a list of addresses and domains (only senders that pass DMARC count), and **Recent emails** shows what each email started or why it was dropped.
- **Triggers & gates**: for operators, email triggers stay greyed out until `INBOUND_EMAIL_DOMAIN` is set, with mail arriving through Amazon SES (`INBOUND_EMAIL_QUEUE_URL`, `INBOUND_EMAIL_BUCKET`) or posted by your own mail server to `/webhooks/email/raw` (`INBOUND_EMAIL_INGRESS=raw`, `INBOUND_EMAIL_RAW_TOKEN`, `INBOUND_EMAIL_TRUSTED_AUTHSERV_ID`). Replies go through `MAILER_*` unless `EMAIL_REPLY_SMTP_*` is set. See `docs/reference/configuration.md`.

### Changed
- Runners: the platform now recommends `aixle-runner` 0.6.1 and pins its `linux-amd64` and `linux-arm64` binaries of [runner-v0.6.1](https://github.com/AixleHQ/flow/releases/tag/runner-v0.6.1) by their SHA-256. It fixes two volume bugs: after a Docker restart the runner no longer reports `volume_not_owned` and drops the workspace and cache volumes ([#915](https://github.com/AixleHQ/flow/pull/915)), and a machine that unregisters itself removes its workspace and cache volumes ([#918](https://github.com/AixleHQ/flow/pull/918)). Machines update themselves unless they opted out; the Docker variant does not update itself.
- **Admin**: operators (super admins) are managed from the console only. `/admin` → **Users** no longer lists them or has a **Super admin** box, an operator has no page there, and nobody can change, sign out, impersonate or delete an operator, or set up their authentication codes, from `/admin`. Add one with `bin/rails runner 'a = Auth::OperatorAccounts.add!(email: "<address>", name: "<name>"); puts a.password, a.totp_uri'`, which prints their password and codes once, and remove one with `bin/rails runner 'Auth::OperatorAccounts.remove!(email: "<address>")'`. See `docs/operations/operator-accounts.md`.
- **Tasks**: a task card on the board shows at most 300 characters of a long title, with the full title on hover. The title itself is not limited.
- **Secrets & Variables**: an agent with a secret attached is told, at the top of its list of secrets and again with each value it reads, to use a secret's value only in the command that needs it and never to post it — not in a board comment or task, a pull request, an issue, a chat message, a commit, a file or the terminal — and to write the secret's name instead.
- **Integrations**: the GitHub, GitLab and Bitbucket tokens an agent gets to act as a person come with the same rule: use the token only in the command that needs it and never post it anywhere.

### Removed
- **Admin**: `bin/rails admin:totp`. Set up an operator's codes from the console: `bin/rails runner 'puts Auth::OperatorTotp.provision!(User.find_by!(email: "<operator address>"))'` prints the `otpauth://` URI to add to the authenticator app. See `docs/operations/operator-accounts.md`.

### Fixed
- **Members**: removing someone from a company, suspending or deleting a user in `/admin`, and signing out of other browsers close the live connection of the pages they still have open, so those pages stop receiving live updates at once. Before, an open page kept receiving them until it was reloaded.
- **Sessions & Runs**: the app calls a workflow's steps sessions everywhere, as the workflow builder already did. The counter under a run's name reads `2/3 sessions` instead of `2/3 steps`, a workflow session's page reads `Session 2 of 3 · Workflow session`, and the session lists, usage, the run page and run options, the board's run timeline, the workflow catalog, templates, version history, workflow resources and the AWS role screens say session where they said step. A session's checklist items stay steps.
- **Sessions & Runs**: a session that waited for a free machine on a runner no longer keeps showing "Waiting for a free machine on runner …" once it runs, or after it is cancelled or stopped while waiting. A real launch error is still shown.

## [1.22.0] - 2026-12-01

### Added
- **Sign-in & onboarding**: the hosted product publishes its list of subprocessors at `/legal/subprocessors`, the page Section 7.3 of the Data Processing Addendum points to. It is public, listed on `/legal` and linked from the legal pages' footer.
- **Profile**: the personal MCP server serves its four guides (setting up a project, building a workflow, writing a step, publishing a template) as skills, `skill://setup-project/SKILL.md` and so on, which your agent loads when a task calls for one. Claude Code also lists them as commands (`/flow:setup-project`), and Codex reads them as resources. The server's instructions point the agent at these skills rather than at prompts, which it cannot run.
- **Profile**: three personal MCP commands that fetch live data with your access before your agent starts: `debug_run` loads a run's steps, errors and the failing step's log and asks why it failed (`/flow:debug_run 4821` in Claude Code), `review_workflow` loads a workflow and its validation and asks for a review, with changes proposed as a draft, and `my_tasks` lists the board tasks assigned to you and asks what to pick up next. Codex does not show prompts, so the commands are not available there.
- **Admin**: every change an operator makes in `/admin` is recorded — what they created, changed, deleted or started (impersonations included), the fields a change touched (passwords, tokens and other secrets masked), and their sign-ins, refused ones included. Opening a page that shows a customer's data — a terminal session, a session log, tool results, credentials, config items, assets — is recorded too, and so is downloading a file from one; other pages only looked at are not. **Operator actions** in `/admin` lists it with the company each action concerns, has filters for operator, company, days and text, and is linked from each operator's and company's page. What an operator does in the app while impersonating someone is not recorded there; the impersonation itself is, and each request made while impersonating names the operator in the request log (`impersonator=`).
- **Tasks**: a workflow step can archive a board task, or unarchive it, with the new `board_archive_task` tool. Like the other board tools it must be attached to the step or its workflow; the board's activity feed shows the archive as the agent's.

### Changed
- **Admin**: signing in to `/admin` takes a 6-digit code from an authenticator app as well as the password, and operators sign in at `/admin/login` only: `/login` refuses them like an unknown address. An operator's codes are set up by another operator on the operator's page in `/admin` (**Authentication codes**). Operator sessions and impersonations open at the upgrade end. **After upgrading, set up the codes of the first operator from the console**, since nobody can sign in to `/admin` before that: `bin/rails admin:totp EMAIL=<operator address>`; it prints a QR code to scan. See `docs/operations/operator-accounts.md`.
- **Triggers & gates**: **Trigger type** lists every kind of trigger. A kind the project cannot use yet is greyed out and says what to set up and where: Slack or Microsoft Teams for **Chat message**, a tracker for **Task tracker event**, a repository on a code host for **Pull request**. Before, the tracker and pull request kinds were left out until the project had one.
- **Integrations**: the ten deprecated Azure DevOps pull request tools are replaced by their `pull_request_*` tools: a migration gives every workflow, step and unfinished session that had one its replacement, and the agent of an Azure DevOps pull request trigger is pointed at `pull_request_get`, `pull_request_list_comments` and `pull_request_add_comment`. Azure DevOps connections attached to a workflow or a step before they left the Integrations list are detached; a session reaches a connection through its repositories. Step instructions and skills that name a removed tool should name its replacement.
- Fonts are served by Flow itself: no page, error page or admin screen loads anything from Google Fonts any more, so visitors' browsers no longer send their IP address to Google. Emails no longer link a web font and use the system font stack. For operators: the Content Security Policy's `font-src` and `style-src` allow only this origin and the asset host (`font-src` also `data:`), no longer any HTTPS host.

### Removed
- **Profile**: the personal MCP server's guide prompts. Each guide is now a skill: `setup_project` is `skill://setup-project/SKILL.md` (`/flow:setup-project` in Claude Code), `build_workflow` is `build-workflow`, `author_step` is `author-step` and `publish_template` is `publish-template`. `tool_catalog` stays.
- **Integrations**: ten Azure DevOps pull request tools, replaced by the `pull_request_*` tools: `azure_devops_list_pull_requests`, `azure_devops_get_pull_request`, `azure_devops_get_pull_request_changes`, `azure_devops_create_pull_request`, `azure_devops_update_pull_request`, `azure_devops_list_pull_request_threads`, `azure_devops_create_pull_request_thread`, `azure_devops_reply_pull_request_thread`, `azure_devops_complete_pull_request` and `azure_devops_vote_pull_request`. The votes "approve with suggestions" and "reject" are no longer offered.

### Fixed
- **Aixle Builder**: a builder session opens with the agent asking what you want to automate, instead of an empty prompt.
- **Sessions & Runs**: an interactive session's terminal opens on the agent, without the shell command that launched it above.
- **Settings**: deleting a project deletes its sessions too, with their logs and recordings. A running session is stopped, and the sessions go in a daily cleanup once their containers are gone. Before, the sessions stayed with no project and no way to delete them; a migration marks those, and every other session with no project except logins, for the same cleanup.
- **Repositories**: when GitHub refuses a connection a repository it lists, such as a classic token in an organization that has turned classic tokens off, the **Source branch** field shows GitHub's reason instead of staying empty, and the repository is refused when added instead of failing at the first session's clone.

## [1.21.0] - 2026-11-30

### Added
- **Workflows**: integrations are chosen per session. A workflow and a workflow step can attach Coder, Slack and Teams integrations (the builder's **Integrations** list, `integration_ids` and `base_integration_ids` over the API and MCP, the new `list_integrations` MCP tool), and a new session picks them in its form. A session gets only the integrations in its set: the ones attached, those of its repositories, and the Slack or Teams install or tracker that started it. The agent is told them (name, provider, id) and passes the id as `integration_id` to the Coder, Slack and Teams tools; a tool called with an id outside the set is refused.
- **Integrations**: several Coder integrations can be connected in one project or company, including the same account twice. The Coder default template (chosen from the templates the token can see) and the machine name prefix (prefilled from the project's name) are now required; integrations connected before keep working and show what they lack until their next settings save. A workspace belongs to a pool when it is named `<prefix>-<suffix>`; the new `bin/rails coder:audit_pools` lists, before release, the workspaces that would leave a pool.
- Runners: **Add machine** shows one command per tab. **Docker** (the default) is a single `docker run` that registers the machine on its first start, keeps nothing and unregisters the machine when it stops, with boxes for a private registry and for keeping the registration in a volume or a directory. **Linux service** is one `curl … | sudo sh` line that runs the platform's new public `machine-install.sh`, which checks the binary's SHA-256 before it runs it. Removal and the step-by-step install are collapsed sections. The Docker command needs Docker 26 or later, or the directory box on older Docker. The platform now recommends `aixle-runner` 0.6.0 and pins the `linux-amd64` and `linux-arm64` binaries of [runner-v0.6.0](https://github.com/AixleHQ/flow/releases/tag/runner-v0.6.0) by their SHA-256. No minimum runner version: older runners keep working.
- **Triggers & gates**: a Slack button can start a workflow. Agents post buttons with `chat_post_message` (`actions` blocks with `button` elements), and a **Chat** trigger set to start on **a button click** runs when someone clicks a button whose `action_id` it names. The run gets who clicked (their Slack id and linked Aixle account), the button's `action_id`, label and value, and the run that posted the button. By default only people linked to someone who can open the project can click, and the first click that starts a run replaces the buttons with who chose what. A click reaches only the project whose run posted the message. Slack only; Microsoft Teams cards stay without clickable actions.
- **Tasks**: a card's Assets tab has a drop zone that takes several files at once, dropped or picked, so many files can be attached to a card in one go.
- **Tasks**: each run in a task's **Runs** tab shows how long it took, next to when it started.
- **Assets**: agents using personal access can open binary files, such as an Excel workbook, a PDF or an image, that a run produced, a card holds or the project keeps. `read_asset` used to refuse them; now every answer carries a `download_url` valid for 15 minutes, and a binary file comes back marked `binary: true` with no inline content.

### Changed
- **Integrations**: Azure DevOps pull requests are read, opened, commented on, reviewed and merged with the same `pull_request_*` tools as on GitHub, GitLab and Bitbucket, so a workflow written for one code host runs on the others. On Azure a review is the connection's vote, a comment id is `<thread>/<comment>`, and checks are the pull request's branch policies. Reviewers, branch policies in detail, resolving a thread, linking a work item and builds stay in the Azure DevOps tools. The ten `azure_devops_*` tools the `pull_request_*` tools replace still work, stay attached where they are, and are deprecated: a later release replaces them, so step instructions and skills that name one should name its replacement. An Azure DevOps connection is no longer offered in a workflow's, a step's or a new session's integrations: a session reaches it through its repositories, and connections attached before stay.
- **Workflows**: **an interactive or API session that passes no `integration_ids` has no integrations**, and a Coder, Slack, Teams or Azure DevOps tool is served only when its integration is in the session's set. A migration attaches to each existing workflow the integrations it reached before (the project's Coder and every Slack and Teams install the project sees) and gives the running, queued and suspended sessions the same, so existing workflows keep working. After the rollout, run `bin/rails integrations:backfill_sessions SINCE=<release start>` once to cover sessions that old pods started during it. An integration connected after the deploy is not usable by existing workflows until it is attached. `POST /api/v1/terminal_sessions` takes `integration_ids`.
- **Workflows**: a session gets a tool only when its workflow, its step or the session itself attached it. A connected integration, an attached repository or a tracker trigger no longer grants tools, and a session with no custom tool no longer gets every custom tool of the project. Only `finish_session`, `fail_session`, `list_sub_steps` and `mark_sub_step` stay automatic for every session (plus `read_tool_result` and `get_config_item` next to the tools that need them). `finish_session` and `fail_session` now work in interactive sessions. The Azure DevOps tools and `refresh_github_token` can be attached, and the tool picker has an Azure DevOps section. A migration attaches the tools each existing workflow step used to receive, so existing workflows keep working; workflows created through the builder, the API, the MCP tools or a template install must attach their tools, and sessions running at deploy lose the tools that were injected.
- **Tasks**: the task title and its status chips sit above the tabs in the task drawer and on the task page, so the title shows on every tab. The copy of the title in the drawer's top bar is gone.
- **Tasks**: a task's Details are read-only until you press a pencil icon, so text can be selected and copied without opening a field. The title and the description each have their own pencil, which turns into a green check to save and a red cross to cancel, so each can be edited and saved separately. The properties have no pencil: each one saves as soon as it is changed. In Activity, an edit names the fields it changed, and **Show changes** opens their old and new values.
- **Admin**: saving a company whose limit is now below what its projects reserve shows a warning: the limit is saved, but its projects without a reservation cannot start a session until the reservations are lowered to fit.

### Removed
- Runners: **Return to service** on a failed machine, and the rule that failed a machine after 3 failed sessions in a row. A machine now fails only for its own failure (a reset that fails, missing prerequisites on the host, a refresh token used twice); a failed session no longer takes it out of rotation, and a stale session's machine is reset instead of failed. A **Failed** machine stays so: revoke it and register the host again with **Add machine**. Its credentials stop working. A machine that was **Resetting** at the update becomes **Failed**.
- **Tasks**: the **Upload new** button in a card's Assets tab. The drop zone remains: drop files on it, or click it to select several files.

### Fixed
- **Connectors**: the agent images ship uv / uvx 0.13.4, which fixes three advisories in
  0.9.29 (among them the critical GHSA-hq85-5cpj-mr62, a compromised root in uv's bundled
  CA store). Connectors from PyPI start through this `uvx`. Self-hosted installations:
  pull the new agent images.
- **Assets**: the file drop zone, in the Assets upload dialog and on a card's Assets tab, can be reached with Tab and opens the file picker with Enter or Space.
- **Tasks**: pressing `n` or `/` while a task's drawer is open, with the cursor outside a field, no longer opens Create task over it or jumps to the board search.
- **Profile**: a Kiro login made with GitHub or Google that Kiro has revoked now asks its owner to sign in again at once. Kiro's `401` answer was retried as a passing failure for three sweeps first.
- **Sessions & Runs**: a Kiro session's cost is what the CLI recorded for that session, including sessions Kiro runs on its `GenerateAssistantResponse` API. Those were priced from the account's credit counter, which counts every other session on the account too, so agents that shared one Kiro login were each charged for all of them. After the upgrade a background job prices the sessions already recorded that way again from their stored transcripts.

## [1.20.0] - 2026-11-26

### Added
- **Integrations**: AWS. A workflow step can assume an IAM role in your AWS
  account with no access key: Flow is an OpenID Connect provider the account trusts, and the step gets
  credentials that last at most an hour through a profile in `~/.aws/config`. Connect it per project, add
  roles, check them with Verify, and attach them to steps in the builder.
- **Sessions & Runs**: a workflow run started for a board task names that task in the Sessions & Runs list and in the run's header, with a link to the task, and the list filters by task. Over MCP, `list_workflow_runs` and `get_workflow_run` return it as `task_number` and `task_title`, and `list_workflow_runs` filters by `task_number`.

### Changed
- **Integrations**: for GitHub, GitLab and Bitbucket, only connections made with the OAuth client the deployment is configured with now count. After an operator changes a provider's client id (or GitLab's endpoint), connections made with the previous client are no longer shown, handed to agents or refreshed, and people connect again (docs/operations/rotating-oauth-clients.md).

### Fixed
- **Repositories**: a session whose attached repository does not clone now fails before its agent starts,
  with git's error on the session and its run, instead of starting without the repository. Adding a GitHub
  repository through a token that can see it but not read its contents is refused with what to grant, and an
  empty repository is checked out empty instead of failing the clone.
- **Integrations**: a GitHub, GitLab or Bitbucket connect whose account lookup fails stores nothing, and a failed reconnect keeps the connection that worked.
- **Integrations**: with `GITHUB_APP_VERIFY_INSTALLATION_OWNER` on, a company can connect a GitHub organization that already has the app installed for another company: after **Configure** on GitHub, Flow asks the person to authorize the app and checks that they can see the installation. Operators add `https://<domain>/company/integrations/github_setup` to the app's Redirect URIs before turning the setting on; "Request user authorization (OAuth) during installation" is no longer needed.
- **Admin**: moving a project whose GitHub installation the source company still uses elsewhere now says the target company cannot connect that installation again while the source keeps it.
- **Sign-in & onboarding**: an email address without a dotted domain (like name@2005) is
  refused when a workspace is created or a person is invited, instead of being accepted and
  the email never arriving.

## [1.19.0] - 2026-11-25

### Added
- **Integrations**: the `pull_request_*` tools can act as a person. Pass `user_id` to `pull_request_create`,
  `_update`, `_add_comment`, `_review` or `_merge` and the pull request, comment, review or merge is that
  member's own, under the same conditions as `github_user_token_for` (a connected account and the consent for
  the project). Without it the tools act as the connection, as before.
- Runners: an interactive session can run on a runner. The new-session form no longer
  disables runners in interactive mode, and the session page has the terminal, the read-only
  view, the file panel, uploads and the IDE, as for a hosted session. A machine needs
  `aixle-runner` 0.5.0 or later for this; on an older one the session starts and its terminal
  does not open. The platform now recommends 0.5.0 and pins the `linux-amd64` and
  `linux-arm64` binaries of
  [runner-v0.5.0](https://github.com/AixleHQ/flow/releases/tag/runner-v0.5.0) by their
  SHA-256. No minimum runner version: older runners keep working.

### Changed
- **Workflows**: the `pull_request_*` tools are a tool group, **Pull requests**, that a workflow or a step can
  add or remove. Existing workflows keep them through a migration; sessions no longer get them just because
  they hold a GitHub, GitLab or Bitbucket repository, and the session context no longer tells agents to use
  them.
- **Companies & projects**: each company in the switcher on the far left is a link, so
  Cmd/Ctrl+click opens it in a new tab and leaves the current tab where it is.

## [1.18.0] - 2026-11-24

### Added
- **Workflows**: change a workflow that is in use through a draft. **Edit in draft** (or
  **Save as draft** when a Save would go live) opens a copy that you edit and test-run while
  triggers and board columns keep running the live version; **Apply** makes it live as one
  new version, **Discard draft** drops it. The personal MCP has the same flow:
  `create_workflow_draft`, `get_workflow_draft_diff`, `apply_workflow_draft`,
  `discard_workflow_draft`.
- **Sessions & Runs**: an interactive session can be suspended instead of finished, by its
  owner with **Suspend** or by the 23-hour limit, which used to finish it. Its files, each
  repository's unpushed commits and uncommitted changes, and the agent's conversation are
  kept for 30 days, and **Restore** starts a new session that picks up the same
  conversation. An interactive workflow step can be suspended too: its run waits for it, and
  **Restore** on the run page continues the same step. A suspended session holds no slot;
  its owner is emailed when it is suspended and three days before it expires. Operators: a
  workflow run may now last 40 days instead of 7.
- **Integrations**: agents can act as you on Bitbucket, as they can on GitHub and GitLab.
  Connect your Bitbucket account under **Profile → Connected accounts**, allow it per
  project, and give a step the `bitbucket_user_token` or `bitbucket_user_token_for` tool.
  Like GitLab's, the token is not limited to the session's repositories (Bitbucket cannot do
  that), and the user guide says what bounds it instead. Commits use your primary confirmed
  Bitbucket email, and disconnecting cannot revoke the grant at Bitbucket. The operator
  registers a Bitbucket OAuth client with the callback `<PROTOCOL>://<DOMAIN>/oauth/callback`
  and sets `BITBUCKET_OAUTH_CLIENT_ID` and `BITBUCKET_OAUTH_CLIENT_SECRET`.

### Changed
- **Company settings**: a self-hosted installation bought through AWS Marketplace
  reports its usage under the dimension `worker_minute`, the same word as the SaaS
  product, instead of `queue_minute`. Operators: from this version an installation meters
  only against the new self-hosted listing; an installation subscribed to the first listing
  (dimension `queue_minute`) keeps running and reports no usage once upgraded.
- **Profile**: the consent switches on **Connected accounts** now refuse a request that names
  no switch, an unknown field, or a value that is not true or false, for every provider.
- **Companies & projects**: every page of a company carries it in its address,
  `/company/<company>/…`, so a link to a project, a workflow or any company page opens in
  the right company, and two tabs can stay on two companies. Links from before keep
  working and open in the project's company, or in the one you used last. A company's short
  name in the address comes from its email domain (`acme.com` → `acme`).
- **Admin**: the dashboard opens on the current week, shows Utilization, Average wait and
  p95 wait right after Company, keeps the table's header and Company column in view while
  it scrolls, and folds its explanation into a "How to read this dashboard" section.
- **Sessions & Runs**: a session's HTTP log records each call's method, address, status,
  headers and size, and keeps a request or response body only where Flow reads the
  session's usage from it. Before, most of the log was the conversation the agent re-sent
  to the model on every turn.
- **Sessions & Runs**: the HTTP log of an Antigravity, Gemini or Copilot session records only
  the agent's own model and sign-in traffic. Gemini's used to record everything the agent
  downloaded or called, and a Copilot session now keeps this log at all.

### Fixed
- **Docs**: the in-app documentation matches the product: a quick start whose first run
  starts, the Stripe key's Invoices permission, immediate cancellation, the hosted AWS
  Marketplace listing, project-only resources, gates, GitLab trackers, and the pages that
  had drifted from their repository copies (drafts, passwords, runner status, usage limits).
- **Profile**: connecting Amazon Bedrock through IAM Identity Center keeps the sign-in in
  progress (the client registration and the tokens) encrypted in the cache. A connect left
  open across the upgrade has to be started again.
- **Sign-in & onboarding**: `AUTH_ENABLED_KINDS` now narrows the sign-in methods an
  installation offers. It was ignored, so every configured method was offered. If you set it,
  check the value before upgrading: a method it leaves out stops being offered.
- **Sessions & Runs**: a running session shows an amber "Running" status in the all-projects
  and project lists, on its page and in Usage. It used to read green, like a finished one.
- **Analytics**: token counts of a billion or more read as `1.1B` instead of `1069.7M`, and
  every page writes token counts the same way (`12.5k`, `2.0M`): Usage, Sessions & Runs, the
  project overview and task cards.
- **Admin**: deleting a company that has set up SCIM provisioning works again. It used to
  end in an error page and leave the company in place.
- **Repositories**: adding a GitLab repository no longer ends in an error page when GitLab
  does not answer; the picker comes up empty after at most a few seconds instead of hanging.
- **Tasks**: a collapsed board column no longer flickers a horizontal scrollbar while a card
  in it has an active run.
- **Wrappers**: a wrapper with a parameter named like `max`, `min`, `count` or `size` runs
  again. Every call to it used to hang until it timed out after an hour.
- **Triggers & gates**: a run started from a Slack message links back to that message, in
  its thread when the message was a reply: the run page shows the link, and the agent gets
  it, so a card it creates links to the right message.
- **Sessions & Runs**: when the cluster stops answering while files are copied into an
  agent's container, the copy gives up within seconds. It used to hold the session at
  setup for ten minutes and then fail the step with "Unresolved exec".
- **Sessions & Runs**: a session log over 1 GB no longer fails the step and loses its
  outputs. The session keeps the end of that log, and its log collection report says why.
- **Sessions & Runs**: a Kiro session's HTTP log now records only Kiro's own traffic. It
  used to record every request the agent made to AWS, response bodies included, which
  could push the log past 1 GB.
- **Profile**: a Kiro login made with AWS Builder ID or IAM Identity Center no longer
  refuses a launch with "Your Kiro Cli login has expired" while another session uses the
  same login. A retry a few minutes later used to work, with nobody signing in again.
- **Connectors**: the daily check that warns when a catalog connector changes the tools it
  offers checks every connector again. A connector deleted and then installed again under
  the same name used to stop the check, so the connectors after it were not checked.

## [1.17.0] - 2026-11-23

### Added
- **Tasks**: a workflow agent can put the card it moves at a chosen place in the column
  (`position`, 0 = top) instead of always at the bottom.
- **Docs**: the Tools page explains how agents list archived tasks with
  `include_archived`, how to tell them apart in the results, and how to read one.
- **Tasks**: every task has a page of its own, at `/company/projects/<id>/tasks/<number>`,
  with the drawer's tabs and the properties beside the description. **Open as page** in the
  task drawer goes there, and the drawer's new **Copy link** button copies that address.
  The page opens archived tasks too.
- **Sessions & Runs**: agents using personal access can page through every session and
  workflow run they can see with `list_sessions` and `list_workflow_runs` (`offset`, `total`,
  `has_more`), no longer stopping at the latest 100. Both take the Sessions & Runs filters
  (dates, status, agent, owner, workflow, search) and its sort by tokens, cost or duration.
  `list_sessions` also returns the tokens and cost summed over every match, and run rows
  carry each run's tokens and cost. Agent logins and tool setups are no longer listed.
- **Admin**: the dashboard has an **Average workers** tile: how many workers the companies
  shown were offered on average over the selected period, which is what they are billed for,
  split into paying, trial and managed, with the change from the period before. A managed
  company without a worker limit counts at the most workers it ran at once.

### Fixed
- The `flow-web` image runs Ruby 4.0.10, which fixes the seven memory-safety bugs in
  Ruby's strings and regular expressions announced on 2026-11-18 (among them
  GHSA-34m4-m9fh-gqp5). One of them lets anyone who can reach the server run code on it
  without signing in. Self-hosted installations: upgrade to this release.
- The `flow-web` image runs Puma 8.1.2, which fixes seven advisories in Puma 8.0.2 (among
  them GHSA-m5xw-3hrw-qcmf). Puma now answers `400` to a request without a `Host` header or
  with an unescaped `{`, `}`, `` ` `` or `\` in its path.
- **Sessions & Runs**: an automatic step whose agent CLI exits — because it refused its
  model or a flag, crashed, quit, or was killed — now fails within a minute or two with the
  CLI's own message, such as `Cannot use this model: …`, or the signal that killed it. It
  used to sit at an idle shell until someone cancelled the run, or fail after 30 minutes
  saying it may be blocked on a prompt.
- **Workflows**: a Grok account signed in with grok.com sees its own models in the model
  pickers. The picker used to fall back to a fixed list the account could not use, and the
  step then ran Grok's default model instead. A Grok or Antigravity step whose model the
  account does not offer now fails before it starts, naming the models it does offer.
- **Workflows**: the reasoning-effort select offers the levels the vendor says each model
  takes, read from the account's own model catalogue (Claude Code, Codex, Copilot CLI,
  Grok, Kiro CLI, Gemini CLI), instead of one list per runtime that the CLI then lowered or
  ignored on some models.
- **Sessions & Runs**: Antigravity CLI usage is priced right. Its input tokens never included
  the cached ones, but were priced as if they did, which undercounted the cost of sessions
  that read from the cache.
- **Sessions & Runs**: Grok sessions record their tokens and cost. Since Grok CLI 1.0.89
  downloads a binary archive through the logged proxy, reading the log failed and no
  session got any usage; the cost is now the one xAI reports for each response.
- **Sessions & Runs**: Copilot CLI sessions count every model call. The CLI's telemetry for
  a session's last calls was lost when its container stopped (a short step recorded none);
  the calls are now read from the CLI's own transcript at the end of the session.
- **Triggers & gates**: a column trigger in auto mode is refused for a workflow with a step
  that has auto-run off, and the error names the steps — such a trigger never started
  anything. When a column trigger cannot start its run, the card gets a comment saying why
  instead of nothing happening. Templates that ship such a trigger ask for auto-run on
  those steps before they switch it to auto.
- **Tasks**: a card dragged to another column no longer jumps back to its old column for a
  moment when the board refreshes just after the drop, which made moving several cards in a
  row flicker.
- **Profile**: signing in to Antigravity again is no longer undone by a session that
  started before the new login. When that session ended it wrote its older token back
  over the new one, and the next session was refused with the old login's error.
- **Tasks**: editing a task description no longer shrinks the field to three lines — it opens
  at the height of the text and grows as you type.
- Runners: starting a session through the API on a runner the project cannot use (another
  project's, or another company's) answers `403` instead of `422`. A machine revoked from its row
  on the runner page reads **Revoked**; one that ran `aixle-runner unregister` still reads
  **Unregistered**. Machines revoked before this change keep reading **Unregistered**.
- **Tasks**: the tooltip of a task in a collapsed column wraps within a bounded width and shows
  the status on its own line, so a long title stays on screen. The time in `Running — …` and
  `Waiting — …` counts up while the tooltip is open.
- Runners: a machine whose Docker daemon is down now checks in and shows **Failed**
  with the reason, instead of showing Offline while its service restarts in a loop.
  The runner no longer exits when Docker is unreachable: it waits for Docker with
  a growing delay, and reports the machine again once Docker answers. Press
  **Return to service** on the machine to bring it back to idle.
- Runners: a session waiting for a machine of its runner keeps waiting while the machine is
  offline, and starts when it is back, instead of failing after about 90 seconds. It fails with
  the "has no machine online" message once no machine has been heard for 15 minutes. A new
  launch with no machine online still fails at once.
- Runners: on a `manual` machine under the `reuse` policy, a session fetches a
  repository checkout the scrub kept and puts it on the repository's source
  branch at the remote's current tip, instead of failing to clone into the
  existing directory and working on a stale checkout. A path that holds
  another repository or a broken clone is cloned again. A kept checkout keeps
  only its objects and refs: its config and hooks are rebuilt, never reused.
- Runners: runner sessions record their tokens and cost. Claude Code, Gemini CLI, Codex,
  Kiro CLI, Copilot CLI and Grok sessions on a machine got no telemetry endpoint, so they
  showed no usage.

### Changed
- **Docs**: *Session queues* describes workers as the company's own number,
  set on Settings → General, instead of an installation ceiling, and gains a
  *Prioritising projects* section: how reserving workers keeps the projects that
  matter most from waiting, and what a reservation costs.
- **Workflows**: Cursor CLI and Antigravity CLI no longer offer a separate reasoning effort.
  Both take the effort as part of the model, so pick the model's Low, Medium, High (or Max)
  variant. A level on top of it made Cursor CLI refuse the model and exit, and made
  Antigravity CLI quietly run its default model instead. Steps on these runtimes that had a
  level lose it.
- **Sessions & Runs**: automatic Antigravity CLI steps run in its terminal UI, like
  interactive ones, so the live terminal shows the conversation and a turn that ends
  without `finish_session` gets the usual reminder.
- **Sign-in & onboarding**: onboarding asks which area of the company you work in —
  Engineering, Product Management, Design, QA, Marketing, Operations, Finance / Accounting,
  Executive Leadership or Other — instead of a software-delivery role. Earlier answers move to
  the matching area (a CTO becomes Executive Leadership), and a member's page shows the area by
  name instead of its internal code.
- **Connectors**: the Connection column only shows where a connector stands (Connected,
  Expiring, Not connected, Connection failed). **Connect** and **Reconnect** are now regular
  buttons in the row's actions, so they no longer look like one more status badge.
- **Tasks**: an expanded task drawer is wider (up to 1200px, never narrower than the
  default) and stays expanded for the next task you open.
- Runners: a machine recovers from a network outage within about a minute. The
  runner closes a connection that stopped answering instead of reusing it, which
  needs the next runner release (0.4.1), and a machine whose reset goes
  unanswered while it is away after a lost-contact session is reset when it is
  heard again, not marked Failed. A machine that is heard and still does not
  answer the reset is marked Failed.
- Runners: the platform now recommends `aixle-runner` 0.4.1 and serves it next to the
  earlier versions. It pins the `linux-amd64` and `linux-arm64` binaries of
  [runner-v0.4.1](https://github.com/AixleHQ/flow/releases/tag/runner-v0.4.1) by their
  SHA-256. "Add machine" now offers 0.4.1, the binary and the
  `ghcr.io/aixlehq/aixle-runner:0.4.1` image, and an idle machine on an older version that
  has not opted out is offered the update. 0.4.1 reconnects within about a minute after a
  network outage, reports cost and token usage of runner sessions, and checks in a machine
  whose Docker daemon is down, which then shows **Failed** with the reason. No minimum runner
  version: older runners keep working.
- **Sessions & Runs**: agent CLIs raised to Claude Code 2.1.329, Codex 0.171.0,
  Cursor CLI 2026.11.19-f005e9d, Grok 1.0.89, Antigravity CLI 1.5.13, Kiro CLI 3.5.0
  and Copilot CLI 1.0.114. In an automatic run, a Claude Code tool call that asks
  for approval despite the permission bypass (a dangerous `rm`, an MCP sign-in) is
  denied at once and the run goes on, instead of waiting for an answer. Kiro's
  code-analysis tools stay off. GPT-6.2 Sol and Astra offer the max and ultra effort
  levels in Codex. A Grok step that stops on its "free Grok Build usage limit" message
  fails with that message instead of waiting for the no-output watchdog. Gemini CLI stays at 0.60.0: 0.70.0 still stops `--yolo` at a prompt
  when the agent edits a build file or runs a workspace script.

## [1.16.0] - 2026-11-19

### Added
- A page that does not exist shows the app's own 404 page, in the scheme you picked, with the
  way back to the app, the docs and the home page, instead of a blank or stock error page. A
  page a feature flag hides shows it too.
- **Profile**: apps that sign in — Claude (claude.ai, Claude Desktop and Cowork),
  Claude Code, ChatGPT, VS Code — can connect to your personal MCP server with
  just its URL: they send you to Aixle to allow access, with no token to copy.
  A Claude Team or Enterprise owner can add it once as a custom connector for
  the whole organization, and each member connects with their own account.
  **Profile → MCP** lists the connected apps and disconnects them one by one;
  **Disable all MCP access** ends the token and every app at once. The token
  keeps working for clients that cannot sign in.
- **Triggers & gates**: a pull request trigger starts a workflow when someone
  submits a review on, or comments on, a pull request of a repository attached
  through GitHub, GitLab, Bitbucket or Azure DevOps — for example, an agent that
  picks up a request for changes on the pull request's branch. It filters on the
  verdict, a mention of the app or the text, can land on the task whose run opened
  the pull request, and ignores reviews and comments Aixle wrote. On Azure DevOps a
  vote is the review. Operators: subscribe the GitHub app to the
  **Pull request review** and **Pull request review comment** events, and deploy
  the Bitbucket Forge app again for its two new pull-request events.
- **Profile**: a connected Cursor account now shows its remaining quota in the
  Usage limits card — the plan allowance, the Cursor Models / Other Models
  split, and any on-demand spend, each with when the billing period resets.
- **Profile**: a signed-in Grok account now shows its remaining quota in the
  Usage limits card — the weekly credit window and the monthly spend limit, each
  with when it resets.
- **Profile**: a connected Antigravity account now shows its remaining quota in
  the Usage limits card, read from the CLI's own `/usage` view at the end of each
  session (its quota is not reachable by the server, so the card shows the last
  session's reading).
- **Integrations**: agents can act as you on GitLab, as they can on GitHub.
  Connect your GitLab account under **Profile → Connected accounts**, allow it
  per project, and give a step the `gitlab_user_token` or `gitlab_user_token_for`
  tool. Unlike GitHub's, the token is not limited to the session's repositories:
  GitLab cannot do that, and the user guide says what bounds it instead. The
  operator adds `<PROTOCOL>://<DOMAIN>/oauth/callback` as a redirect URI to the
  deployment's GitLab OAuth application. Your concurrent sessions share one
  GitLab token, which Flow replaces only in its last ten minutes.
- **Integrations**: connect the company to an Aixle Insights organization with
  the one-time pairing code an Insights owner creates, then switch on the
  projects whose agents Insights should see. From their next session those
  agents send their full telemetry, and everything they report over
  OpenTelemetry — usage, prompts, replies, tool calls — is forwarded within a
  minute, tagged with the person, project and session; only the session's own
  secrets are masked. The connection is a row of the Integrations list; its
  **This project** dialog holds the switch and shows what is still waiting and
  the last problem.
  Operators: set `INSIGHTS_URL`, `INSIGHTS_DEPLOYMENT_ID` and
  `INSIGHTS_DEPLOYMENT_SECRET` (issued by Insights); the integration stays hidden
  until all three are set. Insights' answer to a batch is final unless
  `INSIGHTS_RESEND=true`, which sends again what it failed to take.
- **Admin**: the admin dashboard can be opened to people who are not superadmins.
  Tick **Dashboard viewer** on a user in the admin, and the same dashboard opens
  to them at `/dashboard`, linked from their user menu, without the rest of the
  admin. Nobody has it until a superadmin ticks it.
- **Members**: **Add Collaborator** takes several people at once — pick them one
  after another, or **Select all** for everyone in the company not yet on the
  project — instead of adding each person separately.
- **Company members**: invite someone straight into projects — pick them under
  **Projects** in **Invite Member**, and they are on those projects the moment
  they accept, with no second step. **Add Collaborator** on a project offers
  people whose invitation is still pending too, marked **Pending**, and the
  invitation email and page list the projects waiting for them.
- Runners: a company admin, or a project admin or owner for a project runner,
  can revoke a single machine from the Machines list. Its credentials stop
  working, the machine shows **Gone**, and the session it held ends at once and
  frees its slot. Revoking or deleting a runner now also ends its sessions: a
  running one fails with the revoked message and one waiting for a machine ends,
  instead of staying in **Finishing** or waiting. The Machines list shows the
  first-seen IP and who added each machine, and the runners list shows machines
  busy/total for a manual runner.
- Runners: a manual runner has a reuse policy. **Reuse** scrubs the machine
  after every session and keeps repository checkouts, package caches and pulled
  images; **Reset** also removes the workspace and cache volumes, so the next
  session clones again. A failed session or scrub is followed by a reset. A
  machine whose reset fails, or that fails 3 sessions in a row, shows **Failed**
  with the reason and gets no sessions until **Return to service** in the
  Machines list resets it. A migration moves existing manual runners from
  `fresh` to **Reset**.

### Changed
- **Sign-in & onboarding**: a viewer's onboarding is the profile step alone —
  **Get started** there takes them into the app. The read-only workflow preview
  step that followed it is gone.
- The remaining sign-in pages, invitations, integration pages, the legal pages, the public site
  and emails show the Aixle Flow lockup, Flow in the brand orange, as sign-in already did.
- **Admin**: the admin's sidebar and `/dashboard` show the Aixle Flow lockup, Flow in the brand
  orange, as sign-in and the public pages already do.
- **Sessions & Runs**: the live terminal no longer lets the agent's output read
  your clipboard.
- **Sessions & Runs**: an automatic Claude Code session writes its prompt cache
  for 5 minutes instead of an hour, which costs less of the connected
  subscription: its requests come seconds apart, so the cache stays warm.
  Interactive sessions keep the one-hour cache.
- Runners: the runner pulls the agent images for its machine's own platform
  and falls back to `linux/amd64` when an image has no build for it, so a
  machine on arm64 runs an image built for arm64 natively. `images.yml` builds
  the agent images for `linux/amd64` and `linux/arm64`, so the agent images
  published from this release on are multi-arch.
- Runners: the platform now recommends `aixle-runner` 0.4.0 and serves 0.3.0
  and 0.4.0 next to 0.1.0 and 0.2.0. It pins the `linux-amd64` and
  `linux-arm64` binaries of
  [runner-v0.3.0](https://github.com/AixleHQ/flow/releases/tag/runner-v0.3.0)
  and [runner-v0.4.0](https://github.com/AixleHQ/flow/releases/tag/runner-v0.4.0)
  by their SHA-256. "Add machine" now offers 0.4.0, the binary and the
  `ghcr.io/aixlehq/aixle-runner:0.4.0` image, and an idle machine on an older
  version that has not opted out is offered the update. From 0.3.0 the runner
  sends a heartbeat while an operation runs, so its machine stays online through
  a long one, such as a first image pull, and it no longer sends `ephemeral`
  when it registers. 0.4.0 pulls and runs the agent, sidecar and scrub
  containers for the machine's own platform when the agent image has it, and
  `linux/amd64` otherwise, and bounds the removal of the scrub helper container.
  Runner protocol 1 only, and no minimum runner version: 0.3.0 keeps working
  but always runs `linux/amd64` images, under emulation on an arm64 machine, and
  0.2.0 shows offline during an operation longer than 90 seconds because it
  sends no heartbeat.
- Runners: a session whose machine has not been heard from for 15 minutes
  fails with "Runner environment lost contact for 15 minutes.", on a revoked or
  deleted runner too. The machine keeps its slot until it answers again, and is
  then reset and freed; on a revoked or deleted runner the slot is freed at
  once.

### Fixed
- **Sign-in & onboarding**: someone invited into a workspace from an email domain
  that has no workspace of its own can sign in again after signing out. Entering
  their address now asks for their password, or offers an emailed link, instead of
  offering to create a new workspace.
- A tab left open across a release now reloads into the new version when it
  opens a page, instead of failing to load it. A live page that can no longer
  update says a new version is out, and a link clicked while offline says the
  server can't be reached instead of doing nothing.
- **Sessions & Runs**: a copy the agent asks for in the live terminal no longer
  fails when the tab is not focused, and never reaches the clipboard of someone
  only watching the session. The sessions list keeps updating after a dropped
  connection.
- **Profile**: connecting AWS Bedrock through IAM Identity Center says when the
  server can't be reached, and keeps waiting for your approval through a
  dropped connection.
- **Assets**: a step can promote a file it wrote to `/workspace/outputs` to a
  project asset while it is still running. Before, `promote_asset` found only
  outputs of earlier steps and failed with "No workflow output asset named …".
- **Sessions & Runs**: a session whose cleanup cannot reach the Kubernetes API
  for a moment is cleaned up on the next try 15 seconds later, and gives its
  slot back then. Before, the cleanup failed and the slot waited for the
  reconciler.
- The error tracker no longer gets an "Admission queue is not moving" warning
  for a slot released seconds before the check and still being handed on, or an
  error for an agent login that expired while a step waited for its slot; the
  step already tells its owner to sign in again.

## [1.15.0] - 2026-11-14

### Added
- **Tasks**: agents using personal access can ask for the tasks assigned to you
  — directly or through a project team you are on — across every project of one
  company, or in one project (`list_my_tasks`). `list_projects` now names each
  project's company (`company_id`).
- Runners: a manual runner's page lists its machines (name, state, version,
  OS, last seen) and refreshes while open. A machine not heard from for 90
  seconds is offline and gets no sessions; when every machine is offline, a
  launch is refused naming the runner. The runner's status now follows its
  machines' health, checked every minute.
- Runners: a session waiting for a busy runner shows "Waiting for a free
  machine" instead of "Waiting for cluster capacity". The platform accepts a
  runner heartbeat (`POST /runner/v1/heartbeat`), which keeps a machine online
  through a long operation.
- Runners: sessions on an external runner use public agent images
  (`ghcr.io/aixlehq/flow-<agent>:latest`) instead of the hosted ones a machine
  may not be able to pull. Self-hosted: `RUNNER_AGENT_IMAGE_PREFIX`,
  `RUNNER_AGENT_IMAGE_TAG` and `RUNNER_AGENT_IMAGE_<RUNTIME>` change them.

### Changed
- Runners: the `reconnect_grace` setting and `ephemeral` machine registration
  are gone. A migration removes `reconnect_grace` from every runner's
  configuration; a runner configuration naming either key is refused like any
  other unknown key.

### Fixed
- **Sessions & Runs**: agents whose image runs as root (Kiro CLI, Codex,
  Gemini, Grok, Antigravity, Copilot, Cursor) no longer get "detected dubious
  ownership" from git in an attached repository.
- Browser Back and Forward on a form with unsaved changes now wait for the
  "Discard unsaved changes?" answer; Keep editing keeps the form.
- **Integrations**: a Microsoft Teams channel created after Aixle Flow joined
  its team can be connected. Its code was refused with "Posted in <channel>,
  but the code is for <team> / <channel>". Renaming a team now renames it on
  every channel.
- **Integrations**: a team's General channel that carries another name in
  Microsoft Teams, such as the first channel new Teams asks to name when a team
  is created, can be connected under the name people see.
- **Integrations**: when Microsoft stops an administrator approving a Teams
  connection, the approval page shows Microsoft's reason instead of "sign-in
  was cancelled", and names the administrator roles that can approve.
- **Workflows**: the preview before reverting a workflow no longer lists a
  repository, skill, connector or secret deleted since as coming back. The
  revert leaves such a resource out, and the preview now says the same.

## [1.14.0] - 2026-11-13

### Added
- **Tasks**: in bulk mode, **Select all** picks every card the board shows, so
  filtering the board to one person and then choosing **Assign** moves all of
  their cards to a team at once.

### Changed
- **Docs**: project teams have their own page, *Project teams*, next to *Team &
  access*, and it and *Microsoft Teams* each point to the other, so a search for
  "teams" no longer lands only on the chat integration.
- **Teams**: when a step of a team's run stops on its owner's agent quota or on a
  failed login, it runs again as the team's next member whatever the step's On
  Failure setting, and without using up a retry. Before, the step had to be set
  to retry, which also retried every ordinary failure.

### Fixed
- **Teams**: a member whose agent login has expired is passed over instead of
  being handed runs that then fail at launch, and the Teams page marks them
  **Login expired**.
- **Sessions & Runs**: a run waiting for a free session slot now reads Queued on
  its own page and in the task's Runs tab, as it already did on the board card,
  instead of Running while nothing is executing yet.
- **Sessions & Runs**: the web log no longer prints, on every request, the
  OpenTelemetry spans a Copilot CLI session sends every couple of seconds.
- **Workflows**: a repository, skill, connector or secret deleted from the
  project drops out of every workflow and step that used it, instead of staying
  behind in the builder as a bare id. A step whose only repository was deleted
  now gets the project's repositories when its workflow inherits project
  resources, rather than starting with none, and a deleted secret no longer
  makes saving the step or workflow fail.

## [1.13.1] - 2026-11-13

### Fixed
- **Integrations**: Connect GitHub under Profile → Connected accounts no longer
  fails with "The authorization came back from a different server". GitHub names
  itself `https://github.com/login/oauth` in its authorization response, and the
  connection now expects that.

## [1.13.0] - 2026-11-13

### Added
- Runner image override: `container.image_override` may contain `{agent}`,
  replaced at launch with the session agent's image name, so one override such
  as `ghcr.io/aixlehq/flow-{agent}:develop` serves every agent on the runner.
- **Integrations**: you can connect your own GitHub account under Profile →
  Connected accounts and allow agents to act as you, per project. An agent given
  `github_user_token` gets a token limited to the session's repositories, plus
  the identity to commit with, so it can push and open pull requests in your
  name. Self-hosted: add `/oauth/callback` as a Redirect URI on the GitHub App,
  opt in to user-to-server token expiration, and set `GITHUB_APP_CLIENT_ID` and
  `GITHUB_APP_CLIENT_SECRET`. The installation check (a new installation connects
  only for a user who can see it) now has its own setting,
  `GITHUB_APP_VERIFY_INSTALLATION_OWNER`, off by default: a deployment that relied
  on the client credentials for that check must set it to `true`.
- **Tasks**: each file on a task's Assets tab shows when it was uploaded.

### Changed
- Runner compatibility: the platform now recommends `aixle-runner` 0.2.0 and
  serves it next to 0.1.0. It pins the `linux-amd64` and `linux-arm64` binaries
  of [runner-v0.2.0](https://github.com/AixleHQ/flow/releases/tag/runner-v0.2.0)
  by their SHA-256. "Add machine" now offers 0.2.0, the binary and the
  `ghcr.io/aixlehq/aixle-runner:0.2.0` image, and an idle machine on 0.1.0 that
  has not opted out is offered the update. 0.2.0 brings the callback proxy,
  `check-in` and uploads over 1 MiB, and the published image as a host runner
  in Docker. Runner protocol 1 only, and no minimum runner version.
- **Sign-in & onboarding**: any member, not only an admin, can skip connecting an
  agent during onboarding ("Skip for now", then confirm) and look around first.
  Workflows, sessions and the Builder stay blocked until they connect an agent in
  Profile settings.

### Fixed
- **Sessions & Runs**: starting a session from the New session drawer opens it
  instead of asking "Discard unsaved changes?". Answering "Keep editing" there
  left the started session running and let a second Start launch a duplicate.
- **Integrations**: Slack no longer switches itself off when Slack reports that
  a member's own token was revoked, for example when someone leaves the
  workspace. Only removing the app, or revoking its bot token, disconnects the
  workspace now.
- **Admin**: on the dashboard, a company that pays through AWS Marketplace is
  counted as paying, not as "Not billed · no Stripe customer". The Companies tile
  now groups companies by the same Account status, Account type and Billing method
  as the table. A trial that opened card entry but never finished it no longer
  shows "SaaS – Stripe" as its billing method.

## [1.12.0] - 2026-11-12

### Added
- **Admin**: the dashboard's companies table shows when each account was created
  and sorts by it, newest first. Compact filters above the table narrow it by
  account status, account type, billing method and creation date; each opens as
  a menu from its button. The filters and the name search also narrow the total
  row and the tiles, all but People and Projects.
- **Integrations**: Coder's `coder_prepare_repo` clones GitLab, Bitbucket and
  Azure DevOps repositories onto a workspace, not only GitHub and public ones.
  A personal access token from those connections is handed to the workspace
  for the clone — the Coder guide's *Limits* says what that exposes.
- **Teams**: a project can now have teams — named groups of its members, each
  with a strategy for picking who takes a run: priority (the first member who
  can), round robin, or the most agent quota left. Each run goes to one member
  and runs on that member's own agent account. A member whose quota ran out is
  passed over until it resets. When nobody in the team can take a run, the run
  fails at once and lists why for each member. Project owners and company admins
  manage teams on the project's Teams page.
- **Tasks**: a card can be assigned to a team instead of a person — from the
  card, from the board's bulk Assign menu, and by agents (`board_update_task`,
  `update_board_task`). The board filters by team. Runs show which member of the
  team they went to.
- **Triggers & gates**: a schedule, chat, webhook, tracker or event trigger can
  run as a team (Runs as → Teams, or `run_as_team_id` in the MCP trigger tools).
  A step that stops on its owner's quota, and is set to retry on failure, is
  retried as the team's next member. A new `workflow_run.quota_exceeded` event
  lets an event trigger react to quota stops.
- **Profile**: "Don't let anyone add me to a team" keeps you out of teams and
  takes you out of the ones you are in; the profile lists your teams with a
  Leave button. Members are emailed when they are added to or taken out of a
  team.
- **Tasks**: clicking an image or Markdown file in a card's Assets tab now opens
  it in a preview instead of downloading it. Markdown is rendered, and with
  several previewable files you can move between them with ← / → or the
  on-screen arrows. Download is still one click away. The Assets library page
  previews Markdown the same way (rendered, not raw text).
- **Profile**: connect GitHub Copilot CLI with your GitHub account (one-time
  code) and run sessions and workflow steps on your Copilot plan, with any model
  the plan offers and its reasoning effort. Each session's cost is the AI
  credits GitHub charged for it.
- **Sessions & Runs**: a Copilot CLI session's cost streams in from the CLI's
  OpenTelemetry traces, which the OTLP collector now accepts at `/v1/traces`;
  a deployment that routes the collector by path must route that one too.
  Operators can change what one AI credit is reported as with
  `COPILOT_AI_CREDIT_USD` (default `0.01`) and override the image with
  `AGENT_IMAGE_COPILOT_CLI`.
- **Sessions & Runs**: an automatic Copilot CLI step whose agent ends its turn
  without finishing is reminded to finish or continue, as Kiro steps are.
- **Sessions & Runs**: a Copilot CLI session's logs (open to platform
  administrators) include the CLI's own transcript — every message, tool call
  and result — masked like Claude Code's. It is the only full record of a
  Copilot conversation: the CLI always draws on the alternate screen, so the
  terminal log keeps just its last screen.

### Changed
- **Tasks**: a session acts as one person, the user it runs as. The agent's board
  comments, attachments, moves and gates, and its tracker uploads, are recorded
  under that person. On a card assigned to someone else they used to name the
  card's assignee; reassigning a card mid-run no longer changes who the agent
  acts as. After an agent's move, the next run goes to the card's assignee if
  they can own runs, otherwise to the session's user.
- Runner compatibility: the platform now serves and recommends `aixle-runner`
  0.1.0. It pins the `linux-amd64` and `linux-arm64` binaries of
  [runner-v0.1.0](https://github.com/AixleHQ/flow/releases/tag/runner-v0.1.0)
  by their SHA-256, and an idle machine below 0.1.0 that has not opted out is
  offered the update. Runner protocol 1 only, and no minimum runner version.
  The pins now live in the `runners.release` block of `config/settings.yml`.
- **Company settings**: the Billing tab lists every subscription the workspace has
  had. The one paying now — the card, or the AWS Marketplace subscription — shows its
  billing method, current period, next invoice and the usage so far; the ones that
  ended are listed beneath it with their active period, the day they were cancelled,
  the usage their last bill covered, and a way to the invoices (Stripe's for a card,
  the AWS Billing console for AWS Marketplace). A workspace not paying through AWS is
  offered "Pay via AWS Marketplace" beside "Add a card", and everything that ended
  reads "Cancelled". AWS Marketplace usage is priced at the rate the agreement was
  accepted at, read from AWS when the subscription is registered, created or amended, so
  a private offer shows its own price; a subscription whose price was never read shows
  minutes and no sum. Operators: the offer points at `AWS_MARKETPLACE_SAAS_LISTING_URL`
  and is not made where that is empty; the seller role needs
  `aws-marketplace:GetAgreementTerms` beside `DescribeAgreement`, or prices stay unread;
  a migration adds two columns each to `billing_cancellations` and `marketplace_licenses`.
- The app, the admin, the public site and emails use Inter for text and
  headings in place of Figtree and Hanken Grotesk; code keeps its monospace
  faces. Emails show Inter in Apple Mail, Outlook for Mac, Thunderbird and
  Samsung Mail, and the system font elsewhere.
- **Tasks**: workflow steps listing the board (`board_list_tasks`) and agents
  using personal access (`list_board_tasks`) no longer see archived tasks, the
  same as on the board. Pass `include_archived: true` to list them as well.
  `list_board_tasks` no longer takes `archived`; use `include_archived`.
- **Admin**: the dashboard's companies table splits its Billing column into
  three sortable ones: Account status (Active Customer, Trial – Active, Trial –
  Expired, Canceled Customer, Account Locked – nonpayment, Pending activation,
  Inactive), Account type (Paid Account or Managed by Aixle) and Billing method
  (SaaS – Stripe, SaaS – AWS Marketplace, Self-Hosted – AWS Marketplace). They
  show each company as it stands now, whatever period is selected.

### Fixed
- **Sign-in & onboarding**: the email confirming a new workspace and the sign-in link
  email are readable again — their text was near-black on the emails' dark background.
  Both now use the same card and button as every other Aixle Flow email.
- **Sessions & Runs**: Kiro CLI, Copilot CLI and Grok show their own logo next to
  the agent name wherever the other runtimes do — session lists, run cards, the
  runtime picker, analytics and onboarding — and Antigravity CLI shows its own
  mark instead of Gemini's.
- **Repositories**: adding a GitLab repository lists every project the
  connection's user belongs to, not only the 100 most recently created.
- **Admin**: impersonating a user, and "Back to app" during an impersonation, open
  the app's projects page instead of the marketing landing page.
- **Workflows**: personal MCP can set a step's repositories, assets, expected
  input and output files, failure action, retry limit and skip policy.
- **Sessions & Runs**: Grok and Antigravity CLI sessions keep their whole
  conversation in the terminal: you can scroll back through it while the session
  runs and in the log of a finished one, which used to show only the last screen.
- **Workflows**: a session set to retry on failure now retries. The builder asks
  how many times (1–10), and sessions saved with Retry before this release retry
  once.
- **Connectors**: the platform's MCP servers no longer advertise a
  notification stream they cannot hold open, which made clients on the
  2026-07-28 protocol (Copilot CLI) drop the server and its tools.
- **Company settings**: a registration token that AWS Marketplace resolves to our product
  but to no licence is refused the way an expired link is, and reported to us,
  rather than answered with an error page. AWS posted one such token to the
  fulfilment URL while the listing was being made public.

## [1.11.0] - 2026-11-09

### Added
- **Triggers & gates**: a company admin or the project owner can change who an
  existing schedule, chat, webhook or task tracker trigger runs as, picking any
  project member or company admin with an agent connected. The next run uses
  that person's agent and limits; the trigger keeps its id, settings and
  history, and the change is recorded in the audit trail. Over MCP it is
  `run_as_user_id` on `update_workflow_trigger`.
- **Feedback**: the feedback Slack channel (`FEEDBACK_SLACK_CHANNEL_ID`) hears
  of every new company — its name, id, domain, who created it and when, and
  whether it came from a self-serve signup, an AWS Marketplace signup or the
  admin. Nothing to switch on: it posts wherever the feedback bot is configured.
- **Integrations**: Slack and Microsoft Teams can be connected for one project
  only. Its triggers, channels, agent tools, help and Run workflow menu then
  reach that project alone, and a company admin can share it with every project
  later.

### Changed
- **Sign-in & onboarding**: leaving the "Connect your agents" step — Back, Skip,
  Get started, or closing the tab — ends any agent login still in progress there.
  An agent login left unfinished anywhere else now closes after an hour instead
  of 23 hours, releasing its container. Operators can change the limit with
  `AGENT_LOGIN_TTL_SECONDS`.
- **Sessions & Runs**: a Kiro session's cost is now its credits at an API-equivalent
  rate ($0.10 a credit, `KIRO_CREDIT_USD`), comparable with what other agents report,
  instead of at Kiro's overage price of $0.04 a credit.
- **Integrations**: only a company admin can connect Slack or Microsoft Teams
  for the whole company, renew a company-wide Teams approval link, or share a
  project's connection with the company. Other members who can change a project
  connect it for that project. Moving a project to another company switches off
  the Slack or Teams connection that was made for it.
- **Company settings**: a new hosted workspace's free trial lasts 14 days on one
  worker instead of 30 (`TRIAL_DAYS` now defaults to 14). A workspace already on
  a trial keeps the length it started with.
- **Sessions & Runs**: agent CLIs raised to Claude Code 2.1.318, Codex 0.166.0,
  Antigravity CLI 1.5.0 and Kiro CLI 3.0.0. Claude Code's new check that asks
  before a command sends the account email is turned off, so an automatic run
  no longer waits on it. Kiro no longer rewrites V2 agent configs in the
  repository's `.kiro/agents/` (and leaves no `.json.bak` beside them). Gemini
  CLI stays at 0.60.0: 0.66.0 still stops `--yolo` at a prompt when the agent
  edits a build file or runs a command on a path an earlier command printed.

### Fixed
- **Company settings**: the AWS Marketplace emails — confirming a request, asking
  administrators to accept it, and the answer — are readable again: their text
  was near-black on the emails' dark background.
- **Sign-in & onboarding**: on the "Connect your agents" step, an agent whose login
  is waiting for a free slot reads *Queued* instead of *Connecting*. Two agent logins
  run at a time, and the rest used to look like they were stuck connecting.
- **Sessions & Runs**: an automatic Kiro step whose agent ends its turn without
  `finish_session` no longer waits for a person. A minute or two later the agent
  is reminded in its terminal to finish or continue, up to 3 times, and the step
  fails with a message saying so if it stops again. Nothing is typed while
  someone is typing in the session's terminal.
- **Sessions & Runs**: a Kiro step whose terminal screen has not changed for 30
  minutes now fails even when the terminal keeps redrawing the same screen, for
  example while its web terminal is open. Before, such a step could stay
  running for hours. Silent steps on every runtime are now ended 30 to 31
  minutes after they went quiet.
- **Sessions & Runs**: a run's live console reads *Session finishing…* while a
  session is ending, instead of *Session starting…* as if it were starting again.
- **Sessions & Runs**: a Kiro session's cost is now the credits its own model calls
  were charged, as shown in Kiro's own terminal. Since automatic sessions moved to
  Kiro's terminal UI, most were priced by how far the whole account's credit counter
  moved, which also counted the account's other sessions and its Kiro IDE use.
- **Companies & projects**: a project whose name has no Latin letters or digits
  can be created; it used to be refused with nothing shown.
- **Companies & projects**: the Create New Project dialog now shows why a project
  could not be created, including errors on fields other than the name, and keeps
  them visible when it was opened from the sidebar.
- **Templates**: `bin/rails templates:validate` runs without a database again. The
  template repository's pull-request check failed on every pull request while the
  catalog held a template with a stdio MCP server.
- **Sessions & Runs**: a run whose agent hits its plan's usage limit — Claude
  Code's 5-hour or weekly limit, Codex's usage limit, Antigravity's exhausted
  model quota — now fails as a quota stop instead of waiting 30 minutes for the
  no-output timeout. A Codex or Antigravity session whose login the provider
  refuses at startup now ends as a refused login, not as "no output".
- **Analytics**: Antigravity sessions on Gemini 4 Argon, Claude Opus 5.5 and
  Claude Sonnet 5.5 show their cost; they were counted as free.
- **Sessions & Runs**: when an agent asked for several secrets at the same moment,
  one of them could stay unmasked in the session's proxy log and in the agent's own
  transcript. Every secret a session receives is now masked there, however the
  requests overlap.
- **Integrations**: a company with several Slack workspaces, or several
  Microsoft 365 organizations, gets a **Channels** list on each connection,
  holding only that workspace's channels. Before, only the first connection had
  one, and it listed the channels of every workspace together. A code asked for
  there connects a channel in that workspace only. The trigger form groups the
  channels by workspace, and an agent names a channel two workspaces share as
  `Workspace/#channel`.

## [1.10.0] - 2026-11-03

### Added
- **Admin**: a company's queue breakdown on the dashboard shows its waits by
  hour of the day, in your own time zone: for each hour, how many of the
  sessions that joined the queue then waited, and their p95. Its days are in
  your time zone too, and opening a day shows that day's hours.
- **Sign-in & onboarding**: the hosted product publishes its Terms of Service,
  Terms of Use and Privacy Policy at `/legal`, linked from the sign-in page and
  the app's footer. Everyone accepts the Terms of Use the first time they sign
  in, and whoever creates a workspace accepts the Terms of Service for their
  company on the signup form; a company that has not accepted them asks its next
  admin to. Publishing a new version of either asks again. A record of each
  acceptance, naming who accepted and for which company, is kept after that
  person or company is deleted. Self-hosted and AWS Marketplace installations
  neither publish nor ask.
- **Workflows**: a session in the workflow builder has a **Reasoning Effort**
  next to its model, and the new-session form has one too. It appears once a
  model is chosen (a level needs an explicit runtime and model), offers only the
  levels the chosen runtime and model take, and is disabled, with the reason,
  where they take none. Unset keeps the CLI's own default. The
  `create_workflow_step` and `update_workflow_step` tools accept
  `reasoning_effort` and `preferred_model`, and `get_workflow_step` returns
  them.

### Changed
- **Workflows**: leaving the workflow builder with unsaved changes — by a link,
  browser Back or Forward, signing out, reloading or closing the tab — asks
  first, in the same dialog the rest of the app uses, and offers **Save** next
  to Discard.
- **Settings**: project settings ask before you leave with unsaved changes,
  and can save them from the question.
- **Company settings**: the general settings and a new SSO connection ask
  before you leave with unsaved changes; the general settings can save them
  from the question.
- **Profile**: your name and language, password and MCP tools ask before you
  leave with unsaved changes.
- **Triggers & gates**: closing the trigger panel, or leaving the page, with an
  edited trigger asks before throwing the edits away.
- **Tasks**: the new-task drawer and a comment being written or edited ask
  when you leave the page, not only when you close them.
- **Sign-in & onboarding**: `/privacy-policy` and `/terms-of-service` redirect to
  `/legal/privacy_policy` and `/legal/terms_of_service`.

### Fixed
- **Wrappers**: secrets chosen on a wrapper's **Secrets** tab are now saved.
  Before, saving without uploading a file silently dropped them, so the
  wrapper's container never received them.
- **Sessions & Runs**: a session secret no longer shows in a session's terminal
  log when the agent's terminal splits it with colours or wraps it onto the next
  line, as it does when previewing a written file. The stored log, the log replay
  and `get_session_log` all mask it. A terminal log stored earlier is masked when
  it is read, as long as the secret still has the same value.
- **Sessions & Runs**: logs an agent's CLI writes itself, such as Claude Code's
  transcript, are masked before they are stored. Before, that transcript (open
  only to platform administrators) kept session secrets in plain text.
- **Connectors**: closing a connector's install drawer from **Browse
  connectors** — ✕, Cancel or Escape — goes back to the catalog instead of
  closing it as well. Installing a connector still closes both.
- **Templates**: exporting a project whose hand-added connector launches an
  unpinned package (`npx some-mcp` with no version) now stops and names the
  connector to pin. Before, the export went through and every install of it
  failed at the last step.
- **Templates**: a template with a required setting that has no default can be
  installed from its install page again. The page shows what the install will
  create and keeps **Install** disabled until every required setting is filled
  in. Before, it said the template could not be installed and offered no button.
- **Templates**: tables in a template's Readme and Setup tabs and in the setup
  notes of its install checklist render as tables. Before, they showed as raw
  `| … |` text.

## [1.9.0] - 2026-10-30

### Added
- **Sign-in & onboarding**: Aixle Flow can be bought on AWS Marketplace. A buyer
  who subscribes is sent to a page of ours that sets their workspace up: they
  are signed out first and create a new workspace, confirming the address by
  email as any other signup does — the subscription proves the purchase, not the
  address. Returning from Manage subscriptions reaches the workspace they
  already made. The workspace is billed by AWS rather than by card, gets no free
  trial, and runs as soon as AWS confirms the agreement;
  capacity is reported hourly, and cancelling in AWS stops the workspace and
  reports the part-hour it was still running. Operators: this needs
  `AWS_MARKETPLACE_SAAS_PRODUCT_CODE`, `AWS_MARKETPLACE_SAAS_PRODUCT_ID`,
  `AWS_MARKETPLACE_SELLER_ROLE_ARN` and `AWS_MARKETPLACE_EVENTS_QUEUE_URL`, and
  `aws-marketplace:DescribeAgreement` on the seller role; the optional
  `AWS_MARKETPLACE_SAAS_LISTING_URL` is the listing's page, where a workspace
  whose subscription ended is sent to subscribe again. Without them the
  registration page answers 404 and nothing else changes; without the queue,
  metering still runs but cancellations are never noticed.
- **Company settings**: a buyer whose email domain already has a workspace can
  ask its administrators to apply the subscription to it, instead of being left
  with a subscription attached to nothing. The page AWS sends a buyer to asks
  where the subscription should go, a new workspace or one that already
  exists, before showing any form. The workspace is never chosen — it is
  whichever one holds the asker's own domain — the address is proved by a link
  sent to it, and an administrator still decides. An administrator proving
  their own address — a workspace subscribing again after cancelling — is sent
  to sign in and lands on the request to decide on the spot; the link itself
  signs nobody in. Accepting stops the card that
  was paying for that workspace, with a final invoice for the capacity it has
  not been billed for yet; the screen says how much that is before anyone
  decides. A workspace AWS bills keeps its Billing tab, which says where its
  bill is rather than offering controls that would be a second bill.
- **Admin**: a company's page and the companies list show which system bills it
  — `none`, `stripe` or `aws_marketplace` — and the list can be searched by it.
  It is read-only: the value follows from a subscription existing. Existing
  companies are filled in by a migration, with one that Aixle carries counted as
  billed by nobody even if Stripe still holds a customer for it.
- **Admin**: a company on the dashboard opens a breakdown of its queue for the
  selected period: wait percentiles (p95 among them) and the share of sessions
  that waited, how many sessions were already waiting when one joined, the wait
  per workflow run, its projects with their queue limits, how much of the time
  every worker was busy and how many waits began then, and the waits day by day.
- **Feedback**: **Send feedback** in the user menu sends a bug report, a
  feature request or a support question, with the sender and the page it came
  from, to a Slack channel, a board column, or both. Up to five files go with it
  (a screenshot can be pasted straight into the message), in the Slack post and
  on the board card. Operators choose where with `FEEDBACK_SLACK_BOT_TOKEN` plus
  `FEEDBACK_SLACK_CHANNEL_ID`, and with `FEEDBACK_BOARD_PROJECT_ID` plus
  `FEEDBACK_BOARD_COLUMN_ID`; with neither set the item is hidden.
- **Admin**: a company's edit form takes a **Trial last day**, which puts the
  company on a free trial that ends with that day, or moves the end of the
  trial it is on. A company we carry, or one a subscription still bills, is
  refused. The company's page shows when its trial ends. A company on a trial
  has one worker, and the admin cannot set another either; a company that needs
  more is ticked Managed by Aixle. Unticking Managed by Aixle starts a fresh
  trial, whatever the company ran while we carried it, ending on the last day
  set in the same save or after the default length.

### Changed
- **Admin**: the dashboard's companies table shows each company's p95 queue
  wait, with its change from the previous period, instead of the longest wait.
- **Company settings**: the free trial of a hosted workspace is a number of days
  on one worker, instead of 100 worker-hours spent at whatever number of workers
  it ran. The banner and the Billing tab show the days left and the last day.
  The signup form no longer asks how many workers: the trial runs one, and the
  Workers setting and projects' reserved workers are read-only until a card is
  added. Every member who can make changes, not only an administrator, can add
  the card or pay a failed invoice from the banner.
- **Admin**: `TRIAL_DAYS` (default 30) sets the length of a new trial and
  replaces `TRIAL_QUEUE_HOURS`, which is no longer read. A company already on a
  trial when this ships gets the default length, counted against what it has
  already used; it, and one stopped at the end of its trial, has its worker
  number set to one, and chooses again once a card is added. A company stopped
  for spending the old 100 hours stays stopped until an operator gives it a
  trial last day or it adds a card.

### Fixed
- **Company settings**: a workspace is no longer billed for parts of an hour it
  did not owe for — before it was created, while it was stopped, while it was on
  free capacity, or before it changed who bills it. An hour is measured after it
  closes, and it used to be measured against the workspace as it was at that
  moment: one created at 04:26 was billed for the whole of 04:00, one restarted
  at :47 for the whole hour, and one that changed payer in the five minutes
  before the measurement was billed for the hour by a payer who had not held it
  for any of it. The hour is now measured against the states the workspace was
  actually in during it.
- **Company settings**: a workspace that cancels its AWS Marketplace subscription
  and applies another is no longer billed twice for the part of that hour before
  the cancellation. Those minutes go to AWS as the old subscription's last usage;
  the new one is now billed from the moment it is applied, not from the top of
  the hour.
- **Company settings**: a workspace whose capacity was set before the capacity
  log existed is billed for the part of the hour before its first later change,
  which used to go to nobody. Operators: a migration writes each company's
  current capacity into the log once.
- **Sessions & Runs**: when a company's worker limit is full, a worker that frees
  up goes to the session that has waited longest, whichever project it is in.
  Before, one project could take every freed worker while sessions queued
  earlier in the company's other projects kept waiting.
- A browser tab left open across a release reloads into the new version on its
  next navigation, instead of failing to open the page and asking for a reload.
- **Sessions & Runs**: an agent session, and the run it belongs to, is no
  longer failed as having used up its provider's allowance because the agent's
  own work printed text that looks like such an error (a grep, a file read,
  test output). That happens only when the session's own CLI shows its
  provider's message as the last thing on screen and then goes quiet, and the
  credential is flagged only then.
- **Docs**: *Triggers and Gates* no longer calls the webhook signature and token
  headers configurable, since every endpoint uses the default header for its
  strategy, and lists Azure DevOps and Bitbucket among the CI events that
  resolve a gate.
- **Sessions & Runs**: a session that its skip policy skips ("If outputs
  exist") shows as Skipped, with the reason, instead of Pending forever after
  the run has finished. Sessions skipped before they started fold into one row
  on the run page, and the Sessions count says how many were skipped. Runs that
  already finished are corrected by a migration.
- **Profile**: connecting Claude Code through Amazon Bedrock no longer fails
  verification with "Timed out after 60s waiting for AWS" when the Identity
  Center sign-in takes longer than a minute. The login terminal now waits up to
  120 seconds, the same as agent sessions.

## [1.8.0] - 2026-10-28

### Added
- **Profile**: the `trigger_workflow` tool of personal access takes an optional
  `idempotency_key`. A second call with the same key returns the run the first
  call started instead of starting another, so an agent can retry safely after a
  timeout.
- **Sessions & Runs**: a new workflow run records how it was started: from the
  workflow page, through personal access, as a retry of a failed run, or by a
  trigger. A retry links to the run it repeats. `get_workflow_run`,
  `list_workflow_runs` and the admin run page show both.
- **Tasks**: you can delete your own comment on a task within 3 hours of
  posting it, the same window as editing. The task's activity shows who deleted
  a comment.
- Request logs of MCP calls name the JSON-RPC method (`rpc=`) and, for a tool
  call, the tool (`tool=`), so an agent session's calls can be followed in the
  logs. Tool arguments are still never logged.
- **Workflows**: an archived workflow's name in the Archived list opens its
  configuration (sessions, triggers, base resources) read-only. Restore it to
  edit it; the builder's back link returns to the Archived list.

### Changed
- **Company members**: the Members page lists pending invitations by default,
  marked **Pending**, or **Expired** once the 7-day link has lapsed, with a
  **Resend** button on the row.
- **Overview**: the project's "Token Cost" card is replaced by "Tokens Used" and
  "Session Time" — how many tokens the project's sessions consumed and how long
  they ran, each with a per-session average. A dollar figure misled projects
  whose agents run on a subscription.
- **Integrations**: `CODER_REAP_ENABLED` takes the same values as any
  `FEATURE_*` lock (`on`/`off`, `true`/`false`, `1`/`0`); any other value now
  stops the app at boot, naming the variable, instead of meaning off.
- **Sessions & Runs**: an automatic Kiro session shows Kiro's full terminal
  interface, so its live terminal shows each tool call with its output and can
  be steered, as with the other runtimes. If Kiro stops to ask a person what to
  do after a tool fails 7 times in a row, the session fails with that reason
  instead of waiting.
- Sentry gets an agent login refresh failure only when repeated failures that
  may be the platform's own, such as network errors, mark the login as needing
  a new sign-in — not for a single failure, and not for a login the vendor
  ended, whose owner is already emailed. Every failed refresh is still logged as
  an `[AgentCredential] refresh failed` line.
- **Sessions & Runs**: agent CLIs raised to Claude Code 2.1.310, Codex 0.164.0,
  Cursor CLI 2026.10.22-27dcf5f, Grok 1.0.70, Kiro CLI 2.34.0 and Antigravity
  CLI 1.4.7. An interactive Kiro session still opens at the prompt: the
  workspace-trust question Kiro 2.33 added is answered at launch. Gemini CLI
  stays at 0.60.0: newer releases still stop `--yolo` at a prompt when the
  agent edits a build file or runs a command on a path an earlier command
  printed.
- **Sign-in & onboarding**: the new Aixle Flow logo, with Flow in the brand
  orange, on the sign-in, workspace sign-up and How it works pages, the docs
  header and the "Powered by" line under every page.
- **Company settings**: the free-capacity banner spans the whole window, above
  the sidebar, on a solid orange bar from the first worker-hour. Once less than
  a day is left at the workspace's limit, or 85% is spent, it leads with when
  free capacity runs out and the button reads "Add a card now". A spent
  allowance turns the bar solid red.
- **Admin**: on the dashboard, a company without a worker limit has worker
  hours equal to its busy hours, so it shows as 100% utilized instead of 0
  worker hours and no utilization.
- **Docs**: *Building workflows* uses the builder's names — a workflow is made
  of sessions, a session of steps — and explains that each session runs in its
  own fresh container, that files pass between sessions as outputs, and that a
  session's steps are a checklist one agent works through. The other Using Flow
  pages use the same names.

### Fixed
- **Company members**: the link in an invitation reminder email stops working on
  the date the email gives, 7 days after the invitation was sent. It used to keep
  working for up to a week longer.
- **Tasks**: agents find a board task by the `#N` you see on the board. Every
  task tool of personal access, the Aixle Builder and workflow sessions takes
  `task_number` next to `task_id`, task listings show each task's number and
  search by title or `#N`, so an agent no longer asks you for an internal id.
- **Workflows**: the read-only notice in the workflow builder no longer covers
  the "← Workflows" back link, so a project viewer can click it again.
- **Integrations**: enabling several Azure Boards triggers at once no longer
  fails to set up the connection's Service Hooks, and concurrent setup no longer
  creates the same Service Hook in Azure twice.
- **Trackers**: a tracker comment or issue description whose text looks to an
  HTML parser like one tag with hundreds of attributes (for example `a <b`
  followed by a long pasted log) no longer drops the whole delivery, so its
  triggers fire; a delivery that fails unexpectedly is now marked failed
  instead of staying received.
- **Triggers & gates**: the Auto / Manual switch of a column trigger now
  highlights the selected mode, so it is clear which one a trigger uses.
- **Tasks**: a card whose workflow run is waiting for a free session slot shows
  a blue "Queued" chip instead of "Running", matching Sessions & Runs.
- **Tasks**: the REST endpoint that lists board tasks ignores a `q` that is not
  a filter hash (for example `?q=foo`) instead of failing with a server error.
- **Sessions & Runs**: an agent session on Kubernetes no longer fails to start
  when the Kubernetes API answers one request too slowly or drops the
  connection; the request is retried a few times before the session fails.
- **Sessions & Runs**: an automatic session's agent is told that only it may
  end the session or mark sub-steps, and that a subagent it starts must report
  back instead. A subagent that called `finish_session` used to end the step
  mid-work, losing changes that were not pushed yet.
- **Sessions & Runs**: an automatic Claude Code session on an API key no longer
  stops at Claude Code's "You've spent $5 on the Anthropic API" notice and fails
  30 minutes later with no output; the notice is acknowledged at launch.
- The queue health check no longer warns "Admission queue is not moving" while a
  pool is simply full of sessions that are still running. It warns when a slot
  is free but not granted, or held by a session that ended over 30 minutes ago.

## [1.7.0] - 2026-10-24

### Changed
- **Tasks**: a board that agents keep changing refreshes once per burst of
  changes, and at least every few seconds, instead of once per change, and each
  refresh carries about half the data. The REST endpoint that lists board tasks
  takes `view=card` to leave task descriptions out.
- Request logs name who made the request: the signed-in user (`user=`), and for
  an MCP call the personal token's user or the agent session (`session=`). Web,
  MCP, job and Temporal worker processes log their memory every five minutes as
  `[memory]` lines.

### Fixed
- A web server's memory no longer grows with every page it serves until the
  process is killed for memory; on a busy deployment that happened about once
  a day, failing the requests in flight.
- **Docs**: *Connecting Slack* no longer says Flow has no slash commands in
  Slack, and describes the `/help` list as the app sends it, naming no project.

## [1.6.0] - 2026-10-24

### Added
- **Integrations**: several companies can connect the same Slack workspace or
  Microsoft 365 organization, as peers. Each reaches only the channels connected
  to it, a shared channel starts each company's own triggers and answers `/help`
  once, `/run` offers the workflows of every company of yours that connected the
  workspace, and an agent changes only the bot messages posted for its company.
  Disconnecting one company leaves the others working; uninstalling the app in
  Slack stops it for all of them, and reinstalling from any restores it.
- **Integrations**: Slack and Microsoft Teams channels are connected to a
  company from inside the channel: ask for a code in Flow for a named channel,
  then mention the app with `connect <code>` there, and the app confirms it in
  the channel, naming the company and what starts the trigger. Posted in any
  other channel the code connects nothing, and a refused code is shown only to
  whoever posted it. A channel can be connected for posting only, and
  disconnected from the Slack or Teams row.
- **Admin**: a Feature flags page lists every declared flag with where its
  value comes from. Super admins can set a flag's global value, turn it off
  everywhere, and add or remove company overrides, each with a required reason
  recorded in the flag's history. Flags locked by `FEATURE_<KEY>` are read-only.
  A company's admin page lists its feature overrides.

### Changed
- **Triggers & gates**: a chat trigger listens in exactly one channel connected
  to the company and cannot be switched on without one; a channel id can no
  longer be typed, and conditions cannot name a channel. Existing triggers keep
  their channel; one that fired from several channels is split into one trigger
  per channel, and one that never fired, or listened to Slack direct messages,
  is switched off as "Needs a channel". A 1:1 Teams chat starts no trigger;
  `/run` still works there.
- **Workflows**: agents post, read, edit and delete chat messages only in
  channels connected to the company and in the thread their run came from. When
  Slack rate-limits the app, `chat_*` tools answer `rate_limited` with
  `retry_after` instead of a plain failure.
- **Integrations**: Slack asks for `channels:read` and `groups:read` to show a
  connected channel's name, and `users:read` to name the app the way Slack
  completes a mention of it and to name who connected a channel. Operators: add
  them (and the `channel_rename` and `group_rename` events) to the Slack app, and
  set them in `SLACK_SCOPES` if you override it; each workspace reinstalls the
  app once to pick them up.
- **Company settings**: in an AWS Marketplace installation a company has at
  least 3 workers. A new company starts at 3, and a lower number is refused; a
  company that already has fewer keeps them until its number is changed.
- **Overview**: the project's "Total Spend" card is now called "Token Cost" —
  it shows what the tokens agents consumed cost, not everything you spend.

### Fixed
- **Tasks**: agents can attach files of several megabytes to a task, and an
  attachment no longer slows other agents down. Reading a file out of an agent's
  container cost seconds of server CPU per megabyte, so a file over about 4 MB
  timed out unattached, and every tool call served alongside it waited.
- **Admin**: a super admin can sign out. Every admin page has a **Sign out**
  button that ends the session and returns to the admin sign-in; before, the
  admin had none, and a sign-out request sent a super admin back into the admin
  still signed in. **Back to app** now shows only while impersonating someone.
- **Repositories**: an agent's first commit no longer fails with "Author
  identity unknown" on GitHub, GitLab, Bitbucket or Azure DevOps. Every agent
  commit is authored and committed by **Aixle Flow** with the address
  `noreply@<DOMAIN>` of your deployment, instead of a name the agent chose.
- **Triggers & gates**: an agent can gate a task on a GitLab merge request's
  pipeline without help. `pull_request_checks` now returns the merge request's
  head pipeline with its id, which `gitlab_pipeline_completed` takes, and links
  each CI job to its job page instead of leaving the link empty.
- **Admin**: **Permanently delete** on a user's page works again. It was refused
  with "a database constraint prevented removal" for anyone who had signed in
  since sign-in methods began to be recorded per session.
- **Sign-in & onboarding**: signing in no longer fails with a server error once
  one of your earlier sessions ended more than 30 days ago.
- **Admin**: in the dark theme, form fields stay dark after moving between
  admin pages; they turned white with light grey text, so typed values were
  barely readable. The "No limit — unbilled" badge and the permanent-delete
  section on a user's page follow the theme as well.
- **Admin**: the buttons at the top of a record's page fit the page when its
  name is long. On a user with a long name and email, "Destroy" overlapped the
  edit button and "Sign out everywhere" ran off the right edge.
- **Profile**: a personal MCP token that none of your companies accepts now
  answers with an error telling you to sign in and regenerate it, instead of
  empty company and project lists.
- **Profile**: an operator impersonating someone can no longer regenerate or
  disable that person's personal MCP token. A token issued that way reached
  none of their companies, and replacing it cut off their own clients.
- **Tasks**: the board settings gear stays with Bulk, Collapse all and Activity
  at the right of the filter row instead of dropping onto a line of its own.
- **Workflows**: **Run workflow** no longer offers **Fully automatic** when a
  session has **Auto-run available** turned off: the option is greyed out, says
  how many sessions need input and names them on hover, and the drawer starts
  in **Interactive** instead. A Custom run can no longer start such a session
  automatically, whether from the drawer or the API.

## [1.5.0] - 2026-10-20

### Added
- **Trackers**: agents read and send issue files on every tracker. New
  `tracker_list_attachments`, `tracker_download_attachments` and
  `tracker_attach_files` tools fetch an issue's files into the workspace
  (`/workspace/tracker/<issue key>/`), keep a copy on the issue's task — marked
  with the issue's key on the card — and put files onto issues. A tracker
  trigger can **Copy issue files to the task** when a run starts. Files visible
  to only some people in the tracker are never copied.
- **Trackers**: GitLab issues are a tracker. Pick a GitLab connection's projects
  under **Issue boards**; a board's label lists, between Open and Closed, are
  the columns, and moving an issue swaps those labels.
- **Integrations**: **Sign in with GitLab** connects as a GitLab service
  account instead of a person's token. A group Owner signs in once; Flow creates
  the account in the group, keeps only its token for repositories, merge
  requests and issues, and rotates it before a required expiry. Signing in to
  the same group again reuses that account; removing the connection revokes its
  token, and a group Owner deletes the account in GitLab. Operators set
  `GITLAB_OAUTH_CLIENT_ID` and `GITLAB_OAUTH_CLIENT_SECRET` to offer it.
- **Trackers**: on GitHub Projects, files sent to an issue are stored in the
  issue's repository under hidden `refs/aixle/attachments/` refs, so images show
  inline in private repositories; **Link files instead** on the Trackers page
  keeps them on the Aixle task.
- **Admin**: a superadmin can invite a company's people from the admin, without
  signing in as its admin. The company form, new or edit, takes a list of
  addresses and a role. Any company's page has "Invite members", which takes a
  pasted list and shows who is invited and who has joined. Each person gets the
  invitation a company admin sends from Members, from "An administrator".

### Changed
- **Triggers & gates**: the trigger form's on/off switch is labeled **Trigger
  enabled** and says that what arrives while a trigger is off is not run when
  it is turned back on.
- **Admin**: a new company's initial admin is invited instead of being given a
  password by the operator. The form asks only for their address; they get the
  standard invitation email, set their own password and join as admin. Until
  they accept they show as Pending under "Invite members", where a Re-send button
  sends the invitation again. A platform administrator's address is refused, and
  an email that cannot be sent leaves the company in place and says so.
- **Tasks**: a task's Properties — column, type, priority, assignee, epic, tags —
  sit right under its title, above the description, so a long description no
  longer pushes them out of view.
- **Sessions & Runs**: agent CLIs raised to Claude Code 2.1.303, Codex 0.163.0,
  Cursor CLI 2026.10.18-ea085cb, Grok 1.0.62, Kiro CLI 2.32.0 and Antigravity
  CLI 1.4.2. Gemini CLI stays at 0.60.0: every newer release still stops
  `--yolo` at a prompt when the agent edits a build file.
- **Sessions & Runs**: Antigravity CLI telemetry follows the setting on the
  user's Google account (`/config` in the CLI, or the "Terms of Service & Data
  Use" step) instead of being switched off by the image, which releases after
  1.1.27 no longer allow.
- **Integrations**: the Aixle Flow app for YouTrack (1.0.2) sets itself up through
  YouTrack's own API; only the service user's tokens still go through Hub. The
  service user is now created with a random password that is never stored or
  shown, and the app uses only the `aixle-flow` user it created: any other
  account with that login stops the setup.

### Fixed
- **Workflows**: the Base Resources tab scrolls, so resources below the fold
  can be reached.
- **Sessions & Runs**: an interactive Antigravity CLI session opens at the
  prompt instead of the CLI's first-run colour scheme, terms and folder-trust
  screens.
- **Sessions & Runs**: an Antigravity CLI session no longer replaces its pinned
  CLI with the vendor's newest release a second after it starts.

## [1.4.0] - 2026-10-19

### Added
- **Admin**: the admin opens on a dashboard. Tiles show active companies by
  billing status, members and projects, and the period's worker hours, busy
  hours (and how much of them is not on a paid plan) and successful sessions.
  Below them, one row per company for a day, week, month or custom range: worker
  hours, busy hours, min/max and peak workers, utilization, queue wait, and
  successful and failed sessions, each compared with the period before, with
  whether the company pays, is on a trial, is blocked or is managed by Aixle.
  History back to 2026-09-25 fills in by itself after the upgrade.
- **Admin**: a superadmin can move a project into another company (project page
  → "Move to another company"). The board, tasks, comments, workflows, run
  history, triggers and webhook URLs keep their ids. A preflight lists who is not
  in the target company, which runs not yet started will be cancelled, which
  repositories and integrations stay behind, and which company files the project
  gets a copy of; the report stays on the project afterwards.

### Changed
- **Admin**: the admin uses the Aixle Flow theme.
- **Admin**: where Aixle hosts, a company runs free only when it is ticked
  Managed by Aixle. A worker limit can no longer be cleared unless the company is
  managed. Setting a company running by hand when it has no Stripe customer, such
  as letting a blocked one back in, now starts a new trial instead of running it
  free; it needs a card once that trial is spent. On upgrade, active companies
  that already ran free (no limit, or no Stripe customer) are ticked Managed by
  Aixle; untick one to put it on the trial.

### Fixed
- **Admin**: saving a company in the admin no longer turns its settings into a
  quoted string, quoted again on every later save. Settings already saved that
  way are restored on upgrade.

## [1.3.0] - 2026-10-17

### Added
- **Integrations**: connect Bitbucket Cloud. A workspace admin installs the Aixle
  Flow app on the workspace and connects it from **Workspace settings → Aixle
  Flow**; agents then act as the app's bot with short-lived tokens, and
  Bitbucket reports CI as it finishes. A workspace, project or repository access
  token, or a personal API token, connects without the app. Jira and Bitbucket
  are now under one **Atlassian** entry in the Connect menu.
- **Repositories**: attach Bitbucket repositories, and public repositories from
  bitbucket.org, and clone and push them in sessions. They stay attached when the
  repository or the workspace is renamed in Bitbucket.
- **Repositories**: agents open, update, comment on, review and merge pull
  requests on GitHub, GitLab and Bitbucket with the same `pull_request_*` tools.
  A merge goes ahead only if the pull request is still at the commit the agent
  reviewed, a call repeated after a timeout never opens a second pull request or
  comment, and merging can be turned off per connection. A run started from a
  tracker issue puts the issue key in its branch names and pull-request titles,
  so Jira links them to the issue.
- **Triggers & gates**: a `bitbucket_pr_statuses_completed` gate waits for every
  build status on a Bitbucket pull request's head commit — Pipelines or any
  other CI.
- **Integrations**: operators who run their own Bitbucket app set
  `BITBUCKET_FORGE_APP_ID` and `BITBUCKET_FORGE_ENVIRONMENT_ID`, and
  `BITBUCKET_FORGE_INSTALL_URL` for the install button (see
  `docs/reference/configuration.md` and `bitbucket-app/README.md`). Without the
  first two Bitbucket connects with tokens only.
- **Tasks**: a subtask's agent sees its parent epic's number, title and id, and
  `board_list_tasks` can list an epic's subtasks (`parent_task_id`).
- **Sign-in & onboarding**: an admin can skip connecting an agent during
  onboarding ("Skip for now", then confirm) and still invite members and manage
  the company. Until they connect an agent in Profile settings, they cannot start
  workflows, sessions or the Builder.

### Changed
- **Tasks**: any project member who is not a viewer can set up a board and add,
  rename, reorder or delete its columns from the personal MCP server, and a board
  template installs its columns for them. Until now only the project owner could,
  although the board screen already let every member edit columns.
- **Sessions & Runs**: a workflow run, session or Builder launch by someone with
  no agent login in the company is refused up front with "No agent credentials.
  Connect an agent in Profile settings to run workflows." It used to start and
  then end as cancelled with "Agent credential unavailable". A triggered run is
  skipped with the same reason, and a step whose agent is not connected fails
  with a message naming that agent.
- **Sessions & Runs**: a workflow step's initial context summarizes only the
  steps it depends on, directly or through others, and only the latest completed
  or skipped attempt of each. Finished steps on independent branches no longer
  appear, and a step with no dependencies gets no previous-steps summary. Files
  from earlier steps are unaffected.
- **Sessions & Runs**: when the generated context exceeds `CONTEXT_TOKEN_BUDGET`,
  every sub-step `→ data:` line in the previous-steps summary is dropped, whatever
  its length (before, a long one was only shortened), and other notes over 100
  characters are cut. A session's `context_metadata` gains a `rendering` object
  with the final size, estimated tokens, compressed sections and whether it is
  still over budget.
- **Sessions & Runs**: the Output Rules now say "Use only the MCP servers and
  tools needed for the task" instead of "Use all available MCP servers and
  tools". This is in the context of every session except the Aixle Builder's.
- **Aixle Builder**: workflow guidance favors one canonical specification,
  resources scoped to each step and reviews with distinct purposes.

### Fixed
- **Repositories**: picking the chosen integration, repository or branch again in
  **Add Repository** keeps it instead of clearing it and the fields below. When the
  integration has nothing left to add, the repository field says why: every
  repository it reaches is already in the project, or it reaches none.
- **Sessions & Runs**: a running step whose owner does not share active sessions
  now says its live view is private, and how the owner can share it, instead of
  showing "Session starting…" until the step ends.
- **Workflows**: step, sub-step, workflow and task names that an agent wrote
  HTML-escaped ("Plan &amp; release next batch") are stored and shown as plain
  text. Existing step, sub-step and task names are decoded by a migration.
- **Triggers & gates**: a GitLab pipeline webhook no longer fails with a server
  error on the first delivery each web server receives, so a CI gate on that
  pipeline resolves when the pipeline ends instead of at the next reconcile sweep.
- **Sessions & Runs**: an agent session or workflow step gets up to ten minutes to
  set itself up (skills, repositories, BMAD) before the agent starts, up from five.
  A slow package registry used to fail the step with "Unresolved exec; no
  reservation is held for this phase". The BMAD install now gives up after three
  minutes and the session goes on without it. If setup still runs out of time,
  the error says that an earlier attempt timed out or lost its worker.
- **Sign-in & onboarding**: a viewer's onboarding shows a preview of one of the
  company's workflows and its first steps. It showed the generic text whenever
  that workflow had steps, and could pick an archived workflow.
- **Tasks**: `board_get_comments` filtered by human author returns people's
  comments. The only human value it offered, `user`, matched nothing; it now
  accepts `human` (and `system`), and `user` still works as an alias.

## [1.2.2] - 2026-10-15

### Changed
- **Tasks**: in the board tasks API (`GET …/board/tasks`), `q[title_cont]` and the
  other `_cont`, `_start` and `_end` predicates now match case exactly. Use
  `q[title_i_cont]` (or `_i_start`, `_i_end`) to ignore case, as the board's search
  box does.

### Fixed
- **Repositories**: the branch picker for a GitLab repository lists all of its
  branches. It showed only the first 20 by name, so a branch further down the
  alphabet, such as `develop`, could not be picked or found by search.
- **Integrations**: the Aixle Flow app for YouTrack (1.0.1) no longer takes over
  an existing `aixle-flow` account that can sign in or has its own tokens. It
  reuses only the service user it created; any other account with that login
  stops the setup with an error, so nobody who can sign in as it gains the
  connected projects.
- **Integrations**: the YouTrack guide and the Aixle Flow app in YouTrack now
  send you to the project's **Integrations** page to connect YouTrack. They
  pointed at the Trackers page, which has no Connect button.
- **Connectors**: connecting a connector that signs in with OAuth now asks for
  offline access whenever its sign-in server offers it, so the connection renews
  itself instead of asking you to connect again once the first token expires.
  Sign-in may show a consent screen it did not show before. A connector that names
  the permissions it needs when it asks you to sign in now gets exactly those.
  Existing connections change only when they are reconnected.
- **Company settings**: a workspace's own sign-in connection to Microsoft Entra
  ID can be verified. **Verify** links the account you sign in with to yours,
  takes the address from the username when Entra sends no email, and shows on the
  Access screen why a sign-in failed. It used to fail silently and leave the
  connection *Not verified yet*.
- **Company settings**: adding an SSO connection with a name another of the
  company's connections already uses now shows an error on the name instead
  of failing with a server error. Names are saved without surrounding spaces.
- **Profile**: a Claude Design login the vendor refused stays cleared until you
  reconnect it. A session that still held the old copy no longer writes it
  back, so the server stops retrying the dead login.

## [1.2.1] - 2026-10-13

### Changed
- **Sessions & Runs**: a workflow step's agent starts with a shorter context,
  so every model call in the session costs fewer tokens. The context stops
  repeating what the agent already gets elsewhere: the step's instructions in an
  unattended run (they are already its starting prompt), the task's comments,
  the tools' descriptions, the sub-step tool notes and the outputs-directory rule.
  A task description up to 1,500 characters is shown whole instead of cut at
  500; a longer one is left to `board_get_task`. Comments are read with
  `board_get_comments`, which now takes a `limit` that returns only the newest.

### Fixed
- **Company settings**: the final invoice after cancelling a subscription now
  bills usage up to the minute of cancelling, including the hour under way,
  and is issued and charged within a few minutes instead of an hour later. The
  Billing tab shows it being prepared, then links to it. A declined final
  invoice is emailed to every admin and must be paid before a new card is added.
- **Triggers & gates**: a run started by an incoming webhook hands the request's
  JSON body to every step's agent in `/workspace/assets/webhook-payload.json`.
  It used to reach the agent only through a card the trigger created, so a
  trigger set to run without one gave the agent nothing to work on.
- **Sign-in & onboarding**: an agent login that went wrong while connecting an
  agent — a dead terminal, an auth code pasted into the shell — can be dropped
  with **Start over**, which opens a fresh login in its place. The card used to
  stay in *Connecting* on the dead terminal for up to 23 hours.
- **Profile**: the **Authenticate** dialog has the same **Start over** for a
  login that went wrong. Nothing the dropped login captured is saved.
- **Sessions & Runs**: a workflow run's Duration counts from the moment its
  first session leaves the queue, so time spent waiting for a free slot no
  longer makes a run look slower than it was. A run still waiting for its
  first session shows "—", and sorting by Duration follows the same value.
  Each session card on a run's page is timed from its session's start the same way.
- **Tasks**: run and step durations on a task's card, its runs and its
  statistics leave out time spent in the queue, matching Sessions & Runs. A
  task's total run time no longer counts each run once per step.
- **Analytics**: a workflow's total and average run time leave out queue time
  and count each run once; a run with several steps used to be counted once per step.
- **Triggers & gates**: a run's status card in Slack or Teams shows when the
  run started executing, and how long it took, without the time it waited in the queue.
- **Sessions & Runs**: a Claude Code session's terminal log scrolls back through
  the whole conversation again, live and after the session ends. It used to show
  only the last screen, frozen on the spinner.
- **Sign-in & onboarding**: a request whose query string carries `user` as a
  plain value (`?user=x`) is answered normally instead of failing with a server
  error. The sign-in rate limiter read that parameter as a nested sign-in form
  on every request, including requests to addresses that do not exist.
- **Tasks**: deleting a board column no longer runs one query per column
  transition and per remaining column. The column's transitions are removed and
  the remaining columns renumbered in a constant number of statements.

## [1.2.0] - 2026-10-09

### Added
- **Profile**: set a password under Profile → Security if you were onboarded
  without one, or change the one you have. Every set, change or reset emails
  you and signs you out on your other devices; this one stays signed in.
- **Sign-in & onboarding**: **Forgot password?** on the sign-in screen emails a
  single-use link, valid for an hour, to choose a new password.
- **Sessions & Runs**: the **Model** field in **New session** names the default
  model the session will run on (e.g. `Default · Claude Opus 4.8`), taken from
  the runtime's default in Profile, and lists it first in the dropdown. A
  runtime with no default set keeps `Default (runtime selects)`.

### Changed
- **Docs**: the User guide overview and *What Flow is* describe every way a
  run starts (column, **Run**, schedule, Slack or Teams, webhook, tracker),
  whose agent credential it runs on, the session queue, and where results go
  back — not only a card moving on the board. *Triggers & gates* adds Teams
  messages, tracker events and who a run belongs to.
- The `flow-web` image is about 130 MB smaller (about 35 MB to pull): it no
  longer carries the native extensions its gems ship for Ruby versions other
  than the one it runs. The `flow-grok` image is about 160 MB smaller (about
  65 MB to pull) without a second, unused copy of the Grok CLI binary.
- **Company settings**: cancelling the subscription stops it at once instead of
  at the end of the billing period, so workers are no longer billed for the
  rest of a month nobody wants. Usage up to the cancellation goes on a final
  invoice, and the email to admins says the subscription is cancelled. A
  cancellation already scheduled for a period's end can still be taken back
  until its date.
- **Tasks**: a link to another site in a card comment opens in a new tab, as
  one in the card description already did; links within Flow stay in the same
  tab, in the description too.
- **Templates**: links to other sites in a template's readme and setup notes,
  and in the setup page of an installed template, open in a new tab.

### Fixed
- **Sign-in & onboarding**: sign-in and magic-link rate limits now count attempts
  sent as JSON, not only form posts, so the per-account brute-force limit can no
  longer be bypassed by changing the request's content type.
- **Sessions & Runs**: usage reported for a session is accepted only when the
  batch carries that session's key. Token and cost figures can no longer be
  written to a session by anyone who has seen its (non-secret) terminal link.
- **Repositories**: `gh` inside a session is signed in for the attached GitHub
  repositories on Kubernetes deployments too, so agents can read checks, watch
  Actions runs and open pull requests without building a token by hand. Until
  now it only worked with the Docker runtime.
- **Company settings**: unticking **Managed by Aixle** on a company puts it
  on the free allowance, or stops it until a card is added if it has already
  used the allowance or its subscription has ended. It no longer shows an
  Active subscription with a Cancel button that refuses. Unticking needs a
  worker limit, as creating a paying company does. An active workspace with no
  subscription is offered **Add a card** instead of **Cancel subscription**.

## [1.1.0] - 2026-10-09

### Added
- **Tasks**: edit a comment you wrote on a card, for three hours after posting
  it.
- **Sessions & Runs**: sort the list by tokens, cost, duration or start time
  (highest first; click again to flip), and filter it by date range and by
  workflow.
- **Analytics**: every period picker offers a custom date range next to the
  presets — in project and company analytics, the Usage tab of Profile and a
  member's page — so a two-week sprint can be looked at on its own.
- **Company sessions**: the same sorting and date-range filter, plus a filter
  by project.
- **Docs**: a changelog page at `/changelog`, linked next to Docs and API in
  the docs header and from the landing page, lists every release by product
  area. It reads `CHANGELOG.md` from the public repository, and the copy the
  installation shipped with when GitHub cannot be reached.

### Changed
- **Sign-in & onboarding**: an AWS Marketplace installation opens sign-in, or
  the projects page for someone already signed in, instead of the landing
  page.
- **Sessions & Runs**: agent CLIs raised to Claude Code 2.1.294, Codex 0.161.0,
  Gemini CLI 0.60.0 and Grok 1.0.46, and Cursor CLI (2026.10.01-e373342) and
  Kiro CLI (2.28.0) are now pinned like the others instead of installing the
  vendor's newest release on every image build. Gemini CLI stays below 0.61,
  whose `--yolo` stops at a confirmation dialog whenever the agent edits a
  build file (`package.json`, a lockfile, a `Dockerfile`). Antigravity CLI
  stays at 1.1.27: 1.3.1 ignores the setting the image turns its telemetry
  off with.
- **Company settings**: on the hosted product a company created by a platform
  administrator now pays like a self-serve signup — it starts on the free
  allowance and needs a worker limit — unless it is marked **Managed by
  Aixle**. A managed company is never billed, has no Billing tab, starts with
  two workers, and only a platform administrator can change them. Companies
  that were already running with no Stripe customer are marked managed.
- Contribution rule: a pull request with a change a user or an operator can
  notice adds its entry under `[Unreleased]` in the same pull request. The
  pull-request template asks for it, and `CLAUDE.md` spells it out for agents.

### Fixed
- **Docs**: the GitHub star count in the docs header is the repository's real
  one instead of a fixed number.
- **Docs**: the navigation menu on a phone lists the docs pages again; it
  opened empty.
- **Integrations**: agents get the Slack/Teams message tools (`chat_post_message`
  and the rest) and the Azure DevOps pull request tools again; a rolling
  deploy could leave them switched off, so runs started from Slack could not
  answer in the thread.
- **Sessions & Runs**: a Gemini CLI session no longer counts its tokens more
  than once; usage now comes from one record per model response.
- **Sessions & Runs**: a Codex session stuck on the "Trust this folder?"
  dialog is recognised and stopped with an explanation again, and Codex's
  expired or reused sign-in is reported as one.
- **Sessions & Runs**: an unattended Claude Code step that an MCP server stops
  with a link to open (for example to sign in) or a form to fill in is now
  stopped with an explanation, instead of waiting for a person who never
  comes.
- **Sessions & Runs**: a finished session no longer waits, up to 20 seconds
  under load, while a workflow step's session is being prepared.
- **Aixle Builder**: starting a builder session with an expired agent login
  shows the reason instead of an error page.

## [1.0.0] - 2026-10-08

The first tagged release. The list below is everything Aixle Flow does as of
1.0.0, by product area; later releases list only what changed.

### Added
- **Companies & projects**: companies as separate workspaces; one person can
  belong to several and switch between them from the sidebar.
- **Companies & projects**: projects page with search, per-person favorites,
  project creation and transfer of project ownership.
- **Companies & projects**: light and dark theme.
- **Sign-in & onboarding**: sign-in with password, Google, Microsoft (Entra
  ID), single-use email links or passkeys; the email domain finds the
  workspace.
- **Sign-in & onboarding**: authenticator-app codes, and step-up confirmation
  when a session enters a workspace whose sign-in rules it does not yet meet.
- **Sign-in & onboarding**: email invitations that can be accepted, declined
  or used to create an account, with reminders.
- **Sign-in & onboarding**: two-step onboarding — role and agent output
  language, then connecting an agent runtime; viewers get a short tour.
- **Sign-in & onboarding**: hosted only — self-service workspace signup
  confirmed by email, and a How it works page with pricing and an ROI
  calculator.
- **Sign-in & onboarding**: public landing page, privacy policy and terms of
  service.
- **Profile**: agent runtimes Claude Code, Cursor CLI, Codex, Gemini CLI,
  Antigravity CLI, Grok and Kiro CLI, each connected per company through its
  own login in an in-page terminal.
- **Profile**: Claude Code on your own Amazon Bedrock account, connected
  through AWS IAM Identity Center, with a health check.
- **Profile**: agent logins stored encrypted, refreshed by the server and
  saved back when a CLI rotates them; a failed refresh sends an email.
- **Profile**: default agent and model; sharing your sessions with project
  members; signing out every other browser.
- **Profile**: companies you belong to, pending invitations, and leaving a
  company with a handover of the projects you own.
- **Profile**: Usage tab — your sessions, tokens and spend, and each vendor's
  quota windows with the time until they reset.
- **Profile**: Security tab — link or remove Google and Microsoft sign-in,
  manage passkeys and authenticator codes, end signed-in devices.
- **Profile**: MCP tab — a personal token that makes Flow an MCP server for
  your own agents (Claude Code, Codex, Cursor), acting with your permissions.
- **Profile**: the personal MCP server's tools cover projects, boards,
  workflows, runs, resources and catalogs, with guide prompts; you choose
  which tools it serves.
- **Overview**: project home with KPI cards and period deltas (tasks,
  sessions, runs, spend, cost per session), run outcomes, tasks per column and
  recent activity.
- **Tasks**: one Kanban board per project; each column has a purpose the agent
  receives; columns can be added, renamed, reordered, removed and collapsed.
- **Tasks**: board templates on an empty board: Simple Kanban, Dev Team and
  Full SDLC.
- **Tasks**: cards with a Markdown description, type, priority, assignee,
  tags, parent epic, subtasks, comments, attachments and a stable `#id`.
- **Tasks**: card drawer with details, latest run, run history, comments
  filterable by people or agents, and the card's time, tokens and spend.
- **Tasks**: search by title or `#id` (`/`), filters by type, assignee and
  tag, archived cards, and saved view presets, personal or shared.
- **Tasks**: `n` creates a card; multi-select moves, archives, deletes or sets
  priority, assignee or tags on many cards at once.
- **Tasks**: board activity feed, per-card movement history, and live updates
  for everyone on the board.
- **Tasks**: a column bound to a workflow starts a run when a card enters it,
  or offers Run workflow on the card; cooldown and Retry run.
- **Workflows**: workflows as graphs of sessions (steps); sessions that do not
  depend on each other run in parallel, each in its own container.
- **Workflows**: per session — instructions, persona, required runtime,
  preferred model, resources, inputs, outputs, dependencies and an optional
  BMAD Method install.
- **Workflows**: on failure fail, retry (with a limit) or skip; skip never, if
  outputs exist, or manually; human approval; sub-steps the agent checks off.
- **Workflows**: workflow-wide tools, skills, connectors, assets and
  repositories, optionally inheriting every project resource.
- **Workflows**: declared input and output files (globs allowed); a session
  receives the outputs of every session it runs after.
- **Workflows**: `@` references in instructions to assets, outputs, sessions,
  connectors, tools, skills and config items, checked as you type; a run
  certain to fail does not start.
- **Workflows**: edits kept until Save; each Save is a numbered version with
  history, diff and revert; a Save over a newer version is refused.
- **Workflows**: archive and restore, duplicate, publish to the Workflow
  Catalog, and run by hand with chosen input files.
- **Triggers & gates**: Triggers page with every trigger in the project,
  filterable by source and workflow; add, edit, switch off, delete.
- **Triggers & gates**: triggers on a task entering a column, a schedule (cron
  with time zone), a Slack or Teams message, an incoming webhook, or a task
  tracker event.
- **Triggers & gates**: off-board triggers choose whether a run gets a card
  (none, existing, create, find or create) and run as the trigger's creator.
- **Triggers & gates**: event filters, a cooldown, and de-duplication so a
  re-delivered event never starts a second run.
- **Triggers & gates**: per-project incoming webhooks verified by HMAC
  SHA-256, a shared token, a Slack signature, or nothing.
- **Triggers & gates**: CI gates hold a card on GitHub checks or Actions,
  GitLab pipelines, or Azure DevOps builds and PR policies; a step can also
  wait for a person.
- **Triggers & gates**: gates re-check the provider when a webhook is missed
  and go stale after a time limit.
- **Triggers & gates**: runs report back to their source — a status card in
  the chat thread, or a comment on the tracker issue when a run fails.
- **Sessions & Runs**: one list of workflow runs and standalone sessions, with
  filters and search.
- **Sessions & Runs**: standalone sessions with a runtime, model, persona,
  prompt, resources and interactive or automatic mode; restart from a
  finished session.
- **Sessions & Runs**: live terminal in the browser, an embedded VS Code
  editor for the session's owner, and log replay of finished sessions.
- **Sessions & Runs**: run page with steps in order, parallel steps side by
  side, approve and continue, retry, skip with a reason, and cancel.
- **Sessions & Runs**: per-session tokens and cost, secrets redacted from
  logs, failed repository clones named, and the workflow version each session
  used.
- **Sessions & Runs**: session queues — sessions wait in order for a free
  worker and say whether they wait for a slot, for capacity, or are starting.
- **Sessions & Runs**: run outputs can be downloaded, promoted to project
  assets, or reviewed in bulk to keep or dismiss.
- **Assets**: project files in nested folders — upload, rename, move,
  drag-and-drop, delete, search, and a flat All files view.
- **Assets**: multi-select move and delete, version history per file, and
  files from Slack and Teams messages saved into folders.
- **Assets**: public share links that open a file in a sandboxed viewer and
  can be revoked; agents can create them too.
- **Agents**: personas (title, persona, communication style, principles) that
  run on any runtime; version history, diff, revert and archive.
- **Wrappers**: custom tools run in a container image you choose, with files
  edited in the app; attached to workflows or sessions; versioned and
  archivable.
- **Skills**: catalog mirrored from skills.sh with install counts and security
  audit ratings; a high or critical rating asks for confirmation.
- **Skills**: hand-written skills from a SKILL.md form; installs keep a copy of
  the files; version history, diff, revert and archive.
- **Connectors**: MCP servers over HTTP, SSE or stdio, from a catalog mirrored
  from the official MCP registry or added by hand.
- **Connectors**: header and env values can reference secrets; values are never
  shown, and are cleared when the server's address changes.
- **Connectors**: OAuth 2.1 servers with discovery, automatic or manual client
  registration, shared or per-user credentials, and an email when refresh
  fails.
- **Connectors**: a changed tool list must be accepted before use; catalog
  connectors update in place; packages are pinned to exact versions.
- **Connectors**: version history, diff and revert that never store secrets;
  archive and restore.
- **Connectors**: a built-in `aixle-tools` server in every session — board,
  gates, sub-steps, assets, secrets, other sessions' status, finish or fail.
- **Repositories**: GitHub, GitLab and Azure DevOps repositories with a source
  branch, and public GitHub and GitLab repositories with no integration.
- **Repositories**: clones carry every branch and full history; `git` and `gh`
  get a short-lived token for one repository on each call.
- **Trackers**: GitHub Projects, Azure Boards, Jira, Linear and YouTrack as the
  project's trackers — primary or read-only, detach, and a board column per
  tracker state.
- **Trackers**: agent tools to search, read, create, update, move, assign and
  comment on issues, and link them to board tasks.
- **Integrations**: GitHub through the GitHub App or a personal access token,
  with CI gate webhooks and Test connection.
- **Integrations**: GitLab, self-managed included, through a personal access
  token, with pipeline hooks for CI gates.
- **Integrations**: Azure DevOps through Sign in with Microsoft or an admin
  token — repositories, pull request and build tools, Azure Boards, Service
  Hooks set up automatically.
- **Integrations**: Jira Cloud (Atlassian app or service account), Linear
  (Linear app or API key) and YouTrack Cloud or self-hosted (the Aixle Flow
  YouTrack app).
- **Integrations**: Slack — one or more workspaces, @mention triggers, the Run
  workflow message action, `/aixle run` and `/aixle status`, account linking,
  incoming files.
- **Integrations**: Microsoft Teams — approval link for a Microsoft 365 admin,
  channel and chat triggers, `/run` and `/status`, files both ways.
- **Integrations**: chat tools to post (Markdown, Slack blocks, files), read
  threads, and edit or delete messages in Slack and Teams.
- **Integrations**: Coder — agents take remote workspaces from a pool, clone a
  repository onto one, run commands over SSH and release it.
- **Secrets & Variables**: project secrets and variables, encrypted at rest and
  attached to sessions by name; values stay masked and each delivery is
  logged.
- **Members**: project members picked from the company, with an owner badge
  and removal after confirmation.
- **Analytics**: project analytics by period, scope and person — cost and
  tokens, per-runtime activity, per-workflow cost, sources, durations and an
  activity heatmap.
- **Settings**: project name, description, artifacts language (11 languages),
  reserved workers, archive and delete.
- **Aixle Builder**: describe a process in plain language; an agent acting as
  you creates workflows, steps, triggers, board columns, agents, skills and
  connectors.
- **Aixle Builder**: live terminal and activity feed, workflow checks and test
  runs, Workflows and Board tabs, and past sessions that can be resumed.
- **Templates**: public template catalog (projects, workflows, boards, agents,
  skills, connectors) from maintainer-approved publishers.
- **Templates**: install shows what is created, reused or in conflict, asks
  for settings, and ends on a setup checklist; triggers start switched off.
- **Templates**: publishing as a pull request to AixleHQ/flow-templates through
  the personal MCP server's `publish_template` prompt.
- **Workflow Catalog**: company catalog of published workflows with their
  publisher, search, and Copy & Configure into a project.
- **Company analytics**: admin view across projects — summary, cost and
  tokens, per-runtime activity, per-project breakdown and session sources.
- **Company sessions**: admin list of every session and run in the company,
  with artifact review.
- **Company assets**: company files and folders for admins, shown read-only
  inside each project's Assets.
- **Company members**: member list with search, invitations with a role
  (Admin, Employee, Viewer), resend, role changes and removal, with emails for
  each.
- **Company members**: member profile with a colleague's usage and the
  sessions they share.
- **Company settings**: name, branding (logo and colors) and the number of
  workers (concurrent sessions).
- **Company settings**: Access — the sign-in methods the workspace accepts,
  refusing changes that would lock a member out; per-company OpenID Connect
  connections (Okta, Entra, Ping and others), enabled after a test sign-in.
- **Company settings**: domain verification by DNS TXT record, so people from
  the domain can join automatically; SCIM 2.0 directory sync.
- **Company settings**: hosted billing through Stripe — free worker-hours, a
  balance banner, card checkout, cancel and resume, paying a failed invoice.
- **Docs**: documentation portal at `/docs` with search, user guide,
  integration setup and operator reference.
- Deployment modes: self-hosted (nothing metered), hosted (Stripe billing) and
  AWS Marketplace (hourly worker metering, split per company).
- Docker Compose stack (web, worker, PostgreSQL, Redis, Temporal, Traefik,
  OTLP ingest); `make setup` and `make up` start it.
- Agent sessions as Docker containers or Kubernetes pods in per-project
  namespaces; terminals and editors proxied through Traefik.
- Durable runs on Temporal that survive restarts; board-triggered runs are
  delivered at least once and never start twice.
- Company session capacity, project reservations and a queue health page in
  the admin panel.
- Platform admin panel: impersonation, restore, sign out everywhere and
  permanent delete of users; company capacity; a record browser; catalog
  syncs.
- OpenAPI explorer at `/api-docs` behind HTTP Basic auth.
- Sentry for web, frontend and worker; agent token and cost telemetry through
  OTLP ingest; S3-compatible storage; SMTP mail.
- Versioned releases: a `vX.Y.Z` tag publishes every image to
  `ghcr.io/aixlehq` as `X.Y.Z` (and `X.Y`, `X`, `latest` for a stable
  release), and web `X.Y.Z` launches agent images `X.Y.Z`.
- Agent runtimes and their CLI pins declared once, in
  `config/agent_runtimes.json`, with a weekly canary that reports pins behind
  the vendors' newest releases.
- Apache License 2.0, `NOTICE` attribution file, trademark policy
  (`TRADEMARK.md`) and third-party license inventory
  (`THIRD-PARTY-LICENSES.md`, `NOTICES.md`).
- Contributor model: individual and corporate Contributor License Agreements
  (`CLA.md`, `CLA-CORPORATE.md`) and Developer Certificate of Origin (`DCO`)
  sign-off, documented in `CONTRIBUTING.md`.
- Open-source documentation: README, ROADMAP, quickstart, user guide and
  reference.
- Community health files: Code of Conduct, Security Policy, Governance, issue
  and pull-request templates, CODEOWNERS, and this changelog.

### Changed
For deployments that ran a build from before this release:
- A release's web image launches the agent images of its own version
  (`AGENT_IMAGE_TAG` defaults to it) instead of `latest`; setting
  `AGENT_IMAGE_TAG` still overrides it. Images are no longer published from
  the `main-images` branch.
- Agent runtime images are derived from `AGENT_IMAGE_PREFIX` +
  `AGENT_IMAGE_TAG`; the per-runtime `AGENT_IMAGE_*` variables remain as
  overrides.
- Agent Dockerfiles take their CLI pin as a required `CLI_VERSION` build arg;
  `make build-agents` passes it from `config/agent_runtimes.json`.
- Every deployment input is declared in `config/settings.yml` and documented
  in `docs/reference/configuration.md`.
- The Active Record pool follows Puma's `RAILS_MAX_THREADS` default (10)
  instead of 8 connections.

### Removed
For deployments that ran a build from before this release:
- Configuration nothing read: `AUTHOR_NAME`, `AUTHOR_EMAIL`, `RAILS_PORT`,
  `TEMPORAL_UI_URL`, `REDIS_UI_URL`, `TRAEFIK_DASHBOARD_URL`,
  `TRAEFIK_CORS_ORIGINS`, `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT`,
  `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT`, `CODER_DEFAULT_TEMPLATE`,
  `CODER_MACHINE_PREFIX`, `MAX_FILE_SIZE`, `ENVIRONMENT`. Setting them now has
  no effect; they can be dropped from ConfigMaps, compose files and CI build
  args.

[Unreleased]: https://github.com/AixleHQ/flow/compare/v3.0.0...develop
[3.0.0]: https://github.com/AixleHQ/flow/compare/v2.5.0...v3.0.0
[2.5.0]: https://github.com/AixleHQ/flow/compare/v2.4.0...v2.5.0
[2.4.0]: https://github.com/AixleHQ/flow/compare/v2.3.0...v2.4.0
[2.3.0]: https://github.com/AixleHQ/flow/compare/v2.2.0...v2.3.0
[2.2.0]: https://github.com/AixleHQ/flow/compare/v2.1.2...v2.2.0
[2.1.2]: https://github.com/AixleHQ/flow/compare/v2.1.1...v2.1.2
[2.1.1]: https://github.com/AixleHQ/flow/compare/v2.1.0...v2.1.1
[2.1.0]: https://github.com/AixleHQ/flow/compare/v2.0.1...v2.1.0
[2.0.1]: https://github.com/AixleHQ/flow/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/AixleHQ/flow/compare/v1.30.0...v2.0.0
[1.30.0]: https://github.com/AixleHQ/flow/compare/v1.29.0...v1.30.0
[1.29.0]: https://github.com/AixleHQ/flow/compare/v1.28.0...v1.29.0
[1.28.0]: https://github.com/AixleHQ/flow/compare/v1.27.0...v1.28.0
[1.27.0]: https://github.com/AixleHQ/flow/compare/v1.26.0...v1.27.0
[1.26.0]: https://github.com/AixleHQ/flow/compare/v1.25.0...v1.26.0
[1.25.0]: https://github.com/AixleHQ/flow/compare/v1.24.0...v1.25.0
[1.24.0]: https://github.com/AixleHQ/flow/compare/v1.23.0...v1.24.0
[1.23.0]: https://github.com/AixleHQ/flow/compare/v1.22.0...v1.23.0
[1.22.0]: https://github.com/AixleHQ/flow/compare/v1.21.0...v1.22.0
[1.21.0]: https://github.com/AixleHQ/flow/compare/v1.20.0...v1.21.0
[1.20.0]: https://github.com/AixleHQ/flow/compare/v1.19.0...v1.20.0
[1.19.0]: https://github.com/AixleHQ/flow/compare/v1.18.0...v1.19.0
[1.18.0]: https://github.com/AixleHQ/flow/compare/v1.17.0...v1.18.0
[1.17.0]: https://github.com/AixleHQ/flow/compare/v1.16.0...v1.17.0
[1.16.0]: https://github.com/AixleHQ/flow/compare/v1.15.0...v1.16.0
[1.15.0]: https://github.com/AixleHQ/flow/compare/v1.14.0...v1.15.0
[1.14.0]: https://github.com/AixleHQ/flow/compare/v1.13.1...v1.14.0
[1.13.1]: https://github.com/AixleHQ/flow/compare/v1.13.0...v1.13.1
[1.13.0]: https://github.com/AixleHQ/flow/compare/v1.12.0...v1.13.0
[1.12.0]: https://github.com/AixleHQ/flow/compare/v1.11.0...v1.12.0
[1.11.0]: https://github.com/AixleHQ/flow/compare/v1.10.0...v1.11.0
[1.10.0]: https://github.com/AixleHQ/flow/compare/v1.9.0...v1.10.0
[1.9.0]: https://github.com/AixleHQ/flow/compare/v1.8.0...v1.9.0
[1.8.0]: https://github.com/AixleHQ/flow/compare/v1.7.0...v1.8.0
[1.7.0]: https://github.com/AixleHQ/flow/compare/v1.6.0...v1.7.0
[1.6.0]: https://github.com/AixleHQ/flow/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/AixleHQ/flow/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/AixleHQ/flow/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/AixleHQ/flow/compare/v1.2.2...v1.3.0
[1.2.2]: https://github.com/AixleHQ/flow/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/AixleHQ/flow/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/AixleHQ/flow/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/AixleHQ/flow/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/AixleHQ/flow/releases/tag/v1.0.0
