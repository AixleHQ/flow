# Inbox & notifications

Flow tells you inside the app when something needs you or when something happened to your
work: a step waiting for your decision, a run of yours that failed, a task assigned to you, a
comment on it. Everything lands in one **Inbox** for all the workspaces you belong to.

The Inbox sends no email. The emails Flow already sends (invitations, session suspension
notices, login renewals) carry on unchanged.

## Where to find it

- **Sidebar.** The **Inbox** item sits above the navigation groups. Its orange badge counts what
  you have not read yet, up to `99+`. In the collapsed sidebar the badge becomes a dot.
- **Browser tab.** The tab title starts with the same count, for example `(3) Inbox`.

Both update by themselves while the page is open.

## The Inbox page

Open it from the sidebar, or go to `/notifications`.

| Tab | Shows |
|---|---|
| **All** | everything you have not archived, newest first |
| **Unread** | only what you have not opened or marked read |
| **Needs your action** | only what still waits for you; the badge counts it |

When you belong to more than one workspace, a **workspace** filter narrows the list to one of
them. The **project** filter narrows it to one project. **Mark all as read** reads every item the
filters show.

Each item says what happened, in which project, and how long ago. Click it to go where it points
(the run, the task, the login to renew) and it is read. Items are grouped into **Today**,
**Yesterday** and **Earlier**; **Load older** shows the next 50.

The **⋯** menu on an item:

