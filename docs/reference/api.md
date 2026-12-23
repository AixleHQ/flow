# API reference

Aixle Flow exposes a REST API under `/api/v1`, an MCP server, and webhook
receivers for Git hosts, Slack, and other sources. A live OpenAPI explorer
is served from the running app itself.

## OpenAPI explorer

When the app is running locally, browse to:

```
http://localhost:4000/api-docs
```

This is the auto-generated, always-up-to-date schema for every
endpoint. Use this as the canonical source — the tables below give you
the shape, but the explorer has the full request/response specs and
lets you try calls inline.

> **Auth required in non-dev environments.** The `/api-docs` endpoint is
> protected by HTTP Basic Auth in non-dev environments. Set `DOCS_LOGIN` and
> `DOCS_PASSWORD` env vars to configure credentials; with either unset it
> admits nobody.

## Authentication

The `/api/v1` endpoints are the API the web app itself calls. They are
authenticated by the signed-in browser session (the `_aixle_session`
cookie): sign in via the web UI first, then your browser session is good
for the API too. Requests other than GET must also send the page's CSRF
token in `X-CSRF-Token`. There is no API token or login endpoint here —
programmatic access goes through the MCP server with a personal token.

Apart from signing in itself, the endpoints that answer without a browser
session authenticate their caller themselves:

