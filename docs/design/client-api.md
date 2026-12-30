# Client API: signing Aixle's own apps in

Built.

Aixle Work (the desktop app that brings the suite to people who do not build
workflows), the terminal CLI we plan, and later a mobile app need to know who is
signed in, which companies and projects that person reaches, and what is in their
Inbox. Until now Work got all of it from the personal MCP server, and that does
not fit an app:

- turning off `list_projects` under **Profile → MCP** broke Work's company list;
- tool results are text for an agent, with no contract: a renamed field breaks
  the app without anyone noticing;
- Work could not tell who had signed in, so it labelled the account with the host;
- Work polled workflow runs every five minutes and guessed which were the person's.

This adds a small REST API and a live Inbox channel for Aixle's own apps, signed
in through the same OAuth server as MCP clients. MCP stays what agents use, and
what the apps use for actions (tasks, runs, retrying a step, approvals).

## 1. Signing in

### Aixle's own apps

Aixle's own apps are clients known to Flow from a list in code,
`MCPAuth::FirstPartyClients`, not registered and not fetched:

| App | `client_id` | Redirect URIs |
|---|---|---|
| Aixle Work | `<origin>/mcp-oauth/clients/work` | `http://127.0.0.1/callback`, `http://localhost/callback` |
| Aixle CLI | `<origin>/mcp-oauth/clients/cli` | `http://127.0.0.1/callback`, `http://localhost/callback` |

`<origin>` is the Flow the person signs in to (`https://flow.aixle.com`, or a
self-hosted one). The `client_id` is a client ID metadata document URL, and
`GET /mcp-oauth/clients/<key>` serves the document, but Flow resolves these clients
from the list without a request: a self-hosted Flow with no way out to the
internet signs them in too. A loopback redirect URI matches on any port
(RFC 8252 §7.3), so the app listens on whatever port is free.

The consent screen names the app by its own name, in bold ("**Aixle Work**"),
without the "cannot verify this app" warning a self-registered client gets, asks
to **Sign in to Aixle Work**, and says the app is signed out under
**Profile → Security**.

### Who can pose as Aixle Work

A `client_id` is public: anyone who downloads Aixle Work can read it, and a
secret shipped inside a desktop app would be just as readable (RFC 8252 §8.6).
What holds the sign-in to the real app is where the code goes:

- Flow sends the code of an Aixle app only to a loopback address, the computer
  the person's browser runs on, and the code is useless without the PKCE
  verifier of whoever started the sign-in. A link someone else sends with Aixle
  Work's `client_id` lands the code on the person's own computer, never with the
  sender.
- No other app may call itself Aixle: a name that reads as starting with
  "Aixle", whatever its case, spacing or lookalike letters, is refused at
  `/mcp-oauth/register`, in a client ID metadata document, and on a client
  registered before.
- What is left is a program on the person's computer that they started
  themselves and that presents Aixle Work's `client_id`. Flow cannot tell it
  from the real app. Each sign-in of an Aixle app therefore puts an item in the
  person's Inbox (`app.signed_in`: the app, the browser, the address), which
  the client API does not let an app mark read or archive, with a link to sign
  it out.

### The flow, for an app

1. Listen on `http://127.0.0.1:<port>/callback`.
2. Open the system browser on `<origin>/mcp-oauth/authorize` with
   `response_type=code`, `client_id`, `redirect_uri`, `state`,
   `code_challenge` (S256) and `scope=mcp cli`, or `scope=cli` for an app that
   never uses the MCP server. Leave `resource` out, or send the MCP URL.
3. The person signs in if needed and allows it; the browser comes back with
   `code`, `state` and `iss`.
4. `POST <origin>/mcp-oauth/token` with `grant_type=authorization_code`,
   `code`, `redirect_uri`, `client_id` and `code_verifier`. The answer carries an
   access token (`aoat_`, 1 hour), a refresh token (`aort_`, 30 days, rotated on
   every use) and the `scope` granted.
5. Keep the refresh token in the OS keychain. On a 401, refresh
   (`grant_type=refresh_token`); when the refresh is refused, sign in again.
6. On sign-out, `POST <origin>/mcp-oauth/revoke` with the refresh token.

Tokens, rotation and reuse detection are the MCP server's:
[mcp-oauth-server.md](mcp-oauth-server.md).

### Scopes

| Scope | Lets the app | Who may ask |
|---|---|---|
| `mcp` | call the personal MCP server (`/mcp`) | any client |
| `cli` | call `/api/client/v1` and subscribe to the Inbox channel | Aixle's own apps only |

A grant can hold both, from one sign-in and one consent. A client that is not
one of Aixle's own apps and asks for `cli` gets its other scopes without it, not
an error: an MCP client may ask for every scope the authorization server lists,
and still connects with `mcp` (RFC 6749 §3.3 lets the server grant less).
Scopes Flow does not know (`openid`, `offline_access`) are left out, and a request
naming none of Flow's scopes gets `mcp`, which is what every MCP client asked for
before there was a second scope.

