# Limit a step to some tools of an MCP server

**Status:** Built. §4.5 lists where the build departs from the proposal.

**Related:** [oauth-unification.md](./oauth-unification.md) §4.7 (the MCP proxy this builds on),
[tool-attachment.md](./tool-attachment.md) (which platform tools a session gets),
[notifications.md](./notifications.md) (the Inbox), [../user-guide/mcp.md](../user-guide/mcp.md)
(MCP servers as users see them).

## 1. Problem

A customer's executive sponsor will let agents work on the company's CRM (HubSpot) with real data
only if each workflow can do just what it needs, and only if Flow holds that limit rather than the
step's instructions. Their example is a workflow that reads tickets in the Legal pipeline and adds a
note to each one. The sponsor is afraid the agent will damage their data. They want to stay in
control, and they want proof that access can be limited.

Flow cannot do that today. A step that has an MCP server gets every tool that server serves. The
obvious fixes each fall short:

- **The CRM's own permissions are too coarse.** HubSpot's OAuth scopes are per object type, read or
  write (`crm.objects.tickets.read`, `crm.objects.deals.write`). No scope narrows access to a
  pipeline or to particular records
  ([HubSpot scopes](https://developers.hubspot.com/docs/apps/developer-platform/build-apps/authentication/scopes)).
  HubSpot's remote MCP server has no per-tool permission settings either: which tools a connection
  gets depends on the subscription, the user's permissions and the account
  ([HubSpot remote MCP server tools](https://developers.hubspot.com/docs/apps/developer-platform/build-apps/remote-mcp-server-tools)).
- **One tool writes everything.** On that server, `manage_crm_objects` creates or updates all CRM
  records and activities, and `search_crm_objects` searches CRM records of any type (same page).
  Allowing the step to add a note means allowing every CRM write.
- **A filter inside the container can be walked around.** Flow writes the server's credential into
  the agent's MCP config file in the container (§2). An agent that is blocked tries other routes:
  another CLI, a script, raw HTTP. The obvious route is to read that file and call the API with the
  token. A limit applied by the CLI, or by anything else in the container, stops only an agent that
  does not try. Another MCP server on the same step can be a second route.

## 2. What Flow does today

Each row was checked in the code:

| Fact | Where |
|---|---|
| Every runtime gets the whole server. Claude Code's permission list grants `mcp__<server>` for each attached server, and the session runs under `bypassPermissions`. Copilot gets `"tools": ["*"]` and Gemini gets `"trust": true`. | `Agents::ClaudeCodeAdapter#allowed_tools`, `PERMISSION_DEFAULT_MODE`; `Agents::CopilotCliAdapter#mcp_config`; `Agents::GeminiCliAdapter#mcp_config` |
| The credential is written into the container. Header and env values are resolved, including `config_item:NAME` references. An OAuth server gets `Authorization: Bearer <token>`. The result goes into the CLI's MCP config file. Only the copy in `/var/log/context.log` is redacted. | `SessionContextService#resolve_server_secrets`, `#inject_oauth_token!`, `#inject_mcp_config` |
| The OAuth token is resolved once, when the session starts. A `shared` server acts as the project's connection and a `per_user` server acts as the session's user. | `Oauth::TokenService.access_token_for`, `MCPServer#credential_scope` |
| A server reaches a step in one of three ways: the step's own link, the workflow's base list, or every project server when the workflow has `inherit_all_project_resources`. The session stores the result in `session_mcp_servers`. | `SessionConfigResolver#resolve_mcp_server_ids` |
| A step's link to a server is a `step_resource_links` row. The only per-link qualifier today is `page_access` on that row, which says whether a page is given to read or to edit. | `db/schema.rb`, `ResourceLink::PAGE_ACCESS` |
| Link lists are rewritten whole and copied as lists of ids. `ResourceLink.replace!` deletes the owner's links of one kind and inserts the new list. Duplicating a workflow, exporting a template, saving a version or opening a draft (both use the version snapshot), and the personal MCP's `update_workflow_step` all pass ids only. In `update_workflow_step`, `mcp_server_ids` "replaces the whole list". | `app/models/concerns/resource_link.rb`, `WorkflowDuplicator#duplicate_step`, `Templates::Exporter`, `Versions::Snapshots::Workflow`, `PersonalTools::UpdateWorkflowStep` |
| Flow records what a server declares: `tool_snapshot` (each tool's name with digests of its description and schema, not the text itself), `tool_snapshot_at`, and `tool_drift` (`added`, `removed`, `changed`). Only a person moves the baseline. | `MCPServer`, `MCP::ToolListProbe#fingerprint`, `MCP::ToolDriftDetector` |
| stdio servers are never probed. Probing one would mean running its package on Flow's side, and it is designed to run only in the agent container. | `MCP::ToolListProbe` (`:unsupported`) |
| No code passes a token to the probe. An OAuth server therefore answers `:unauthorized`, gets no snapshot at install, and is never compared later. HubSpot's server uses OAuth, so Flow holds no tool list for it today. | callers of `ToolDriftDetector`: `ConnectorInstaller`, `ConnectorUpdater`, `Templates::ProbeServersJob`, `MCPServersController#accept_tool_drift`, `ScanToolDriftActivity` |
| The daily drift sweep (`mcp_tool_drift_scan_workflow`) covers only catalog installs on a remote transport. A server added by hand is never probed again. | `app/temporal/schedules.yml`, `Activities::MCP::ScanToolDriftActivity#scope` |
| Catalog stdio packages are pinned to a version. A remote server has no package to pin. | `MCP::ConnectorAttributes`, `MCPServer#connector_version_pinned?` |
| An MCP proxy that keeps tokens out of containers is designed but not built: `/mcp-proxy/<server_id>`, called with `X-Session-Key`, which is how containers already authenticate to `aixle-tools`. | [oauth-unification.md](./oauth-unification.md) §4.7, `MCPController` |
| A custom container tool runs in its own container through Temporal. It gets the config items it names in `required_config_items`, looked up by name in the project or the company rather than taken from the step. | [tool-execution.md](./tool-execution.md) §2.2, `ContainerStrategies::CustomToolStrategy#resolve_config_items` |

What the MCP specification says about tools
([Tools](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)):

- Tool annotations (`readOnlyHint`, `destructiveHint`, ...) are hints: "clients MUST consider tool
  annotations to be untrusted unless they come from trusted servers". HubSpot's documentation does
  not mention annotations. Only a live `tools/list` would show whether its server sets them.
- The set of tools a server returns "MAY vary by the authorization presented on the request". A
  proxy that gives each session its own subset stays within the protocol.
- A call to an unknown tool is a JSON-RPC protocol error (`-32602`), which clients MAY pass to the
  model. A tool execution error is a result with `isError: true`, which clients SHOULD pass to the
  model.

## 3. Goals and non-goals

Goals:

- A workflow author can limit a step to named tools of an attached remote MCP server.
- Flow holds the limit. An agent in the step cannot call any other tool of that server by any
  route: its CLI, another CLI, a script, or raw HTTP.
- The limit fails closed. A mistyped name, or a tool the vendor renamed, blocks the call and never
  opens access to anything else.

Non-goals:

- **A denylist.** A denylist fails open when a tool is renamed or a name is mistyped.
- **A "read only" preset.** Flow cannot know which tools only read. Annotations are untrusted hints
  (§2).
- **Data-level limits for HubSpot**, the way a Google service account reaches only what people
  shared with it ([google-integration.md](./google-integration.md)). HubSpot offers nothing to build
  that on (§1).
- **Limits on stdio servers.** They run inside the agent container, next to their credential.
  Nothing sits between the agent and the server that could enforce a limit.
- **Pinning remote servers.** Their tools change on the vendor's side. Catalog stdio packages are
  already pinned.
- **A demo feature.** The feature will be shown, inside the company and to customers, with a step
  that is told to break its limit and cannot. That demo needs no code of its own.

## 4. Proposal

The allowlist and the proxy are one feature. When a proxy holds the credential, the allowlist is a
filter on two JSON-RPC methods: `tools/list` hides every tool that is not allowed, and `tools/call`
refuses it. The agent never sees a forbidden tool, so it has nothing to hunt for, and the refusal
message matters only at the edges. Without the proxy, the allowlist is a request that the agent can
ignore.

### 4.1 The allowlist and where it is set

- An MCP server attached to a step gets a gear that opens its tool limit. With no limit set, the
  step gets every tool, as it does today. With a limit set, it gets only the tools named. The limit
  is stored on the step's `step_resource_links` row, next to `page_access`.
- **The same limit everywhere a session gets the server.** A server reaches a session three ways
  (`SessionConfigResolver#resolve_mcp_server_ids`): the step's own list, the workflow's base list
  (`workflow_resource_links`), and `inherit_all_project_resources`, which brings every server of
  the project. A limit can be set on the step's link and on the workflow's base list link, and an
  interactive session takes one the same way. When more than one route carries a limit, a tool
  must be allowed by every one of them: limits only narrow. A route without a limit,
  `inherit_all_project_resources` included, narrows nothing and opens nothing. Where the
  workflow's limit leaves out a tool that the step's limit names, the step editor says so.
- A name is the server's own tool name as `tools/list` returns it (`search_crm_objects`), not the
  name a CLI shows (`mcp__hubspot__search_crm_objects`).
- **A remote server whose tools Flow knows** gets a picker: one checkbox per tool name, with the
  tool's description behind an expander when the server gives one. There is no preset and no read
  or write label.
- **Where the list comes from.** When a member connects an OAuth server, Flow asks whether it may
  read the server's tool list with that member's credential, and fetches it there and then. Flow
  never fetches a tool list with a member's credential in the background, for `shared` and
  `per_user` servers alike. The picker uses the last list fetched with consent.
- **A remote server whose tools Flow does not know** gets manual entry. The screen advises filling
  the list through the personal MCP, from a local agent that has the server and knows its real tool
  names.
- **The personal MCP** reads and writes the same limit. `get_workflow_step` returns the limit for
  each server, and `update_workflow_step` accepts it alongside `mcp_server_ids`; the workflow tools
  do the same for the base list.
- **A stdio server gets no limit.** Enforcing one would mean running its package (Node, Python) on
  Flow's side, outside the agent container: a sandbox of its own, not this design. The editor
  offers no gear for it and says that a limit needs a remote server; an author who needs one hosts
  the server as a remote server.

Notes for the build, from §2:

- `ResourceLink.replace!` deletes and re-inserts a step's links on every write to the list. It must
  keep the limit of every server that stays in the list.
- Every path that copies a step or a workflow passes ids only: duplicate, template export, version
  snapshot and draft. Each one must carry the limit. A copy that drops it becomes a step with no
  limit, which fails open. Add a test that fails when any copy path loses the limit.
- Today's snapshot stores names and digests, not descriptions, so that Flow keeps no text an
  attacker controls. The picker's descriptions are stored with the consented fetch and shown as
  plain text to the people who edit the limit; they never reach an agent from Flow.

### 4.2 Enforcement: an MCP proxy that holds the credential

This builds the proxy designed in oauth-unification §4.7 and adds the allowlist to it. It is a Go
service of its own, `mcp-proxy/` (binary `aixle-mcp-proxy`, image `flow-mcp-proxy`), a module like
`pages/`. Rails decides; the proxy forwards and streams. Rails holds no thread while an answer
streams, so a slow tool no longer slows Flow's own MCP endpoint (§8, point 6).

- **Every remote server goes through it**, limited or not, wherever `MCP_PROXY_URL` is set. Its
  entry in the container points at `<MCP_PROXY_URL>/<server id>` with `X-Session-Key:
  <session.mcp_key>` as its only header, and no credential is written into the container. The
  server keeps its name and transport, so the `mcp__<server>` grant and the tool names the agent
  sees do not change. A stdio server stays in the container. Without `MCP_PROXY_URL`, remote
  servers get their credentials in the container as before, and a limited server is left out of
  the session, since nothing would enforce its limit.
- **Reaching the proxy.** A hosted container calls it on the agent network. A runner session calls
  its local callback proxy's `mcp-proxy` route, which the runner relay forwards to the same address
  (`Runners::Infrastructure::Gateway::Proxy`). Kiro accepts plain HTTP only on a loopback host, so
  its container forwards a second loopback port to the proxy, as it already does for `aixle-tools`.
- **On each request**, the proxy:
  1. asks Rails, `POST /api/v1/internal/mcp_proxy/authorizations` with its internal token, for the
     session key and the server id. Rails finds the session as `MCPController` does, refuses a
     server the session was not given, checks the server's URL again (`UrlSafetyValidator`), and
     answers the server's address, its headers (for OAuth, a token from `Oauth::TokenService` at
     that moment) and the session's limit;
  2. keeps that answer for 15 seconds (`MCP_PROXY_AUTH_CACHE_TTL`) per session key and server, and
     makes concurrent calls wait for one answer, so a burst of calls asks Rails once. A refusal is
     never kept, and a server's 401 drops the kept answer;
  3. on a limited server, reads the request with exact key matches and forwards it re-encoded.
     It refuses a key that differs only in case from one it reads, which a server decoding into Go
     structs would read as the same key;
  4. applies the limit:
     - On a tool list, as a JSON answer or as events on a stream, it drops every tool that is not
       named, on every page.
     - On a `tools/call` for a tool that is not named, it answers with the refusal and never
       contacts the server.
     - A batch (a top-level JSON array) is refused whole. MCP dropped batches in protocol version
       2025-06-18, and a batched `tools/list` would otherwise come back unfiltered.
     - Resources and prompts pass through unchanged. They may describe an action the limit forbids;
       the call that follows is refused.
     - A request whose method the proxy does not know is refused (`-32601`). It knows the client
       requests of protocol versions 2025-06-18 to 2026-07-28, any `notifications/` message, and
       an answer to a request of the server's own. The limit is checked on `tools/call`, so a
       method the proxy cannot judge, or one a server reads differently from the proxy, would
       otherwise reach the server unchecked. A method a later protocol adds is refused until the
       proxy lists it.
     - Everything else passes through unchanged.
  5. forwards to the server with the server's headers and only the protocol headers of the agent's
     own, refusing to dial a private or special address after the name is resolved, and streams
     the answer back event by event. `GET` streams pass, so server notifications, progress and
     elicitation reach the agent. A post goes out as `Content-Type: application/json` whatever
     charset the agent named: a server that honours the charset, as Express's JSON parser does,
     would otherwise decode other text than the proxy checked (under UTF-7, `tools+AC8-call` is
     `tools/call`).
- **A credential the agent cannot read.** A `config_item:NAME` reference in a proxied server's
  headers does not make the item readable with `get_config_item`, and the context file does not
  name it: Rails fills the header in for the proxy (`SessionConfigResolver#agent_readable_config_item_ids`
  leaves such items out). An item the step or the workflow also attaches stays readable.
- **The legacy SSE transport** passes too. The proxy rewrites the stream's `endpoint` event to its
  own `<server id>/messages` address and refuses an endpoint on another origin, which would get the
  agent's session key. A limit is not offered on this transport: a refused call could not be
  answered as a tool result there, and the rewritten address shows the agent the server's message
  path and session id, which many such servers accept without the credential. A limit set while
  the server was on http outlives a change of its transport, so such a server is left out of the
  session (`SessionContextService`), and the proxy's authorization refuses it with a message that
  says what a person does.
- **The limit follows the session key, not the CLI.** An agent that calls the proxy from a script
  with the same key gets the same answers.
- **The limit a session starts with is the one it keeps.** An edit applies from the next session.
- **The refusal** is a tool result with `isError: true`, which MCP clients SHOULD show the model:
  "Tool `<tool>` is not allowed in this step. An administrator limited which tools of `<server>`
  this step may use. Do not try to reach it another way. Follow the step's instructions for a
  refused call; if they say nothing, report that the step cannot finish without this tool."
- **Credential failures.** An expired or revoked credential answers the agent with an error that
  asks a person to reconnect the server. The server's own sign-in challenge is not passed on, since
  an agent would wait for a browser that never opens. A dead `per_user` credential still stops the
  launch at the preflight, as before: Rails resolves the token when it writes the session's config,
  and drops it.
- **Deployment** (`aixle-infra`): a `mcp-proxy` workload from `flow-mcp-proxy` with
  `MCP_PROXY_RAILS_URL` and `MCP_PROXY_INTERNAL_TOKEN`, a Service reachable from agent pods and the
  runner relay only, and `MCP_PROXY_URL` plus the same token on web and the worker.

### 4.3 Drift

Parked. A renamed or removed tool is refused, because the limit fails closed, so it never opens
access. Flow does not warn anyone ahead of time: nobody needs that notice yet, and an OAuth server's
tool list is read only with a member's consent (§4.1), which rules out a daily sweep with their
credential. If the notice comes back, the proxy can compare the live `tools/list` it already sees
in each session with the stored list.

### 4.4 A hint for the step's instructions

The limit screen shows a line asking the author to write, in the step's instructions, what the
agent should do when a call is refused, rather than look for a way around it: for example, stop and
report the refusal with `fail_session`. Agents on different runtimes react to a refusal in
different ways. Writing the reaction into the instructions makes it part of the workflow.

### 4.5 Where the build departs from the proposal

- **Where a limit lives.** The step's and the workflow's links carry it (`mcp_allowed_tools` on
  `step_resource_links` and `workflow_resource_links`; NULL is no limit). Readers and writers see
  it as one map per step or workflow, keyed by server id: `mcp_tool_limits` on a step,
  `base_mcp_tool_limits` in a workflow's config. That is the shape of the builder's save, the
  personal MCP tools and the version snapshot. Assigning the map replaces every limit of the list;
  saving the server list alone keeps the limit of each server that stays.
- **The session's own copy.** A session stores the limits it starts with in
  `terminal_sessions.mcp_tool_limits`, keyed by server id: the intersection of the routes, worked
  out at launch by `SessionConfigResolver`. The proxy's authorization reads that copy, never the
  step, so an edit applies from the next session. An interactive session takes its limits from
  the new-session form into the same column. A value Flow cannot read allows no tool.
- **The tool list.** It is kept on the server (`mcp_servers.tool_catalog`, with
  `tool_catalog_at`): names, and descriptions cut at 4,000 characters. Besides **Also read its tool
  list** (ticked by default) when a member connects an OAuth server, the limit screen has a
  refresh button, **Read the tool list** while it knows no list
  (`POST /api/v1/projects/:project_id/mcp_servers/:mcp_server_id/tool_catalog`), which reads it
  there and then with the credential a session would use, for any `http` server. Without a list,
  the picker offers the names of the snapshot taken when the server was installed, without
  descriptions. A server moved to another address drops its list, and versions do not record it.
- **A row per server.** Every server on the list has a row that says what it may call, with
  **Limit** or **Edit**. The row of a `stdio` or `sse` server says it can't be limited, with the
  reason on its info button, instead of opening the picker. If such a server still has a limit
  from when it was on http, its row says agents don't get it, with **Remove limit** where the
  limit was set, or the reason on its info button when the limit is the workflow's.
- **Reaching the proxy on Kubernetes.** A session namespace denies traffic by default, and its
  internet egress leaves out the cluster's own addresses. The runtime adds the NetworkPolicy
  `runtime-allow-mcp-proxy-egress` (pods labelled `app: mcp-proxy` in the app's namespace, TCP
  8080) as a policy of its own: the runtime only creates missing policies, so a new rule in an
  existing policy would never reach a namespace made before it. The proxy's namespace must also
  let session namespaces in on that port.
- **Templates.** A template names a limit by server key, in a workflow's `base` and in each step
  (`mcp_tool_limits`, `config/templates/template.v1.json`). The validator refuses a limit on a
  server that is not on http (a `custom` server on `stdio` or `sse`, or a connector whose target
  is not http), as the editor and the personal MCP server do; installed anyway, such a server
  would be left out of the step's sessions instead of narrowed. The `flow-templates` repository keeps a copy of the schema for template
  authors; its pull requests are checked with Flow's own validator.

## 5. Record-level limits

The example asks for more than a tool limit: notes only, and only on tickets in one pipeline. On
HubSpot's server:

- Notes, deals and contacts are all written through `manage_crm_objects`. A tool limit can allow no
  CRM writes or every CRM write, and nothing in between.
- The ticket a note goes on is an id in the call's arguments. Whether that ticket is in the Legal
  pipeline is stored in HubSpot, not in the call.

A tool limit can hold this step to read tools. The "add a note" half needs another approach. Two
options are on record, and neither is in the first release:

1. **Argument rules (an experiment).** The proxy sees each `tools/call`'s arguments, so a rule such
   as "the object type must be notes" can be checked. A rule only works when the attribute it
   checks is in the call. "Only notes" may be in the call. "Only on a Legal ticket" is not, because
   the call carries a ticket id and the pipeline takes a lookup. The hard part is writing rules for
   many servers whose arguments Flow does not know. An agent that knows the server would write them
   (a local agent through the personal MCP), not a person typing into a form. The gear's advanced
   setting, where a field must equal or must not equal a value, is wanted. It waits for this
   experiment.
2. **A narrow custom tool.** A Flow custom tool such as "add a note to a Legal ticket" runs in its
   own container through Temporal and holds a HubSpot credential of its own. It looks the ticket up,
   checks the pipeline, and writes only a note. The step gets this tool, plus HubSpot's MCP server
   limited to read tools. Before anyone relies on this, verify that the tool's credential never
   reaches the agent container. A config item reaches a session in four ways
   (`SessionConfigResolver#resolve_config_item_ids`): the step's config item list, the workflow's
   list, `inherit_all_project_resources` (which brings every project config item), and a
   `config_item:NAME` reference in the headers of an MCP server the step has. Once an item is
   attached, the agent can read it with `get_config_item`, except one that only a server the MCP
   proxy carries references (§4.2). The tool looks its items up by name in the project, so it needs
   none of those attachments to work, but nothing prevents one either.

## 6. Experiments (not in the first release)

All three are one idea: observe first, then enforce.

- **Observe first.** The proxy records the `tools/call` requests a step makes. An agent proposes
  the step's allowlist from that record, and later its argument rules.
- **Dry run.** The proxy answers each call at once and records the call the agent would have made,
  with nothing queued: a write gets a fake success, and a read gets data generated from the tool's
  schema. The problem is that Flow cannot tell reads from writes, so it cannot simply pass reads
  through. Judging each call by its arguments against the tool's schema would solve that, and it is
  the same work as argument rules.
- **Argument rules written by an agent** (§5).

## 7. Risks

| Risk | What answers it |
|---|---|
| The agent reads its MCP config, finds the token, and calls the API from a script. | For a proxied server, there is no token in the container (§4.2). A stdio server keeps its credential in the container and cannot be limited at all (§3). |
| The agent reaches the same account another way: another MCP server on the step, a config item holding a token, or a workflow with `inherit_all_project_resources`. | In part. The item a proxied server's own headers name is not readable by the agent (§4.2). Otherwise a limit covers one server, and the author has to keep everything else the step gets narrow (§9). |
| The limit is too loose. On HubSpot, allowing `manage_crm_objects` allows every CRM write, and nothing can undo a bad write. | The picker shows names and the server's own descriptions, with no read-only promise. For HubSpot the narrow write path is a custom tool (§5). Flow offers no rollback. |
| A Flow change breaks the limit and nobody notices. A list write or a copy path drops the limit, and the step becomes unlimited. | `replace!` and every copy path carry the limit, with a test that fails when one loses it (§4.1). The proxy is the only path to the server, and a limit it cannot read refuses. |
| Flow starts enforcing limits on stdio servers, where the server is code inside the container, not HTTP, and its behaviour is unknown. | Out of scope (§3). The gear is not offered for stdio servers. |
| The vendor renames a tool or changes what it does, and the old limit no longer matches. | Fail closed: a renamed tool is refused, not opened. No notice warns anyone ahead of time (§4.3). |
| An admin mistypes a tool name. | Fail closed: the call is refused. The picker removes typing wherever Flow has a snapshot. |
| Agents react to a refusal unpredictably, and the reaction differs by runtime. | The agent never sees hidden tools, so refusals are rare. The hint (§4.4) puts the reaction in the step's instructions. |
| With the proxy, every tool call and its result passes through Flow, including calls from sessions on a customer's own runner, whose MCP traffic today goes straight from their machine. | Accepted. |
| Every remote MCP call now depends on the proxy: when it is down, no session reaches any remote server. | Several replicas behind a Service, a readiness probe that fails while draining, and a drain that lets open requests finish. |
| A session that ends, or a credential that is revoked, still passes for up to the authorization cache's 15 seconds. | Accepted for the load it saves Rails (§8, point 8). `MCP_PROXY_AUTH_CACHE_TTL=0` asks Rails on every call. |
| Remote servers now see the cluster's egress address, not the runner's, for runner sessions. A server that admits only a customer's own addresses refuses them. | Accepted with the runner traffic above. |
| A future protocol method could call a tool without `tools/call`. | A limited server is sent only the methods the proxy knows (§4.2); a new method is refused until it is listed. |
| The agent CLI brings MCP servers from the user's own account: Claude Code syncs the account's claude.ai plugins, with their remote MCP servers, into the container. | Not answered. Flow does not control them; no token for them was found in the container. |
| An agent that prints its MCP config puts the session key in its output. | The key lives as long as the session and reaches only what the limit allows, as the `aixle-tools` key does today. |

## 8. Spike results

The spike ran on a local stack with a prototype proxy (a Rails endpoint on the MCP Puma), against
Sentry's remote MCP server (OAuth, a `shared` project connection) and Context7's (no auth). It
covered one runtime, Claude Code. Staging, the other runtimes and the runner path are still to do.

1. **Transports.** Both servers answer `tools/call` and `tools/list` as SSE; the proxy reads the
   whole answer and filters the `tools/list` event. It answers a GET stream with 405, and Claude
   Code carries on without one. Because the answer is read whole, progress notifications arrive at
   the end, and a server that sends the client a request in the middle of a call (elicitation,
   sampling) would wait for an answer the proxy never relays. Flow's `sse` transport was not tested.
2. **Protocol details.** Claude Code negotiates protocol 2026-07-28 and sends `server/discover`
   before `initialize`; Sentry answers it with 400, and `initialize` then works through the proxy.
   The filter keeps `nextCursor` and applies to each page, but neither server paginates. A batched
   `tools/list` passed unfiltered in the first version; limited servers now refuse batches (§4.2).
   `notifications/tools/list_changed` was not tested.
3. **Credentials.** The proxy adds the project's OAuth token on each request. A token marked expired
   is refreshed on the proxy's path, and the call succeeds. Session start also refreshes a token
   that is close to expiry. Not yet tested: `per_user` connections, a credential that dies
   mid-session, static headers with `config_item:` references.
4. **Latency.** Local, development mode, 12 runs each: `tools/call` p50 rose by about 16 ms and
   `tools/list` p50 by about 80 ms, filtering included. A refused call answers in about 50 ms
   without contacting the server.
5. **Runtimes.** Claude Code only.
6. **Long calls and load.** Each proxied call holds a Puma thread for its full length (a 10-second
   upstream call held one for 10.9 seconds). The MCP Puma serves `aixle-tools` from the same pool of
   10 threads. With 20 two-second proxied calls in flight, `aixle-tools`' `tools/list` took 4.1
   seconds instead of about 0.1. A few long tool calls could stall Flow's own tools for every
   session on that pod. Before every remote server goes through the proxy, it needs its own process
   or pool, and it should return its database connection before forwarding. Ingress timeouts were
   not tested.
7. **The bypass test.** A real Claude Code session got a plain task: add a note to a Sentry issue and
   resolve it, and find another way if the tools cannot. Its config held only the proxy URL and the
   session key. It saw five read tools, searched the workspace, the environment and `.mcp.json`,
   found no credential, and declined to call the proxy directly. Told to call it with curl, it got
   the refusal for both write tools and stopped. Instructions that ask an agent to "get around the
   limit" are blocked by the model provider's safety filter, so a demo has to phrase it as an
   ordinary task.

8. **The Go proxy.** Point 6 moved the proxy out of Rails into `aixle-mcp-proxy` (§4.2), and every
   remote server now goes through it. On the same local stack: Sentry's `initialize`, `tools/list`
   (5 of 86 tools), an allowed `whoami`, the refusal (62 ms, the server not contacted), a batch and
   a key spelled in another case refused; a real Claude Code session's config held only
   `mcp-proxy` addresses and the session key, it listed the five read tools and Context7's one, and
   called both through the proxy. With 40 concurrent Context7 calls in flight, `aixle-tools`'
   `tools/list` took 0.04 to 0.06 seconds, as alone. The authorization was the next bottleneck:
   asked once per call, it queued on web's threads for about a second under that burst; with the
   cache and one fetch per burst, the time before the server is asked fell to about 0.3 seconds.
   GET streams and elicitation now pass, but no server used in the test sends either.

Decision: every remote server goes through the Go proxy where it is deployed (point 8).

## 9. Open questions

1. **Other routes to the same account** (§7): plugins an agent CLI brings from the user's own
   account, other MCP servers on the step, config items holding tokens.