| Endpoint | Caller | Authenticated by |
| -------- | ------ | ---------------- |
| `POST /webhooks/github` | GitHub App | HMAC SHA-256 signature using `GITHUB_WEBHOOK_SECRET`. |
| `POST /webhooks/gitlab` | GitLab project hook | The repository's secret in the `X-Gitlab-Token` header. |
| `POST /webhooks/azure_devops/:endpoint_id` | Azure DevOps Service Hooks | HTTP Basic, with the credentials of that subscription. |
| `POST /webhooks/slack/events`, `/interactions`, `/commands` | Slack | The Slack app's signing secret. |
| `POST /webhooks/teams/activities` | Microsoft Teams, through the Bot Framework | A Bot Framework token in `Authorization: Bearer`, checked against Microsoft's signing keys. |
| `POST /webhooks/stripe` | Stripe | The `Stripe-Signature` header, checked with the webhook signing secret. With no secret configured, nothing is accepted. |
| `POST /webhooks/trackers/:endpoint_token` | Jira, Linear, YouTrack and GitLab tracker webhooks | The token routes to one tracker subscription; the provider checks that subscription's secret. |
| `POST /webhooks/trackers/app/jira` | The Aixle Jira app | A token signed with the Jira app's client secret, in `Authorization: Bearer`. |
| `POST /webhooks/trackers/app/linear` | The Aixle Linear app | A signature made with the Linear app's webhook secret. |
| `POST /webhooks/bitbucket/forge/*` | The Aixle Flow Forge app in Bitbucket | A Forge Invocation Token on every call. |
| `/integrations/youtrack/pairings`, `/pairings/:id`, `/pairings/:id/complete` | The Aixle Flow YouTrack app, during Connect | The first `POST` starts a pairing and returns its secret; the other two calls send that secret in `Authorization: Bearer`. |
| `/scim/Users`, `/scim/Users/:id` | A company's identity provider (SCIM 2.0) | A per-company SCIM bearer token, which also decides the company. |
| `POST /webhooks/in/:slug` | Any configured source | The endpoint's own verification strategy, checked on the raw body. |
| `POST /webhooks/email/raw` | A self-hosted installation's own mail server, delivering email for email triggers | `INBOUND_EMAIL_RAW_TOKEN` in `Authorization: Bearer`. |
| `GET /api/v1/internal/ws_auth` | Traefik ForwardAuth, before it proxies a container's terminal, IDE, or file view | A signed-in viewer: the session cookie on the app's host, or a short-lived container ticket on a sandbox host. The viewer must be allowed to reach the session, only the session's owner gets the writable terminal and the IDE, and the session must be `ready`. |
| `POST /api/v1/internal/usage_statistics` | The OTLP ingest relay, forwarding agent telemetry | Each batch names its session in the `terminal_session_token` resource attribute and proves it with `terminal_session_key`, a key the app derives from that session and recomputes on arrival. |
| `/mcp`, `/action_mcp` | Agent sessions; people's own agents | A session's MCP key, a personal MCP token (`amcp_…`), or an OAuth access token an app holds for a person (`aoat_…`), in `X-Session-Key` or `Authorization: Bearer`. Without one, the answer names the authorization server in `WWW-Authenticate`. |
| `/.well-known/oauth-*`, `POST /mcp-oauth/token`, `/register`, `/revoke`, `GET /mcp-oauth/clients/:id` | MCP clients and Aixle's own apps signing a person in | None: public discovery documents, and token requests proved by PKCE or a refresh token. |
| `/mcp-oauth/authorize`, `/mcp-oauth/authorize/step_up` | A person allowing an MCP client or signing in an Aixle app | The signed-in viewer's own session. |
| `/api/client/v1/*` | Aixle's own apps: Aixle Work, the CLI | An OAuth access token (`aoat_…`) of a grant with the `cli` scope, which only those apps can get, in `Authorization: Bearer`. No cookie is read. |
| `POST /cloud/aws/credentials`, `/agents/credentials`, `/agents/credentials/refresh`, `/agents/git/credentials`, `/azure/git/credentials` | Helpers inside an agent container | `X-Session-Id` plus a key the app derives for that session; a session that is no longer active is refused. |
| `PUT`, `GET /agents/storage` | An agent container saving or fetching a suspended session's archive, where the storage cannot sign URLs (development) | A `token` query parameter the app minted for one object and one method, valid for the script's run. Where the storage signs URLs (S3), the endpoint answers 404. |
| `GET /api/v1/internal/runner_relay/holders/:route_token`, `POST /api/v1/internal/runner_relay/checks` | The `runner-relay` service | `RUNNERS_RELAY_INTERNAL_TOKEN` in `Authorization: Bearer`. With no token set, every call is refused. |
| `/runner/v1/*`, on the platform's own host | `aixle-runner` on a runner machine | `Authorization: Bearer`: a registration token for `register`, a refresh token for `token`, an access token for the rest. `releases/*` is public. |
| `GET /share/:token`, `/share/:token/raw` | Anyone with an asset's share link | The share token in the path. |
| `/marketplace/aws/*` | A buyer arriving from AWS Marketplace | None: the `POST` exchanges the token AWS sends, and the pages after it read a signed ticket or an emailed link. |
| `POST /csp-violation-report-endpoint` | Browsers reporting a Content Security Policy violation | None. |

## Request size

A body over its limit is answered `413 Content Too Large` before the app reads it:

| Request | Limit |
| ------- | ----- |
| A JSON body, on any endpoint | 8 MiB |
| A JSON body to `/mcp` or `/action_mcp` | 64 MiB, for a page published inline as `html` |
| A delivery to `/webhooks/github` | 25 MiB, GitHub's own cap |
| A delivery to `/webhooks/gitlab` | 2 MiB |
| A delivery to `/webhooks/stripe`, `/webhooks/azure_devops/…` or `/webhooks/trackers/…` | 512 KiB |

A URL-encoded form body over 4 MiB is refused as it is parsed.

## Errors

An error from `/api/v1` is JSON with `code`, a stable word a script can branch
on, and `message`, text for a person. `details` is there when the error carries
data.

```json
{
  "code": "stale_version",
  "message": "Someone else saved a newer version (v3). Reload to see their changes before saving.",
  "details": { "currentVersionNumber": 3 }
}
```