The tool selection under **Profile → MCP** limits what any app may do through
the MCP server, Aixle's own apps included. It has no effect on the client API.

### What a sign-in reaches

The same rule as an MCP connection: a grant reaches the companies whose sign-in
policy the consenting browser session satisfied, read again on every request.
The web checks a company's policy on each of its pages and asks for a step-up
when the session falls short; a grant cannot step up, so the consent screen
does it: each company the sign-in would leave out has a link that proves the
method the company requires and comes back to the same consent. The client API
names the companies left out (`GET /companies` → `meta.unreachable`), so the app
can say why and offer to sign in again.

## 2. The API

Base path `/api/client/v1`. Every request sends
`Authorization: Bearer <access token>`; no cookie is read and there is no CSRF
token. JSON in and out. The OpenAPI description is in `/api-docs`
(`client_bearer`).

| | |
|---|---|
| `GET /me` | who is signed in |
| `GET /companies` | the companies the sign-in reaches, and the ones it leaves out |
| `GET /companies/:id/projects` | the projects the person can open in one of them |
| `GET /notifications` | the Inbox, newest first, with its counts |
| `PATCH /notifications/:id` | read, unread or archive one item |

### Errors

Every error is `{"code": "<code>", "message": "<for a person>"}`, plus `details`
when there is data.

| Status | `code` | When |
|---|---|---|
| 401 | `invalid_token` | no token, or it is unknown, expired or revoked (`WWW-Authenticate: Bearer error="invalid_token"`): refresh, then sign in again |
| 403 | `insufficient_scope` | the grant has no `cli` scope |
| 403 | `no_company_reach` | the person belongs to companies and the sign-in reaches none of them; everything but `/me` answers this, never an empty list, with the companies left out in `details.unreachable` (the shape of `meta.unreachable` below) |
| 404 | `not_found` | not there, or outside what the sign-in reaches |
| 400 | `invalid_filter`, `invalid_cursor`, `invalid_read`, `invalid_archived` | a parameter the API does not take |
| 409 | `newer_unread` | an older Inbox item cannot be marked unread while a newer one about the same thing is |
| 403 | `not_allowed` | a `PATCH` of an item an app may not change (`app.signed_in`) |
| 422 | `nothing_to_change`, `cannot_unarchive` | a `PATCH` with nothing to do, or `archived: false` |
| 429 | — | more than 300 requests a minute with one token, or 600 from one address (`Rack::Attack`); the body is Rack::Attack's plain text |

An account that belongs to no company yet gets empty lists: there is nothing to
reach.

### `GET /me`

```json
{ "data": { "id": 12, "name": "Ada Lovelace", "email": "ada@acme.test" } }
```

### `GET /companies`

```json
{
  "data": [{ "id": 3, "slug": "acme", "name": "Acme", "role": "admin" }],
  "meta": { "unreachable": [{ "id": 5, "slug": "globex", "name": "Globex", "reason": "sign_in_method" }] }
}
```

`role` is `owner`, `admin`, `employee` or `viewer`.

### `GET /companies/:id/projects`

The projects the person can open in that company, by the web's rules (owner,
member, and the project's visibility), archived ones left out, by name:

```json
{ "data": [{ "id": 41, "slug": "website", "name": "Website", "state": "active",
             "url": "https://flow.aixle.com/company/acme/projects/41" }] }
```

### `GET /notifications`

The Inbox as the web shows it, in the companies the sign-in reaches, plus what
belongs to no company (release announcements). Archived items are not listed.

| Parameter | |
|---|---|
| `filter` | `unread` or `needs_action`; every item when absent |
| `company_id`, `project_id` | only that company's or project's items |
| `limit` | 1 to 100, default 50 |
| `before` | the `next_cursor` of the previous page |

```json
{
  "data": [{
    "id": 901, "kind": "run.paused_on_login", "category": "needs_action",
    "text": "Run #7 of Deploy is paused: the agent can't sign in",
    "details": ["Web"], "quote": null, "highlights": [],
    "action_label": "Open run", "unread": true, "needs_action": true, "resolved": false,
    "archived": false, "count": 1, "occurred_at": "2026-12-14T09:30:00.000Z",
    "company": { "id": 3, "name": "Acme" }, "project": { "id": 41, "name": "Web" },
    "run": { "id": 7, "workflow": "Deploy" },
    "url": "https://flow.aixle.com/company/acme/projects/41/workflow_runs/7"
  }],
  "meta": { "unread": 4, "needs_action": 1, "next_cursor": "MjAyNi0xMi0xNFQwOToz…" }
}
```

