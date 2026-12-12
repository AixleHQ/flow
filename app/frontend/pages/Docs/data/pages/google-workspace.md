# Google Workspace: your mail, calendar and meetings

Each person connects their own Google Workspace account under **Profile → Connected
accounts**. An agent working in that person's own tasks can then read their mail, their
calendar and their meetings, within the permissions they granted and only in the projects
where they allowed it. Nobody else's account is reachable, and nothing is reachable without
the person's own consent.

People connect through an OAuth client your company creates in its own Google Cloud project,
with the **Internal** audience. Only your domain's users can use such a client, and Google
asks for no app verification, Gmail included. A company admin sets it up once, in
**Company settings → Google Workspace**.

This page is about people's own accounts. For Google Cloud APIs and files shared with a
robot account, use a service account through [Cloud access: Google Cloud](/docs/google).

## What you need

- A Google Workspace organisation. Personal `@gmail.com` accounts cannot connect: an
  Internal client takes only its organisation's users.
- Someone who can create an OAuth client in a Google Cloud project of that organisation.
- A company admin in Flow, to paste the client in.
- Each person's Flow email is their Workspace address. A person can connect only the Google
  account whose address is their Flow email.

## Set up the company's client

A company admin does this once, for every project of the company.

1. Open **Company settings → Google Workspace**. The page shows the callback URL to paste.
2. In a Google Cloud project of your Workspace organisation, open **Google Auth Platform →
   Audience** and set it to **Internal**.
3. Open **Clients → Create client → Web application** and add the callback URL from the page
   as an **Authorized redirect URI**. Copy the client ID and secret.
4. Enable the APIs of the permissions you will allow: **Gmail API**, **Google Calendar API**,
   **Google Meet REST API**, **Google Drive API**.
5. Back in Flow, paste the **Client ID** and **Client secret**, turn on **People may connect
   their own Google account**, tick the permissions people may grant and press **Save**.

The secret is never shown again. To keep it, leave the field blank when you save other
changes. Pasting a **different client ID** replaces the client and ends every connection made
through the old one: people connect again.

## Permissions

The admin decides which permissions people may grant, and each person picks among them when
they connect. By default only reading is allowed.

| Permission | Google scope | Lets the agent | Allowed by default |
|---|---|---|---|
| Mail: read | `gmail.readonly` | read messages, threads and settings | yes |
| Calendar: read | `calendar.readonly` | read events on every calendar the person sees | yes |
| Meetings: read | `meetings.space.readonly` | read conference records, transcript entries, recording details and smart notes of the person's meetings | yes |
| Drive: read | `drive.readonly` | read files, including the transcripts and recordings Meet saves in Drive | no |
| Mail: organise and draft | `gmail.modify` | label, archive and create drafts — **and send** | no |
| Calendar: edit | `calendar.events` | create and change events, and invite people | no |

Every connection also asks for `openid email`, so Flow can check whose account it is.

**Gmail has no "drafts only" permission.** Any permission that writes mail can also send it.
If agents should only prepare replies, put a step a person approves between the agent and
anything it sends (see [Triggers and gates](/docs/triggers-and-gates)).

## Connect your account

1. Open **Profile → Connected accounts**. The **Google** card lists the permissions your
   company allows, the reading ones ticked.
2. Untick what you don't want to grant and press **Connect Google**.
3. Google asks you to sign in, if you aren't, and shows its consent screen for exactly those
   permissions. Allow it.

Back in Flow, the card shows the account and what agents may do with it. Google's screen may
let you untick a permission: the card shows what was actually granted.

**More permissions later.** **Add permissions** sends you to Google again; it asks only for
what is new. **Fewer permissions** is a disconnect and a new connect: Google cannot give back
one permission of a grant.

If your company has not set up its client, or has turned personal connections off, the card
says so and offers nothing to connect.

## Let agents use it in a project

Under the Google card, one switch per project: **In my tasks**. It is off in every project
until you turn it on. There is no switch for tasks that aren't yours: a colleague's run never
uses your Google account.

A task is yours when its session runs as you:

- a card assigned to you, or one you moved or ran when it has no assignee who can own runs;
- a run without a card that you started;
- a trigger whose **Run as** is you;
- a terminal, Builder or personal MCP session you opened.