- **Mark as read** / **Mark as unread**;
- **Archive**, which takes it out of the Inbox;
- **Mute *project***, which stops notifications from that project (see [Muted projects](#muted-projects));
- **Stop notifying me about this**, which turns that kind of notification off;
- **Notification settings**.

Opening a run, a task or a review anywhere in Flow also reads the Inbox items about it, so you do not read
the same thing twice.

### Items that wait for you

Some items ask you to do something: finish a step's session, review a page, sign in again, reconnect,
answer a join request. They show a button (**Review**, **Open run**, **Reconnect**) and stay in the
**Needs your action** tab until the thing is done. Whoever does it, it is done for everyone: when
a teammate finishes the step's session, or another admin answers the join request, your item turns grey and
says who did it.

### Repeats

The same thing happening again does not add a new line while the first one is unread. A trigger
that fails ten times shows one item, "Deploy failed 10 times", pointing at the latest run; three
comments on one task show "3 new comments on #12". Once you read it, the next repeat starts a new
item.

## What you are notified about

Change any of this on **Profile → Notifications** (`/profile/notifications`). Changes save as you
make them; **Reset to defaults** puts every switch back.

### Needs your action

| Notification | Who gets it | Default |
|---|---|---|
| A step is waiting for your decision | the person whose run it is. An interactive step waits up to 23 hours for you to finish its session or skip it, then the run fails | on, and sent from muted projects too |
| A page waits for your review | the assignee of the task (or the assigned team's members) and the person whose run it is, when an automatic step opens a [review](/docs/pages#reviews); its task waits on it. Done for everyone once the review closes: a member's verdict, or someone in the page's chat | on, and sent from muted projects too |
| A comment asks you or your team | the person a task comment [@mentions](/docs/board#asking-someone-in-a-comment), or each member of the team it mentions. Done for everyone once the person, or anyone on the team, replies in the comment's thread, or someone marks it answered | on, and sent from muted projects too |
| A run is paused because the agent can't sign in | the person whose run it is; the run waits up to 12 hours for the login | on |
| Your agent login can't be renewed | the owner of the CLI login (Claude Code, Codex, Cursor…) | on |
| A connection you made needs reconnecting | the owner of the OAuth connection (connectors and integrations) | on |
| Someone asked to join a workspace you administer | every admin of the workspace; only admins see this switch | on |
| A partner agency asked to work in your workspace | every admin of the workspace who is not a partner's; done once any of them accepts or declines it on **Settings → Partner** | on |
| Sessions wait behind an interactive session | every admin and owner of the workspace, on flow.aixle.com, once sessions have waited 15 minutes because every worker is busy and an interactive session has held one at least as long. It names whose sessions those are. Done once the queue moves on; a queue that fills again is told about at most once an hour | on |

### Runs

| Notification | Who gets it | Default |
|---|---|---|
| A run failed | the person the run runs as | on, for **Runs I started** and **Runs a trigger started as me** |
| A run finished | the person the run runs as | on for **Runs I started**, off for **Runs a trigger started as me** |
| Someone else cancelled your run | the person the run runs as, when someone else cancels it | on |
| The agent hit its usage limit | the person the run runs as | on |
| New feedback on a review you asked for | the person whose session or run opened the review, when someone else reviews the page, a visitor included | on |
| A run moved between team members | both people, when a quota stop or an expired login hands a team's run to the next member ([project teams](/docs/project-teams)) | on |

A trigger that runs as you (a project team's trigger, or one set to run as a person) counts as
**Runs a trigger started as me**. The two are separate checkboxes under one switch.

### Tasks

| Notification | Who gets it | Default |
|---|---|---|
| A task was assigned to you or your team | the new assignee, or every member of the team it was assigned to | on |
| New comment on your task | the assignee (or the assigned team's members), the person who created the task, and everyone who commented on it before; not whoever the comment @mentions, who get the question instead | on |

Comments and assignments made by agents count, and name the agent.

### Personal

| Notification | Default |
|---|---|
| You were added to a team or taken out of one | on |
| Your session was suspended or can soon no longer be restored | on |
| Your role in a workspace changed | on |
| Someone accepted your invitation | on |
| One of Aixle's own apps signed in to your account | on |
| A partner agency started or stopped working with your workspace (admins) | on |
| A partner agency's people joined or left your workspace (admins) | on |
| A workflow you shared could not become a company template | on |

You are never notified about something you did yourself.

### Product updates

| Notification | Who gets it | Default |
|---|---|---|
| What's new when Aixle Flow is updated | everyone in a workspace on this installation, once it runs a new release | on |

The item lists what changed that you can see, one line per change with its area (**Pages**,
**Tasks**…), the first five at once and **Show more** for the rest. **Read the full changelog**,
or the item itself, opens the [changelog](/changelog) at that release. When the installation skipped a release,
one item covers both. It belongs to no workspace, so muting a workspace does not hold it back;
turn it off with its switch.

### Muted projects

A muted project sends you nothing, except **A step is waiting for your decision** and **A page
waits for your review**: a run that waits on you fails without the first, and a task stays on
its review gate without the second. Mute a project from an item's menu or with **Mute a project…** on
the settings page; **Unmute** brings it back.

### Muted workspaces

A muted workspace sends you nothing from any of its projects, with the same two exceptions as a
muted project. Mute one under **Mute a workspace** on the settings page; **Unmute** brings it back.
It helps someone in many workspaces, such as a [partner agency](/docs/partner-agencies)'s people,
who looks in some of them only now and then.

### Daily digest

Turn on **Daily digest email** on the settings page to get one email a day, at 07:00 UTC, of what
reached your Inbox unread since the last one, grouped by workspace. A day with nothing unread sends
nothing. It is off until you turn it on.

## Who can see an item

An item is only ever shown to the person it was sent to. It is sent only to someone who is an
active member of the workspace and, for a project's item, can open that project. Leave a
workspace or lose access to a project and its items disappear from your Inbox and your count.

## How long items stay

- read or archived items: 90 days;
- unread items: 180 days;
- items from a workspace you have left: deleted within a day (a release's item belongs to none,
  and stays);
- items about a task: deleted with the task.

## From your own agent

The personal MCP server ([MCP servers](/docs/mcp#personal-mcp-connect-your-own-agent)) has
`list_my_notifications`: your Inbox across every workspace, newest first, with a link to each
item and, for a release, what changed. It takes `unread_only`, `needs_action`, `project_id`, `limit` (up to 100) and `offset`, and
changes nothing: reading an item there does not mark it read.