The HTTP status says whether an answer is an error: any status from 400 up is one,
and a 2xx answer is never one. Branch on the status first, then read `code`. The
body has `code` and `message` only when the app itself refused: an error from a
proxy, such as a 502 page, or an answer to a body that is not valid JSON may carry
neither.

These errors come from every `/api/v1` endpoint:

| Status | `code` | When | `details` |
| ------ | ------ | ---- | --------- |
| 400 | `missing_parameter` | A required parameter is missing or empty, for example a bulk action's `action_type`. | none |
| 401 | `unauthenticated` | The request carries no signed-in session. | none |
| 403 | `not_authorized` | The signed-in person may not do this, or is a viewer making a change. | none |
| 403 | `step_up_required` | The company asks for a sign-in method this session has not proved. | `stepUpUrl`: where to sign in |
| 404 | `not_found` | The record does not exist, or is not one this person can reach. | none |
| 409 | `stale_version` | The change was made on an older version of a versioned item. | `currentVersionNumber` |
| 422 | `validation_failed` | The record was rejected. `message` joins the reasons. | `fields`: the reasons, by field name in camelCase |
| 422 | `entity_in_use` | An item cannot be archived while workflows use it. | `usages`: the workflows and steps |
| 422 | `invalid_csrf_token` | A request other than GET came without a valid `X-CSRF-Token`. | none |

Terminal sessions, assets and folders add their own:

| Status | `code` | When | `details` |
| ------ | ------ | ---- | --------- |
| 422 | `reauth_required` | A connection the session needs must be signed in again. | `connections`: what to connect, each with a `connect_url` |
| 422 | `unsafe_mcp_url` | A selected MCP server's URL failed the safety check at launch. | none |
| 422 | `agent_credential_unavailable` | The agent's login is missing, expired or cannot be read. | none |
| 422 | `session_stopped` | The session cannot proceed at all, for example a suspended company. | none |
| 403 | `runner_not_available` | The runner chosen for a session is not one this project can use. | none |
| 400 | `invalid_state` | The session's state does not allow this action, for example finishing one that has failed. | none |
| 400 | `session_not_deletable` | An active session cannot be deleted. | none |
| 409 | `session_held` | The session could not be deleted because something still holds it. | none |
| 409 | `chat_busy`, `chat_idle`, `chat_closed` | A chat session's agent cannot take this message or stop now: it is still working, has nothing to stop, or has stopped. | none |
| 422 | `chat_invalid`, `chat_unsupported` | A chat message is empty or too long, or the session does not take chat input. | none |
| 502 | `chat_failed` | The message or the stop did not reach the agent; trying again may work. | none |
| 400 | `unknown_action` | A bulk action's `action_type` is not one the endpoint knows. | none |
| 422 | `invalid_parameter` | A task asset's `file` is not an uploaded file. | none |
| 404 | `file_not_available` | A workflow run asset has no stored file. | none |
| 422 | `run_not_ended` | A workflow run's files can be deleted once the run has ended. | none |
| 422 | `invalid_path` | A folder path is not valid, for example its parent does not exist. | none |
| 422 | `path_taken` | An item with that name already exists at the folder's location. | none |
| 422 | `folder_not_empty` | The folder holds items and `recursive` was not set. | `itemCount` |

Workflows, boards, tasks and the other project endpoints add:

| Status | `code` | When | `details` |
| ------ | ------ | ---- | --------- |
| 422 | `workflow_has_active_runs` | A workflow with runs under way cannot be deleted. | none |
| 422 | `workflow_invalid` | A workflow or draft save was refused as a whole, for example by a step's missing name. | none |
| 422 | `runner_refused` | A step's runner cannot be used: the project cannot reach it, or external runners are not enabled for the company. | none |
| 422 | `unsupported_trigger_kind` | The trigger's `kind` is not one this endpoint creates. | none |
| 422 | `board_missing` | A column trigger needs a board and the project has none. | none |
| 422 | `run_as_not_applicable` | A column trigger has no Run as to change. | none |
| 502 | `scheduling_failed` | The trigger was saved, but its schedule could not be set; saving again retries. | none |
| 422 | `draft_refused` | A draft cannot be opened. | none |
| 409 | `live_changed` | The workflow changed after the draft was made; apply again with `overwrite`. | `baseVersionNumber`, `liveVersionNumber` |
| 422 | `invalid_preset` | The board preset key does not exist. | none |
| 422 | `board_exists` | The project's first board was asked for, and the project already has one. | none |
| 422 | `no_board`, `board_required`, `unknown_board` | The project has no board, or has several and the request named none, or named one it does not have. | none |
| 422 | `column_required`, `column_off_board` | The request named no column where one is needed, or a column that is not on the board. | none |
| 422 | `name_required`, `name_taken`, `invalid_key`, `no_columns` | A board or column was refused: no name, a name already used, a key that is malformed, reserved or taken, or a board with no column. | none |
| 422 | `last_board` | The last board of a project cannot be deleted. | none |
| 422 | `column_has_tasks` | A column that holds tasks, archived ones included, cannot be deleted. | none |
| 409 | `board_conflict` | The board changed since it was loaded; reload and try again. | none |
| 422 | `invalid_budget` | A column's or task's budget was refused. | none |
| 422 | `not_destroyed` | A column could not be deleted. | `fields` |
| 422 | `invalid_filter` | A task list's `fields` filter names an unknown field or operator, or a value the field cannot take. | none |
| 422 | `workflow_not_started` | A task's workflow could not be started. | none |
| 422 | `comment_has_replies` | A comment with replies cannot be deleted. | none |
| 422 | `connect_code_refused` | A chat connect code cannot be issued, for example the messenger is not connected. | none |
| 422 | `tool_list_needs_connection`, `tool_list_unauthorized` | An MCP server's tool list cannot be read: nobody connected it, or it refused the connection. | none |
| 422 | `tool_list_unsupported`, `tool_list_failed` | An MCP server's tool list cannot be read: the server runs inside the agent container, or reading it failed. | none |
| 422 | `no_company` | The signed-in person acts for no company, so an AWS connection has nowhere to live. | none |

A task's comment or mention that its editor may not change answers `not_authorized`.
An AWS sign-in that ends badly answers with the name of the failure as `code`,
for example `denied_error` (403) or `expired_error` (410).
A failed AWS connection test (`POST /api/v1/cloud/aws_connection/health`) answers
409 `not_connected` when there is no connection, and 422 when AWS refused, with AWS's
own code as `code` and its wording as `message`. `details.stage` says where it failed
(`credentials` or `invoke`), and `details.modelId` names the model it tried.

The app's other JSON endpoints use the same format: the web pages' own requests,
`/api/client/v1` and the credential endpoints a session's container calls. So do the internal endpoints
(`/api/v1/internal`), though some of them answer with a status alone. Two keep the
format their clients already parse: `/mcp` (JSON-RPC) and the MCP OAuth endpoints (the
OAuth `error` and `error_description`). The runner gateway (`/runner/v1`) answers `code`
and `message` to runners of version 0.8.0 or above, and `error` and `message` to older
ones.

## REST surface — by resource

### Workflows

```
GET    /api/v1/projects/:project_id/workflows/:id
PATCH  /api/v1/projects/:project_id/workflows/:id
DELETE /api/v1/projects/:project_id/workflows/:id

GET    /api/v1/projects/:project_id/workflows/:wf_id/steps
POST   /api/v1/projects/:project_id/workflows/:wf_id/steps
PATCH  /api/v1/projects/:project_id/workflows/:wf_id/steps/reorder
GET    /api/v1/projects/:project_id/workflows/:wf_id/steps/:id
PATCH  /api/v1/projects/:project_id/workflows/:wf_id/steps/:id
DELETE /api/v1/projects/:project_id/workflows/:wf_id/steps/:id
```