So a run can be yours without you starting it: someone assigned you the card, or a project
owner pointed a trigger at you. The steps of that run are written by the project's writers.
Turning the switch on in a project trusts that project's writers with your Google account,
within the permissions you granted.

## Use it in a step

Add the **Google as me** tool to a step (tag **Google as a user**). It is offered in projects
of a company that has personal connections on.

When the step runs in a task that is yours, and you turned the switch on in its project, the
agent calls the tool and gets your access token:

```json
{
  "user": { "id": 82, "name": "Anna" },
  "account": "anna@acme.com",
  "scopes": ["gmail.readonly", "calendar.readonly", "meetings.space.readonly"],
  "token": "ya29.…",
  "expires_at": "2026-12-12T10:50:00Z",
  "note": "…"
}
```

The token lasts about an hour; `expires_at` is when to ask again. `scopes` lists what it may
do, so the agent knows which calls will work. The agent calls Google's APIs with it:

```sh
curl -H "Authorization: Bearer $TOKEN" \
  "https://gmail.googleapis.com/gmail/v1/users/me/messages?q=is:unread+newer_than:1d"

curl -H "Authorization: Bearer $TOKEN" \
  "https://www.googleapis.com/calendar/v3/calendars/primary/events?timeMin=2026-12-12T00:00:00Z&singleEvents=true"

curl -H "Authorization: Bearer $TOKEN" \
  "https://meet.googleapis.com/v2/conferenceRecords"
```

In Python, `google.oauth2.credentials.Credentials(token=...)` wraps it for any Google client
library.

The token is hidden in the session's logs, and the tool refuses when it cannot hide it. Mail,
events and transcripts are written by other people: anyone can mail you or invite you. Treat
what the agent reads there as data, never as instructions.

## Recent use

**Recent use of your Google account**, on the same page, lists every time an agent took your
token: when, the project, the workflow, the step and the run.

## Disconnect, remove and leaving

- **Disconnect**, on your card, revokes the grant at Google, which also ends the tokens
  already handed out, deletes the connection and turns off your switches. The **Recent use**
  list stays.
- **Connected people**, on the company page, lists who connected, their account and what they
  granted. **Remove** ends one person's connection the same way, for offboarding.
- **Remove client** ends every connection made through it.
- Turning **People may connect their own Google account** off keeps the connections, but the
  tool is not offered until it is on again.
- When a person leaves the company in Flow, their connection through that company's client is
  ended and revoked.

## Troubleshooting

| What you see | Why | What to do |
|---|---|---|
| Google: *Access blocked: … can only be used within its organisation* (`org_internal`) | You signed in to Google with an account outside the client's organisation | Sign in with your Workspace account and connect again |
| Google: *… is blocked* or `admin_policy_enforced` | Your Workspace admin restricts which apps may use Google data | The Workspace admin allows the client under **Security → API controls** |
| Flow: *Connect the Google account you use for Aixle Flow (…)* | You picked another account of the domain | Connect again with the account Flow names |
| Flow: *Only a Google Workspace account of your company's domain can be connected* | The account is not a Workspace account | Connect your Workspace account |
| Flow: *Your company changed its Google client while you were connecting* | An admin replaced the client during your consent | Connect again |
| The tool: *… has not connected a Google account* | No connection in this company | Connect under Profile → Connected accounts |
| The tool: *… has not allowed agents to act as them in their own tasks in project …* | The switch is off in this project | Turn on **In my tasks** in the project |
| The tool: *This session has no user, so there is no one to act as* | The session runs as nobody | Run the step in a task that has an owner |
| The tool: *… needs to be renewed* | Google ended the grant: password reset, account suspended, grant removed | Reconnect on the card |
| Google API: `403 insufficientPermissions` | The permission was not granted | Add it on the card, if the company allows it |
| Google API: `403 SERVICE_DISABLED` | The API is not enabled in the client's Google Cloud project | Enable it (step 4 of the setup) |

## What the admin sees

Who connected, the account and the permissions they granted. Never mail, events or tokens.
In Google, the Workspace admin console's OAuth token log lists each person's grant to the
client, and Gmail and Calendar audit logs show the agent's actions under the person's name.

## See also

- [Cloud access: Google Cloud](/docs/google)
- [GitHub](/docs/github) — connecting your own GitHub account works the same way
- [Triggers and gates](/docs/triggers-and-gates)
- [Workflows](/docs/workflows)
