# Connecting Microsoft Teams

This page is about the Microsoft Teams chat app. Teams of project members that
share runs between their agent subscriptions are
[Project teams](../design/project-teams.md).

Microsoft Teams connects for the whole **company** or for **one or more of its
projects**. A company-wide connection serves every project in the company; a
project connection serves that project alone, with its own channels. From then
on:

- people start workflows by mentioning the app in a connected channel or group
  chat (a **Chat message** trigger), or start one themselves with **Run
  workflow** or `/run`;
- the thread a request came from gets a status card that follows the run;
- agents in workflow steps post, edit, delete and read messages with the
  `chat_*` tools, and send and receive files.

Approvals and gates are answered in Flow, not in Teams. The app has no buttons
yet.

---

## Connect your organization

A Teams connection is approved by an administrator of your Microsoft 365
organization, who does not need a Flow account.

1. On a project's **Integrations** page choose **Connect → Microsoft Teams**,
   then who can use it: **Every project in the company** (company admins only,
   and their default) or **Only this project**, and **Continue**. Any other
   member who can change the project connects it for that project. For **Only
   this project**, name the **Microsoft 365 organization** by its domain
   (`contoso.com`) or tenant id: one your company already approved connects the
   project at once, with no new approval and no link. Leave it empty, or name a
   new one, to get an approval link.
2. Flow shows an **approval link**. Copy it and send it to your Microsoft 365
   administrator. The link works for 7 days and is shown only once. If it is
   lost, or later, choose **New approval link** on the row (a company admin's,
   for a company-wide connection); the old link stops working.
3. The administrator opens the link, leaves **Also give access to files shared
   in Teams** checked or clears it, and selects **Sign in with Microsoft to
   approve**. Microsoft shows one consent screen for everything Flow asks for.
   Granting it takes a Global Administrator or Privileged Role Administrator;
   with the box cleared, a Cloud Application Administrator or Application
   Administrator can grant it too. Microsoft stops any other role, Teams
   Administrator among them, at a screen asking for an administrator's
   approval, and a request sent from there never reaches Flow. When a sign-in
   binds nothing, the approval page shows Microsoft's or Flow's reason.
4. The organization is now connected. The row on the **Integrations** page
   shows its domain and who approved it.

Several companies can connect the same organization, each with its own
administrator approval and each once. Each reaches only the channels connected
to it, and its agents edit and delete only the app's messages posted for it.

### One project or the whole company

A company connects each organization for the whole company, or for any number of
its projects. A project connection is invisible to the company's other projects:
their triggers, channel lists, agents, help and **Run workflow** list never see
it, and a channel connected through a project connection belongs to that project.
The same organization can be connected for several projects without a fresh
Microsoft 365 admin approval: name it in the connect dialog and the project
reuses the company's approval, even when the company has approved several
organizations. Flow does not list them, so that a project does not learn which
organizations the company works with; type the domain the connection's row shows,
or the tenant id. A company admin can also connect it for the whole company,
which serves every project that has no connection of its own and can sit
alongside project connections. A company-wide connection is never narrowed: to
scope a project, connect again for that project. Moving a project to another
company switches its project connection off.

### File access

File access is the Microsoft permission `Files.ReadWrite.All`. Flow needs it to
read files people attach in channels and group chats, and to save files into
channels. With the box checked it is part of the one consent screen. The
administrator may leave it out: everything else works without it, and the row
shows **files off**. They can grant it later with **Grant file access** on the
approval page, from a new approval link.

Flow uses the permission only for:

- files attached to a message that addressed the app;
- files it saves into the `Aixle` folder of the channel a run answers in.

### Add the app in Teams

Approving also publishes the Aixle Flow app to the organization's Teams apps:
Flow does it as the administrator who signed in, so nobody downloads or uploads
anything. Microsoft allows this only for a role that may manage Teams apps,
such as Global Administrator or Teams Administrator. When the approver's role
cannot, the approval page offers **Download the Teams app** instead, for a
Teams administrator to upload in the Teams admin center (**Teams apps → Manage
apps → Upload new app**). Signing in to approve again, with a new approval link,
publishes a newer version of the app the same way.