Triggers hang off the same path: `GET`/`POST
/api/v1/projects/:project_id/workflows/:wf_id/triggers` and
`PATCH`/`DELETE .../triggers/:id`. An off-board
trigger runs as a person (`run_as_user_id`) or a project team
(`run_as_team_id`; `null` clears it) — set by the project owner or a company
admin — and each trigger returns its `run_as_team`.
An email trigger (`kind: email`) returns its address as `email_inbox`, and has
three more routes: `POST .../triggers/:id/rotate_email_address` (**Change
address**; `address_name` renames it, blank for no name), `POST .../triggers/:id/resume_email_replies` (**Resume replies**)
and `GET .../triggers/:id/emails` (**Recent emails**).
A chat trigger names its one channel as
`chat_channel_id`, a channel connected to the project's company:

```
GET    /api/v1/projects/:project_id/chat_channels          # ?provider=slack|teams
DELETE /api/v1/projects/:project_id/chat_channels/:id      # disconnect from the company
POST   /api/v1/projects/:project_id/chat_connect_codes     # {provider, trigger_id?} → code, invite, mention, command
GET    /api/v1/projects/:project_id/chat_connect_codes/:id # pending | redeemed (with its channel) | expired
```

A code connects the channel it is posted in (`@<bot> connect <code>`) and is
returned only by the `POST`.

### Workflow runs

Run lifecycle actions live in the **web** namespace (they back the
Inertia-rendered UI). They're documented here because they're stable
and you can call them from a session-authenticated client.
`:company_slug` is the company's short name, the word after `/company/` in
the app's address bar:

```
POST /company/:company_slug/projects/:project_id/workflow_runs                  (start a run)
POST /company/:company_slug/projects/:project_id/workflow_runs/:id/cancel
POST /company/:company_slug/projects/:project_id/workflow_runs/:id/approve_step
POST /company/:company_slug/projects/:project_id/workflow_runs/:id/retry_step
POST /company/:company_slug/projects/:project_id/workflow_runs/:id/skip_step
```

Asset endpoints for a workflow run are in `/api/v1`:

```
GET    /api/v1/projects/:project_id/workflow_runs/:run_id/workflow_run_assets
POST   /api/v1/projects/:project_id/workflow_runs/:run_id/workflow_run_assets/export_all
POST   /api/v1/projects/:project_id/workflow_runs/:run_id/workflow_run_assets/:id/export
GET    /api/v1/projects/:project_id/workflow_runs/:run_id/workflow_run_assets/:id/download
DELETE /api/v1/projects/:project_id/workflow_runs/:run_id/workflow_run_assets/:id
```

`DELETE` removes the file for good, and only once the run has ended: while it runs, later steps
still read earlier outputs, so the call answers `422`.

### Terminal sessions

```
GET    /api/v1/terminal_sessions/:id
POST   /api/v1/terminal_sessions
DELETE /api/v1/terminal_sessions/:id
POST   /api/v1/terminal_sessions/:id/finish
POST   /api/v1/terminal_sessions/:id/suspend
POST   /api/v1/terminal_sessions/:id/restore
```

