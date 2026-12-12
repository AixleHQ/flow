# Personal Google connections: agents use a person's own mail, calendar and meetings

Built: the company client and personal connections (§12 steps 2, 3 and 6). Bot roles on the
same client (step 4) are not built, and the spike of step 1 has not been run. Where the build
departs from the proposal:

- **The tool is not offered while personal connections are off**, rather than offered and
  refusing: its availability is `GoogleWorkspace.personal_connections?` for the project's
  company. The Connected accounts card then reads as not set up, and an existing connection
  can still be disconnected there.
- **Google's own consent errors** (`org_internal`, `admin_policy_enforced`) are shown by Google,
  or come back as Flow's generic "Connection was cancelled". Flow names the account to connect
  only when the account is another one of the domain (§10).
- **A refused refresh is per connection.** `invalid_client` is handled like `invalid_grant`:
  that connection is marked and the tool answers that it needs renewing. Nothing marks every
  connection of the client at once or asks the admin for the client again.
- **Replacing the client ID ends every connection** made through the old client, with
  revocation at Google, in the same save. Google connections are not bound to the
  deployment's configured client the way GitHub's, GitLab's and Bitbucket's are
  (`OauthCredential::CLIENT_BOUND_PROVIDERS`): the company's client is the binding.
- **The consent refusal is the user-token family's own text**: "<name> has not allowed agents
  to act as them in their own tasks in project <project>."
- **The project switch is labelled "In my tasks"**, with the warning of §9 above the table.
- **Leaving is a revoked membership.** A suspended membership keeps the connection, and the
  tool's membership check refuses it.

A person connects their own Google Workspace account under Profile → Connected accounts,
the way they connect GitHub. An agent working in that person's own tasks can then read
their mail, their calendar and their meetings' transcripts, within the permissions they
granted, in the projects where they allowed it. Nobody else's account is reachable, and
nothing is reachable without the person's own consent.

This document extends [Google Workspace & Cloud](./google-integration.md) and follows the
pattern of [agents acting as the user on GitHub](./github-user-identity.md). It says only where
it differs from them.

## 1. The problem

The ask: every person gets help with their own mail and meetings. "Prepare me for
tomorrow's meetings", "sum up what I missed in yesterday's call", "sort my inbox and draft the
replies".

What the Google design offers, and why it does not cover this:

| Option | Why it does not fit |
|---|---|
| A service account ([§3.1](./google-integration.md#31-service-account)) | No mailbox. It reads only calendars and files people share with it, and the domain's external-sharing policy may stop even that |
| A bot user ([§3.2](./google-integration.md#32-bot-user), plan in [§17](./google-integration.md#17-plan-the-google-workspace-integration-bot-roles)) | One shared account per project. It reaches a person's mail only if they forward it, and their calendar only if they share it. Right for a team inbox, wrong for "my inbox" |
| Domain-wide delegation | Dropped ([decision 8](./google-integration.md#2-decisions)): Flow alone would decide whose mailbox a token opens, for every mailbox in the domain |
| Adding Gmail and Calendar scopes to Flow's Google sign-in | Flow's sign-in client is Flow's own, an External app. Gmail's restricted scopes on it need Google's verification and a yearly security assessment, and every person signing in would face a consent screen for their mail. The bot design rejected a Flow-owned client for the same reason ([§5.4](./google-integration.md#54-bot-consent)) |

A personal connection is what is left: each person consents for themselves, to an OAuth
client their own company created.

## 2. Decisions

1. **A person connects their own account, by their own consent.** Google becomes a fourth
   provider on Profile → Connected accounts, beside GitHub, GitLab and Bitbucket. The token
   is an `OauthCredential` owned by the person, on the unified OAuth engine, refreshed by its
   sweep.
2. **Through the company's Internal OAuth client, never Flow's sign-in client.** The client
   is the same kind the bot design uses: created by the customer in their own GCP project,
   audience **Internal**. Only the domain's users can consent, and Google asks for no
   verification, Gmail's restricted scopes included. Two consequences:
   - a connection is a separate step after signing in, never part of the sign-in;
   - only Google Workspace accounts can be connected, not personal `@gmail.com` ones.
3. **One client per company, set up by a company admin.** A person connects once, for every
   project of the company, so the client cannot belong to one project. It moves to the
   company: **Company settings → Google Workspace**. A company admin manages it, because it is
   the company's app in Google and it opens the mailboxes of everyone who connects. This
   changes §17 of the Google design. The project's bot roles keep their project integration,
   but use the company's client instead of one of their own (§8).
4. **Only the person's own account.** The Google account must be the person's Flow address:
   the `email` Google returns must equal the person's email, case aside. A shared mailbox
   such as `support@` is a bot role, not a personal connection.
5. **The admin decides which permissions can be asked for, and the person picks among them.**
   The client's page lists permission presets (§4). By default only reading is allowed: mail,
   calendar and meetings. A preset that writes has to be allowed by the admin and then picked
   by the person.
6. **Consent per project, in the person's own tasks only.** It is the `act_as_consents` row
   GitHub uses, with provider `google`. Only `in_own_tasks` is offered. "Use my Google account
   in tasks that aren't mine" is not offered: it would let a colleague's run read the person's
   mail and put it in front of that colleague. Off by default in every project.
7. **The agent asks a tool for the token**, as with GitHub: `google_user_token` (§6). It joins
   the user-token tool family, with its checks, issuance record and log redaction. The token
   is never in a config item, an environment variable or a file the platform writes.
8. **The token carries every permission the person granted.** It is the person's access
   token, refreshed by Rails. Nothing narrows it per project or per step: the narrowing is the
   permission picks of decision 5. Whether Google would issue a narrower token on refresh is
   for the spike to check (§12).
9. **Impersonation changes nothing**, as with GitHub: an operator impersonating a person can
   neither connect, nor disconnect, nor change a consent.

## 3. How it works

```
 Customer's Google                               Flow
 ─────────────────                               ────
 GCP project                                     Company settings → Google Workspace
   OAuth client "Aixle Flow" (Internal, web)       client ID, secret
   Gmail, Calendar, Meet APIs enabled              permissions people may grant
 Workspace                                         who connected (name, account, permissions)
   anna@acme.com                                 Profile → Connected accounts (Anna)
                                                   Google: anna@acme.com, mail read, calendar read
                                                   project "Sales": in my tasks ✓

 Connect:
 browser (Anna)          Rails                                    Google
   Connect Google ─────▶ state, PKCE, scopes Anna picked
                ◀─────── redirect: client_id, access_type=offline, prompt=consent,
                         include_granted_scopes=true, hd=acme.com, login_hint=anna@acme.com
   consent ───────────────────────────────────────────────────────▶
                ◀──────── code ────────────────────────────────────
                ──────▶ exchange code ───────────────────────────▶
                        ◀──── refresh token, access token, ID token, granted scopes
                        check email == anna@acme.com, store credential

 Run of a step in a task that is Anna's (session.user = Anna):
 agent                    Rails
   google_user_token ───▶ session user, membership, connection, consent in this project
                          fresh access token (refresh if under 10 minutes left)
                          record issuance, arm log redaction
            ◀─────────── token, account, granted scopes, expiry
   curl -H "Authorization: Bearer …" https://gmail.googleapis.com/gmail/v1/users/me/messages
```

Setup, once per company:

1. A company admin opens **Company settings → Google Workspace**. The page shows Flow's
   callback URL and the console steps.
2. In a GCP project of their Workspace organisation, someone sets the OAuth consent screen's
   audience to **Internal**, creates an OAuth client of type *Web application* with that
   callback URL, and enables the APIs of the permissions the company will allow (Gmail,
   Calendar, Meet, Drive). They paste the client ID and secret into Flow.
3. The admin turns on **People may connect their own account** and ticks the permissions
   people may grant.

Then, per person:

1. **Profile → Connected accounts → Google → Connect.** The person ticks the permissions they
   grant, from those the admin allowed, and goes to Google. Google shows the consent screen for
   exactly those, and they allow it.
2. **Per project**, a switch: *Agents may use my Google account in my tasks*.
3. A workflow editor adds the **Google as me** tool to a step. When the step runs in a task
   that is the person's, the agent calls the tool and gets a token.

**More permissions later.** *Add permissions* on the card sends the person to Google again
with the larger set and `include_granted_scopes=true`. Google asks only for what is new.
**Fewer permissions** is a disconnect and a new connect: Google has no way to give back one
scope of a grant.

**Whose task it is.** It is the session's user, `session.user`, set once when the session is
created ([GitHub design §2.4](./github-user-identity.md#24-the-sessions-current-user-is-sessionuser)):

- for a card, its assignee if they can own runs, otherwise whoever moved the card or pressed
  **Run**;
- for a run without a card, whoever started it;
- for a trigger, its run-as user;
- for an interactive session (terminal, Builder, the personal MCP server), whoever opened it.

So a run can be the person's without the person starting it: someone assigned them the card,
or a project owner or company admin pointed a trigger at them. §9 says what that means.

## 4. Permissions

The admin allows presets, and the person picks among them. Each preset is one or more scopes:

| Preset | Scopes | Lets the agent | Default |
|---|---|---|---|
| Mail: read | `gmail.readonly` | read messages, threads and settings | allowed |
| Calendar: read | `calendar.readonly` | read events on every calendar the person sees | allowed |
| Meetings: read | `meetings.space.readonly` | read conference records, transcript entries, recordings' metadata and smart notes of the meetings the person can reach | allowed |
| Drive: read | `drive.readonly` | read files, including the transcript and recording files Meet saves in Drive | not allowed |
| Mail: organise and draft | `gmail.modify` | label, archive, create drafts. **Also send**: see below | not allowed |
| Calendar: edit | `calendar.events` | create and change events, invite people | not allowed |

Every connection also asks for `openid email`, which Flow needs to check whose account it
is (decision 4).

**Gmail has no "drafts only" permission.** `gmail.compose` is "Manage drafts and send
emails", and `gmail.modify` includes sending too. So any preset that writes mail can send it,
and the page says so where the admin allows it and where the person picks it. The way to keep
an agent's mail as drafts is a step a person approves before anything is sent, which the page
recommends, or a draft tool that keeps the token on the server (§13).

**Google may grant less than was asked.** Its consent screen can let the person untick a
permission. Flow stores the scopes the token response names, shows them on the card, and the
tool returns them, so the agent knows what it may do.

## 5. Data model

- **The client.** An `Integration` with provider `google_workspace` and no project
  (`project_id: nil`), one per company. It holds an `OauthClient` of source `manual`.
  `oauth_clients` gets a nullable `integration_id`. A manual client then belongs to exactly one
  MCP server or one integration, where today it must belong to an MCP server. `settings`:
  `personal_connections` (boolean) and `personal_presets` (the presets people may grant).
- **The connection.** An `OauthCredential` with `owner: user`, `provider: "google"` and the
  company's client. The existing unique index on `(owner, oauth_client, provider,
  mcp_server)` gives one connection per person per company. A person in two companies with two
  Workspace domains has two. The identity is in `metadata["google_user"]`: `sub`, `email`,
  `hd`. `IDENTITY_FIELDS` gets the `google` entry.
- **The consent.** `act_as_consents.provider` admits `google`. `in_others_tasks` stays false
  for it: the controller refuses to set it, and the page has no switch for it.
- **The issuance.** `user_token_issuances` rows with `provider: "google"`,
  `tool_name: "google_user_token"`, `target_login` = the account's email and
  `repository_full_names: []`. A new nullable `scopes` column holds the scopes the token
  carried.
- **The OAuth engine.** A `google` registry entry:
  - Google's fixed endpoints (`https://accounts.google.com/o/oauth2/v2/auth`,
    `https://oauth2.googleapis.com/token`, revocation `https://oauth2.googleapis.com/revoke`)
    and `owner_types: %w[User]`;
  - **a client per company.** It is resolved from the company's integration, where every
    entry today reads one client from `Settings`. The signed state carries the company, so the
    callback uses the client the request started with;
  - **the scopes of the request**, the person's picks, rather than fixed in the entry;
  - **extra authorization parameters**: `access_type=offline`, `prompt=consent` (Google returns
    a refresh token only on the first authorization, and a reconnect must get one),
    `include_granted_scopes=true`, `hd` and `login_hint` from the person's email;
  - **an identity hook** that reads the ID token and refuses a connection whose `email` is not
    the person's, or whose `hd` is not that email's domain, before anything is stored.

## 6. The tool

`google_user_token`, in `app/services/internal_tools/`, built like `github_user_token`:

```ruby
tags :google_identity          # new TagCatalog entry, label "Google as a user", ui_visible: true
availability ->(ctx) { ctx.project.present? && GoogleWorkspace.personal_connections?(ctx.project.company) }
unavailable_message "Your company has not set up Google Workspace for personal connections."
read_only true; destructive false; idempotent false; open_world true
```

No parameters. It runs the steps of `InternalTools::Concerns::UserTokenContext`, in order:

1. **The user** is `session_user`. With none: "This session has no user, so there is no one to
   act as."
2. **Membership.** The user is authenticatable, an active member of the session's company, and
   a member of the session's project.
3. **Connection.** A Google credential of the user's on the company's current client, not
   revoked. Otherwise: "<name> has not connected a Google account. They can connect one under
   Profile → Connected accounts."
4. **Consent.** `ActAsConsent.allows?(…, provider: :google, scope: :own)`. Otherwise:
   "<name> has not allowed agents to act as them in their own tasks in project <project>."
5. **Fresh token.** Refreshed when under 10 minutes are left. `ReauthRequired` answers
   "<name>'s Google connection needs to be renewed under Profile → Connected accounts."
6. **Record and arm.** One `UserTokenIssuance` row, then `Sessions::SecretRegistry.publish!`.
   If arming fails, the tool refuses.
7. **Answer:**

```json
{
  "user": { "id": 82, "name": "Anna" },
  "account": "anna@acme.com",
  "scopes": ["gmail.readonly", "calendar.readonly", "meetings.space.readonly"],
  "token": "ya29.…",
  "expires_at": "…",
  "note": "<UserTokenContext::NEVER_POST>"
}
```

`UserTokenContext` assumes repositories today (`collect_repositories`,
`no_repositories_message`). That part becomes optional: a provider that covers no repositories
supplies none, and the step that refuses an empty list is skipped for it.

No `google_user_token_for` (decision 6). The pull-request tools' server-side pattern, where
the token never leaves Rails, is the model for a draft tool if one is built (§13).

How an agent uses the token:

```sh
curl -H "Authorization: Bearer $TOKEN" \
  "https://gmail.googleapis.com/gmail/v1/users/me/messages?q=is:unread+newer_than:1d"

curl -H "Authorization: Bearer $TOKEN" \
  "https://www.googleapis.com/calendar/v3/calendars/primary/events?timeMin=…&timeMax=…&singleEvents=true"

curl -H "Authorization: Bearer $TOKEN" \
  "https://meet.googleapis.com/v2/conferenceRecords?filter=start_time>=\"…\""
```

In Python, `google.oauth2.credentials.Credentials(token=...)` wraps it for any client library.
On a runner, the tool call goes through the MCP route the other user-token tools use, so
nothing changes there.

## 7. Pages

**Company settings → Google Workspace** (company admins):

1. What it does, in one paragraph. Then the pointer: a team inbox is a bot role in a project,
   and Google Cloud and shared files are a service account in Cloud access.
2. **OAuth client.** The callback URL to paste, the console steps in order, client ID and
   secret. The same client serves the projects' bot roles (§8).
3. **Personal connections.** The switch, and the presets of §4 with the warning on the ones
   that write.
4. **Connected people.** Name, account, granted permissions, connected at, and **Remove**,
   which revokes that person's grant at Google. For offboarding, and for a person who left
   the domain while still a member in Flow.

Removing the client revokes every personal connection and every bot made through it, at
Google and in Flow. Turning personal connections off keeps the connections but the tool
refuses, until it is turned on again.

**Profile → Connected accounts → Google** (the person):

- Not set up by the company: the card says that a company admin sets it up, and where.
- **Connect**, with the allowed presets to tick. Then the account, granted permissions,
  **Add permissions**, **Disconnect**, and *needs reconnecting* when the token is dead.
- One switch per project: *Agents may use my Google account in my tasks*.
- **Recent use**: when, project, workflow, step and run, from the issuance rows. The person
  sees every time an agent took their token.

**Builder.** The tool shows in a step's tools as **Google as me**, under the "Google as a
user" tag, wherever the company has personal connections on.

**Disconnect** revokes the grant at Google, which also ends the access tokens already handed
out, destroys the credential and deletes the person's Google consents. Issuance rows stay.

**Leaving.** A membership that ends deletes the person's connections on that company's client,
with the revocation. The tool's membership check covers the time in between.

## 8. What changes in the Google design

- **§17's OAuth client moves to the company.** The project's Google Workspace integration
  loses its client fields. A bot role's **Connect** uses the company's client, and with none
  the page says that a company admin sets it up in Company settings → Google Workspace.
- **Who manages what.** The client is managed by company admins. Bot roles stay with anyone who
  can write to the project, as §17 decided.
- **One client serves both.** A bot's consent and a person's consent are two grants to the same
  Internal client, and the APIs enabled on it serve both. Removing it cuts off both.
- **§8 item 3 of the Google design** ("OAuth client, hidden behind the first bot role") moves to
  the company page.

## 9. Security

- **What a compromise of Flow reaches.** The mailboxes, calendars and meetings of every person
  who connected, within the permissions they granted, through the stored refresh tokens and the
  company's client secret, until the company deletes the client in Google or the people revoke
  their grants. This is more than a bot's single account, and the reason connecting is
  opt-in per person, per project and read-only by default. It is still never a mailbox whose
  owner did not consent (decision 8 of the Google design).
- **"My tasks" includes runs others make mine.** Whoever assigns the person a card, or a project
  owner or company admin who points a trigger at them, makes a run that is the person's. The
  steps of that run are written by the project's writers. Turning the switch on in a project
  therefore trusts that project's writers with the person's Google account, within the granted
  permissions. The switch says so in words like these, and **Recent use** shows every use. A
  narrower rule is the first open question (§13).
- **Mail, events and transcripts are untrusted input.** Anyone can mail the person or invite
  them, so a step that reads the inbox is open to prompt injection. With a write preset
  granted, that step can also send mail, because Gmail has no drafts-only permission (§4).
  Hence write presets are off by default and need both the admin and the person, and the page
  recommends a gate before anything that writes.
- **The token in the agent's hands.** The same as every user-token tool: an issuance row,
  redaction armed before the answer, and the never-post note. An agent with network access can
  still send the token out within its hour. Disconnect revokes it at once.
- **Only the person's own account** (decision 4), so a shared or a colleague's mailbox cannot
  come in through a personal connection, even for someone who knows its password.
- **What the admin sees.** Who connected, the account and the permissions. Never mail, events
  or tokens.
- **Audit on Google's side.** Workspace's OAuth token log lists each person's grant to the
  client. Gmail and Calendar audit logs show the actions under the person's own name, since
  the agent acts as them.
- Whether the product's terms and privacy policy cover agents reading people's mail on their
  consent is for legal to assess.

## 10. Failures

| Where | Google says | Usual cause | Shown as |
|---|---|---|---|
| Consent | `org_internal` | signed in with an account outside the client's organisation | on return: connect the account you use for Flow |
| Consent | `admin_policy_enforced` | the Workspace admin's API controls block the client | on return: what the Workspace admin must allow |
| Consent | (Flow) `email` is not the person's | signed in with another account of the domain | on return: connect `<the person's email>`, nothing stored |
| Consent | fewer scopes granted than asked | the person unticked some on Google's screen | the card lists what was granted |
| Refresh | `invalid_grant` "Token has been expired or revoked." | password changed, grant removed, account suspended, six months unused | credential marked; the existing reconnect email; the tool answers "needs to be renewed" |
| Refresh | `invalid_client` | the client was deleted or its secret rotated | every connection on it marked; the company page asks for the client again |
| Agent's call | `403 insufficientPermissions` | the permission was not granted | the agent reads the scopes from the tool's answer; the person adds it |
| Agent's call | `403 SERVICE_DISABLED` | the API is not enabled in the client's GCP project | the company page lists the APIs to enable |

The calls the agent makes are its own, as in the Google design's §9.

## 11. Out of scope

- **Connecting at sign-in.** Flow's sign-in client is Flow's own, an External app (§1).
  On a self-hosted install whose sign-in client is itself the company's Internal client, the
  two could be one consent with incremental authorization. Left for when someone asks.
- **Personal `@gmail.com` accounts.** An Internal client takes only its organisation's users.
- **Another person's account in your tasks** (`google_user_token_for`, `in_others_tasks`).
- **Triggers from Gmail or Calendar** (a new mail, a changed event), as in the Google design's
  §11. Until then: a Schedule trigger, run as the person, whose step checks.
- **Google's Workspace MCP servers fed with the person's token**, as in the Google design's
  §11: a static header outlives a one-hour token.
- **Domain-wide delegation** (decision 8 of the Google design).

## 12. Rollout

1. **Spike** on our own Workspace, without Flow: an Internal client, a consent with the read
   presets, then with a write one through `include_granted_scopes`; what Google's screen lets a
   person untick; whether a refresh with a narrower `scope` returns a narrower token (decision
   8); revocation ending handed-out access tokens; `org_internal` with an outside account; Meet
   transcript entries with `meetings.space.readonly` alone.
2. **The company client.** The `google_workspace` company integration, the manual client
   belonging to an integration, the `google` registry entry with a client per company, and the
   Company settings page without personal connections yet.
3. **Personal connections.** The Connected accounts card, consent, the tool and its tag, the
   generalised `UserTokenContext`, issuances with scopes, disconnect, Remove, and leaving.
4. **Bot roles** (§17 of the Google design) on the same client.
5. **Early access** on our own Workspace: meeting preparation from the person's calendar and
   past transcripts; an inbox digest, read-only.
6. **Document and release**: a portal page and its `docs/user-guide/` copy, a changelog entry,
   and this document marked built.

Steps 3 and 4 are independent once step 2 is in. Personal connections go first because they
are the ask.

## 13. Open questions

1. **Narrower "my tasks"?** Count only runs the person started themselves (pressed **Run**,
   moved the card, created or last pointed the trigger at themselves), which needs the run to
   record who started it (`workflow_runs` has only its owner today). Or consent per workflow
   instead of per project, which a writer can still change after the consent.
2. **A draft tool that keeps the token on the server.** `google_mail_create_draft`, made with
   the person's token in Rails, the way the pull-request tools act as a person. The agent would
   then need only read presets, and a write preset would no longer mean "can send". Depends on
   what the spike finds about narrower tokens.
3. **Company admins, or the owner only,** for the client? Sign-in settings are the owner's. The
   client opens people's mail, but only for those who consent.
4. **A notification to the person** the first time a workflow uses their token, beside Recent
   use.