Then people add the app to the teams and group chats where it should listen, or
open it for a 1:1 chat. When the app joins a team, it learns the team's channels
and says hello once. In teams with more than 100 members it stays quiet.

The package asks Teams for two resource-specific permissions, which apply only
to the teams and chats the app is added to:

| Permission | What Flow uses it for |
| --- | --- |
| `ChannelMessage.Read.Group` | Reading a channel thread for `chat_read_thread`, and the files on a message |
| `ChatMessage.Read.Chat` | The same in group chats |

Teams delivers every channel message to an app with these permissions. Flow
drops on arrival every message that does not mention the app, and stores
nothing from it.

---

## Connect a channel

Flow reaches only the channels and group chats connected to your company. A
trigger listens in one of them, and agents post, read and edit only there (and
in the thread a run came from). A channel is connected from inside it, by
someone who is in it.

1. Ask for a code in Flow: in a chat trigger, next to **Channel**, choose
   **Connect a new channel…**; or on the Teams row of the **Integrations** page
   choose **Channels → Connect a channel**, for one that workflows only post to
   (a code asked for there works only in that row's organization). Say which
   conversation the code is for: **Team / Channel** for a channel (every team
   has a General, so the team is required), or a group chat's name. A group chat
   without a name gets one in Teams first.
2. Add **Aixle Flow** to the team or group chat if it is not there yet.
3. In the channel, type `@Aixle Flow`, pick the app from the list, and paste the
   rest of the line the dialog shows: `connect aixle-7F3K9QXM`. A mention typed
   as plain text does not reach the app.
4. The app answers in the thread, for everyone there to see, which company the
   conversation is now connected to (or, through a project's own connection, that
   it serves one project of that company) and, for a trigger, what starts it
   there. It names no person and no project. The dialog in Flow shows it as
   connected.

A code works once, for ten minutes, and only in the conversation it names:
posted anywhere else it connects nothing, and still works where it belongs.
Anyone who can change a project can ask for one. A code sent in a 1:1 chat is
refused: a 1:1 chat cannot be connected. When a code cannot be used the app
says so at most once a minute to the same person, and the dialog in Flow says
why. The connection belongs to the company, so every project in it can use the
channel.

Each connected channel on the Teams row links to the message the code was posted
in (**View in Teams**). To disconnect a channel, choose **Disconnect** next to it. The
app says in the channel that your company disconnected it, and triggers that
listened there switch off and need a new channel.

---

## Start a workflow from Teams

On the workflow, open **Triggers → Add a trigger**. Under **Trigger type**,
choose **Chat message**, then:

- **Messenger**: **Microsoft Teams**.
- **Channel**: the one channel or group chat the trigger listens in. Pick one
  connected to your company, or choose **Connect a new channel…** (see
  [Connect a channel](#connect-a-channel)). A trigger without a channel cannot
  be switched on and shows **Needs a channel**.
- **Text match** and **Pattern** limit the trigger to some messages: **contains**,
  **equals**, **regex** or **starts with**. Leave **Pattern** blank to accept
  every message.
- **Cooldown (s)**, **Report back in the thread** and **Subject** work as for
  every chat trigger; see below.

### What counts as addressing the app

- In a channel or group chat, a message must **mention** the app: pick it from
  the `@` list. Typing `@Aixle Flow` as plain text is not a mention, and Teams
  does not tell the app about it.
- A 1:1 chat with the app starts no trigger. Use **Run workflow** or `/run`
  there instead.

The pattern is matched against the message without the mention, ignoring case.
A link that Teams shows as its page's title reaches the workflow as the title
followed by its address in brackets, and the pattern sees it that way too.

### Asking what is available: help

Mention the app with `help`, or type `/` in a channel or group chat and pick
**help** from Aixle Flow. It replies with the triggers that apply to that
conversation, in every project of the company; asked with `/help`, the reply is
private, visible only to you. It also replies this way when a mention matches no
trigger. `help` and `connect` are reserved, so no trigger can use them as a
pattern.

A message sent to the app privately (through `/`) never starts a trigger: the
run's status card would appear where everyone sees it. The app answers that
mentioning it, or `/run`, is how to start one.

### Starting a workflow yourself: Run workflow and /run

These start a workflow as **you**, without a trigger:

- **Run workflow** on any message: open the message's **⋯** menu → **Apps** →
  **Aixle Flow** → **Run workflow**. Pick a workflow, add notes if you like,
  and **Run**. The message's text (and your notes) is the request, and the
  status card follows the run in that message's thread.
- **`/run`** in a channel or chat: the app answers privately with the same
  list. In a channel, the run gets a thread of its own, opened by a line saying
  who started which workflow.

The list holds the workflows of the connected company you may start in Flow
(projects where you can start runs), and only those that can run without a
person: every step must allow running unattended. The run belongs to you and
uses your credentials, and its status card says who started it.

The first time, the app asks you to **link your Aixle account**: the link opens
Flow, where you are signed in, and asks you to sign in with the Microsoft
account you use in Teams. Once linked, Teams knows you as that Flow user. The
link expires after an hour, works only for the Teams account it was sent to,
and does not add a way to sign in to Flow. A person who already signs in to Flow
with Microsoft is recognized without linking.

### Recent runs: /status

`/status` lists, privately, the last ten runs started from that conversation in
the past 30 days, by a trigger or by someone, with their state and links. It
needs a linked account and shows only runs of projects you can open in Flow.
In a 1:1 chat with the app, type `/run` or `/status`.
`run` and `status` are reserved like `help`: no Teams trigger can use them as
its pattern.

### The status card

With **Report back in the thread** set to **A status card that follows the run**
(the default), the app posts one card in the thread and edits it as the run
moves:

| The run | The card |
| --- | --- |
| Accepted, waiting to start | ⏳ Accepted — the workflow and run number |
| Running | ▶️ Running, since when |
| Completed | ✅ Completed, and how long it took |
| Failed | ❌ Failed, with the failed step and its error |
| Cancelled | ⏹️ Cancelled |
| Not started (cooldown, or a step needs a person) | ⏭️ Not started, and why |

Each card for a run links to it. **Only when a run fails** posts one message on
failure instead, and **Nothing** keeps the thread quiet.

### Who the run belongs to

A Teams-started run belongs to whoever **Runs as** names on the trigger — the
person who added it, unless it was pointed at another member or at a [team](../design/project-teams.md),
which hands each run to one of its members — and it uses their credentials, as
with Slack. Anyone in the organization who can address
the app in an accepted conversation can start it. Flow records who asked: it is
shown on the run page, and an agent sees the sender's name. A sender who signs
in to Flow with Microsoft, or has linked their Teams account, is recognized as
that Flow user. Flow never matches people by email address. A run someone
starts themselves with **Run workflow** or `/run` belongs to them instead.

### What the run receives

- **The message**, with the name of the person who sent it.
- **Where to reply**: the channel thread or group chat it came from.
- **Attached files**, saved into the project's assets in a `teams` folder and
  passed to the run: up to 10 files of up to 50 MB each. They need file access;
  without it the files are left out. Images pasted into the message are included
  even without it.

---

## Tools

| Tool | What it does |
| --- | --- |
| `chat_post_message` | Sends Markdown `text`, an `adaptive_card`, files, or a mix, and can mention people so Teams notifies them. Returns the message id. `new_thread: true` starts a new thread in the channel. |
| `chat_read_thread` | Reads the latest messages of a channel thread or a group chat, oldest first. Each message has its author's name (`from`) and Microsoft Entra object id (`user_id`). In a 1:1 chat Teams gives apps no history, so it returns the message that started the run. |
| `chat_update_message` | Replaces a message the app posted. |
| `chat_delete_message` | Deletes a message the app posted. |

The same tools work in Slack, and they answer in whichever messenger the run
came from. A session reaches only the Teams installs in its integration set (the
ones attached to its workflow or step, or chosen in the new-session form, plus the
one that started the run); the tools take an optional `integration_id` for the
case of several. In a run that started from Teams, the conversation and thread default
to the triggering message. Elsewhere, pass `provider: "teams"` and a
`conversation` connected to your company: `Team/Channel`, a channel name, or its
id. The tools refuse one that is not connected, and list the ones that are.

- **Adaptive Cards** up to version 1.5. Cards with `Action.Submit` or
  `Action.Execute` are refused, because nothing receives their clicks yet;
  `Action.OpenUrl` works.
- **Mentions.** `mentions` takes up to 20 `user_id`s from `chat_read_thread`,
  and `mention_thread_starter: true` adds whoever wrote the thread's first
  message (in a group chat, the person whose message started the run). They are
  named at the start of the message, and Teams notifies them. Only people in
  the conversation can be mentioned, for a channel the members of its team: for
  anyone else the tool posts nothing and says who. In a run started from Teams
  the agent is also given the sender's id.
- **Throttling.** When Teams throttles the app, the tool returns `rate_limited`
  with when to retry, rather than waiting.

### Sending files

| Where | How the files arrive |
| --- | --- |
| Channel, with file access | Saved into the channel's files, in an `Aixle` folder, and linked in the thread |
| 1:1 chat | Teams asks the person to accept the file, then saves it in their OneDrive |
| Group chat, or a channel without file access | Saved as project assets in Flow, and linked from the chat |

---

## Disconnecting

**Remove** on the Integrations row (company admins for a company-wide
connection; anyone who can change the project for a project connection)
disconnects the organization. The app stays installed in Teams until an administrator removes
it there, but Flow no longer acts on its messages. Its channels are disconnected,
and the chat triggers that listened there switch off and need a new channel.
Other companies that connected the organization keep working.

If someone mentions the app from an organization that is not connected, it
answers at most once a day per conversation that the organization has not
connected Flow yet.

Deleting the **Aixle Flow** enterprise application in Microsoft Entra removes
everything the organization granted it, including what Teams granted when the
app was added to each team. To connect again, approve again, then remove and
add the app in each team so it can read their threads.

---

## Self-hosted: the Teams app

The operator registers one bot for the whole deployment. Every customer
organization uses that same bot.

1. **Microsoft Entra app registration** (in the operator's own tenant):
   - Supported account types: accounts in any organizational directory
     (multitenant). No personal Microsoft accounts.
   - A certificate credential. Flow signs in with it. A client secret is for
     development only.
   - Redirect URIs (Web):
     `<PROTOCOL>://<DOMAIN>/integrations/teams/callback` and
     `<PROTOCOL>://<DOMAIN>/integrations/teams/file_access/callback`.
   - **Token configuration → Add groups claim → Directory roles**, so the
     administrator's sign-in carries their roles (`wids`). Without it, every
     approval is refused.
   - **API permissions**: add the Microsoft Graph application permission
     `Files.ReadWrite.All` and the delegated permission
     `AppCatalog.ReadWrite.All` (publishing the app as the approving
     administrator). Do not grant admin consent for your own tenant
     unless your own organization will connect too. Each customer's
     administrator grants it for their organization.
2. **Azure Bot** resource, in a subscription of the same tenant:
   - Type: single tenant, using the app registration above.
   - Messaging endpoint: `https://<DOMAIN>/webhooks/teams/activities`.
   - Channels: add **Microsoft Teams**.
3. Configure the deployment:

   ```bash
   TEAMS_APP_ID=<application (client) id>
   TEAMS_HOME_TENANT_ID=<the tenant id of the app registration>
   TEAMS_PRIVATE_KEY=<the certificate's private key, PEM>
   TEAMS_CERT_THUMBPRINT=<the certificate's SHA-1 thumbprint, hex>
   ```

   When Microsoft sign-in already uses the same app registration, Flow falls
   back to `MICROSOFT_CLIENT_ID`, `MICROSOFT_PRIVATE_KEY` and
   `MICROSOFT_CERT_THUMBPRINT`; then only `TEAMS_HOME_TENANT_ID` is needed.

Until the app id, the home tenant and a credential are set, projects are not
offered Microsoft Teams. `TEAMS_ALLOWED_TENANT_IDS` (comma-separated) limits
which organizations may connect, for example to your own.

The app package is built by Flow for the deployment's own bot, so there is
nothing else to edit. Raise `Teams::AppPackage::VERSION` when the manifest
changes, so organizations can tell their installed package is older.