`POST /api/v1/terminal_sessions` takes `integration_ids` and `tracker_ids`. A session gets only
the integrations and the trackers it is given: **one created without `tracker_ids` has no
trackers, so its `tracker_*` tools find none.** Clients that start sessions with tracker tools
must send the ids of the trackers (the project's Trackers page, or `list_trackers` over MCP).

### Board

```
POST   /api/v1/projects/:project_id/board
PATCH  /api/v1/projects/:project_id/board
DELETE /api/v1/projects/:project_id/board

GET    /api/v1/projects/:project_id/boards
POST   /api/v1/projects/:project_id/boards
GET    /api/v1/projects/:project_id/boards/:key
PATCH  /api/v1/projects/:project_id/boards/:key
DELETE /api/v1/projects/:project_id/boards/:key

GET    /api/v1/projects/:project_id/columns
POST   /api/v1/projects/:project_id/columns
PATCH  /api/v1/projects/:project_id/columns/reorder
GET    /api/v1/projects/:project_id/columns/:id
PATCH  /api/v1/projects/:project_id/columns/:id
DELETE /api/v1/projects/:project_id/columns/:id

GET    /api/v1/projects/:project_id/columns/:column_id/workflow_binding
POST   /api/v1/projects/:project_id/columns/:column_id/workflow_binding
PATCH  /api/v1/projects/:project_id/columns/:column_id/workflow_binding
DELETE /api/v1/projects/:project_id/columns/:column_id/workflow_binding

GET    /api/v1/projects/:project_id/activities
GET    /api/v1/projects/:project_id/moves

GET    /api/v1/projects/:project_id/tasks
POST   /api/v1/projects/:project_id/tasks
GET    /api/v1/projects/:project_id/tasks/:id
PATCH  /api/v1/projects/:project_id/tasks/:id
DELETE /api/v1/projects/:project_id/tasks/:id
PATCH  /api/v1/projects/:project_id/tasks/:id/move
POST   /api/v1/projects/:project_id/tasks/:id/trigger_workflow
GET    /api/v1/projects/:project_id/tasks/:id/workflow_runs

GET    /api/v1/projects/:project_id/tasks/:task_id/comments
POST   /api/v1/projects/:project_id/tasks/:task_id/comments
GET    /api/v1/projects/:project_id/tasks/:task_id/assets
POST   /api/v1/projects/:project_id/tasks/:task_id/assets
DELETE /api/v1/projects/:project_id/tasks/:task_id/assets/:id
DELETE /api/v1/projects/:project_id/tasks/:task_id/gates/:id
GET    /api/v1/projects/:project_id/tasks/:task_id/transitions
GET    /api/v1/projects/:project_id/tasks/:task_id/activities
GET    /api/v1/projects/:project_id/tasks/:task_id/activities/:id
GET    /api/v1/projects/:project_id/tasks/:task_id/statistics
```

`GET .../tasks` is the board's pagination endpoint — the board page
props carry only the first page of each column, and the column pulls the
rest from here as it is scrolled:

| Query param                            | Meaning                                                             |
| -------------------------------------- | ------------------------------------------------------------------- |
| `board_column_id`                      | Restrict to one column.                                             |
| `board` / `exclude_board`              | A board key: only the tasks its columns hold, or only the tasks they do not. |
| `board_ids[]`, `no_board`, `column_ids[]`, `assignee_id`, `assignee_team_id`, `epic_id`, `task_type`, `priority`, `search`, `fields[<key>]` | The Tasks list's saved-view filters. `board_ids[]` and `no_board=true` combine with OR. |
| `sort=updated`                         | Latest change first instead of board order.                         |
| `limit` / `offset`                     | Page window, ordered by `position` then `id`. `limit` is at most 100 and is 100 when absent; an unreadable `limit` or `offset` counts as absent. |
| `q[title_i_cont]`, `q[assignee_id_eq]`, `q[assignee_team_id_eq]`, … | Ransack predicates over `BoardTask.ransackable_attributes`. `_cont`, `_start` and `_end` match case; `_i_cont`, `_i_start` and `_i_end` ignore it. |
| `tags[]` + `tags_match=all`            | Tag filter. Default matches any listed tag; `all` requires them all. |
| `archived`                             | `archived` for archived only, `all` for both; default active only.   |

The response carries the **unpaginated** match count in the
`X-Total-Count` header, which is how a column header shows its real total
while holding a single page. A client that wants every match reads pages of
100 (`offset` 0, 100, 200, …) until `offset` reaches `X-Total-Count`.

A task's assignee is a person (`assignee_id`) or a project team
(`assignee_team_id`), never both: `POST` and `PATCH` take either, and so does
the board's bulk assign and a view preset's filters.

### Assets

```
GET /api/v1/assets/presign          # -> { method: "PUT", url, key } for a direct upload
PUT /api/v1/assets/upload/*key      # development/test only: stands in for S3

POST   /api/v1/company/:company_slug/assets
DELETE /api/v1/company/:company_slug/assets/:id
GET    /api/v1/company/:company_slug/assets/:id/download

POST   /api/v1/projects/:project_id/assets
DELETE /api/v1/projects/:project_id/assets/:id
GET    /api/v1/projects/:project_id/assets/:id/download
```

## Real-time

| Endpoint                 | What it carries                                                   |
| ------------------------ | ----------------------------------------------------------------- |
| Action Cable at `/cable` | Inertia Cable signed streams: refresh signals for boards, runs, and sessions, and id-only row updates for the session and run lists. Never record data — the page fetches what changed through its own authorized request. Aixle's own apps connect with their access token in `Authorization: Bearer` and subscribe to `InboxChannel`, which says when the person's Inbox changed. |
| `/t/:route_token/...`    | A session's terminal, IDE, and file views, proxied by Traefik to the container once `ws_auth` admits the viewer. |

## MCP server

`/mcp` and `/action_mcp` (the path agent containers are configured with,
`MCP_SERVER_URL`) serve the same Model Context Protocol endpoint. An agent
session reaches it with its session key and gets the session's tools; a
person reaches it with a personal MCP token and gets the tools of their own
account.

For the personal server Aixle is also the OAuth 2.1 authorization server
(protected resource metadata at `/.well-known/oauth-protected-resource/mcp`,
authorization server metadata at `/.well-known/oauth-authorization-server`),
so a client that supports MCP sign-in connects with the URL alone. Clients
identify themselves with a Client ID Metadata Document URL or register at
`/mcp-oauth/register`; PKCE S256 is required.

## Webhooks

| Endpoint                                   | Purpose                                                        |
| ------------------------------------------ | -------------------------------------------------------------- |
| `POST /webhooks/github`                    | GitHub App events: CI (`check_suite`, `workflow_run`), the App's `installation` and `github_app_authorization`, tracker items (`projects_v2_item`, `issues`, `issue_comment`), and pull request reviews and comments (`pull_request_review`, `pull_request_review_comment`, `issue_comment`). |
| `POST /webhooks/gitlab`                    | GitLab project hooks: pipelines, merge requests and notes.     |
| `POST /webhooks/azure_devops/:endpoint_id` | Azure DevOps Service Hook deliveries.                          |
| `POST /webhooks/slack/events`              | Slack Events API, routed to the workspace's installation.      |
| `POST /webhooks/slack/interactions`, `/commands` | The Slack **Run workflow** shortcut, its modal, and the slash command. |
| `POST /webhooks/teams/activities`          | Microsoft Teams activities for the deployment's bot.           |
| `POST /webhooks/stripe`                    | Stripe checkout, subscription and invoice events for hosted billing. |
| `POST /webhooks/trackers/:endpoint_token`, `/app/jira`, `/app/linear` | Tracker events from Jira, Linear, YouTrack and GitLab issues. |
| `POST /webhooks/bitbucket/forge/*`         | The Bitbucket Forge app: install lifecycle, events, heartbeat, and its page in Bitbucket workspace settings. |
| `POST /webhooks/in/:slug`                  | Generic inbound webhooks that fire workflow triggers.          |
| `POST /webhooks/email/raw`                 | Raw MIME email (`message/rfc822`) from a self-hosted mail server, for email triggers. |

See [Integrations](../user-guide/integrations.md) for how to wire these
up.

## Versioning

The API is versioned at the path level (`/api/v1/...`). Breaking
changes within `v1` are avoided. New major versions will be additive
(`v2` mounted alongside `v1`).