`text` is the item's line as the Inbox words it, in English; `run` names the run
an item is about (null for the others), so an app can word it in its own
language; `url` is where opening it goes, in the browser. Repeats of one event collapse into one unread item whose `count`
grows and whose `occurred_at` moves forward, so an item can come back to the top.
The counts are capped like the sidebar's: `100` means a hundred or more.

There is no sync cursor. When the Inbox channel says the Inbox changed, the app
reloads the first page; `before` only pages back. An app that shows a desktop
notification for new items keeps the latest `occurred_at` it has seen and
notifies for items past it.

### `PATCH /notifications/:id`

`{"read": true}`, `{"read": false}` or `{"archived": true}`. Archiving reads the
item too. Answers `{"data": <the item>}`, and tells every screen of the person,
the web Inbox included, that the Inbox changed. An `app.signed_in` item is
refused (`403 not_allowed`): it is read or archived in Flow, so an app posing
as Aixle Work cannot hide it.

## 3. The live Inbox channel

ActionCable at `<origin>/cable`, the socket the web already uses, not
server-sent events: an SSE stream holds a Puma thread per open app, and a socket
does not.

- Open the WebSocket with `Authorization: Bearer <access token>` and
  `Origin: <origin>`. ActionCable refuses an `Origin` other than the host's own;
  a browser page cannot set that header, a desktop or mobile app can, so connect
  from the app's own process, not from a web view.
- Subscribe with `{"command": "subscribe", "identifier": "{\"channel\":\"InboxChannel\"}"}`.
- `{"type": "refresh"}` means the Inbox changed: reload `GET /notifications`.
  The message carries nothing of the items.
- The token is read when the socket opens. Once a minute the channel checks the
  grant again; when the app has been signed out it stops streaming and sends
  `{"type": "signed_out"}`. When the access token expires the socket stays open;
  the next HTTP call refreshes it, and a new socket uses the new one.

## 4. Ending a sign-in

- **Profile → Security → Signed-in apps → Sign out** ends one app's grant.
  Aixle's own apps are listed there and not under **Profile → MCP → Connected
  apps**, which lists the MCP clients.
- The app's own sign-out: the revocation endpoint.
- **Sign out other sessions**, a password change, suspension and an admin's
  revoke end every grant, Aixle's own apps included.
- **Disable all MCP access** takes the MCP server away from every app and keeps
  Aixle's own apps signed in: their grants lose `mcp` and keep `cli`. The MCP tab
  names the apps it affects.
- A refresh token unused for 30 days ends the sign-in.

## 5. Versioning

`v1` is in the path because desktop and mobile builds stay installed for months.
Fields and endpoints are only added within `v1`. A change that would break an
installed app becomes `v2`, mounted beside `v1` on the same base controller
(`Api::Client::ApplicationController`) with its own resources, and `v1` stays
until the apps that call it are gone. The `v1` resources serve this API alone,
not the web's Inertia props, so a change to an Inbox page cannot change what an
installed app reads.

## 6. Where it lives

| | |
|---|---|
| Scopes, metadata | `MCPAuth::Endpoints` (`SCOPES`, `CLI_SCOPE`) |
| Aixle's own apps | `MCPAuth::FirstPartyClients`, `MCPAuth::ClientDocumentsController` |
| Requested scopes | `MCPAuth::AuthorizationRequest#scope` |
| Grants | `MCPAuthGrant` (`signing_in_apps`, `mcp_apps`, `end_mcp_access_for!`) |
| Consent and step-up | `Web::MCPAuthorizationsController#step_up`, `Integrations/McpAuthorize.tsx` |
| The API | `Api::Client::ApplicationController`, `Api::Client::V1::*`, `config/routes/client_api.rb` |
| Response shapes | `Api::Client::ApplicationResource` (snake_case, `data` root, not a Typelizer type), `Api::Client::V1::*Resource` |
| Inbox scope | `Notifications::Inbox.visible(user, company_ids:)` |
| Live channel | `ApplicationCable::Connection` (bearer), `InboxChannel` |
| Sign out | `Web::Profile::SignedInAppsController`, `Profile/Security.tsx` |

## 7. Departures from what Work asked for

- **Scope, not resource.** One grant with `mcp cli` rather than a second
  resource that would need a token per resource.
- **No `since` cursor.** An Inbox item changes after it is created (repeats
  collapse into it, the web reads and archives it), so a creation cursor loses
  changes. The channel says when to reload, and `before` pages back.
- **Counts come with the list**, not from an endpoint of their own.
- **Projects are their own resource** under each company rather than inside
  `GET /companies`.
- **ActionCable rather than SSE**, for the reason in §3.
- **No "mark all read"** yet; nobody asked for it.

## 8. Later

- The CLI on a machine with no browser needs the device authorization grant
  (RFC 8628).
- The mobile app needs its redirect URI (a private-use scheme or a universal
  link) in `MCPAuth::FirstPartyClients`.
- Actions stay on the MCP server. If an app needs one the MCP tools do not give,
  it is added to the API here, with a contract.
