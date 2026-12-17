# Aixle Insights: relaying agent telemetry

Status: implemented (the relay). Insights parses the logs and traces of every runtime but
OpenCode and stores no metrics (§7). Proxy log and transcript records, the
Copilot CLI stop at cleanup and the single retry policy built 2026-12-06.

Aixle Insights reports AI usage per organization, project and person. Companies that run
agents in Flow want those agents in Insights too. Flow already receives each agent's
OpenTelemetry through `docker/otlp-ingest`; this design forwards that stream — as the agent
wrote it — to the company's Insights organization, with Flow's knowledge of who ran it and
where attached.

## 1. Decisions

1. **The agents' own OTLP, not a Flow-made record.** Insights receives the logs, metrics and
   traces each CLI emits, unchanged except for §4. Insights parses each vendor's format; a new
   runtime in Flow is a new format for Insights. Where a vendor's reply or an agent's own
   transcript carries what its CLI's telemetry leaves out, it goes too, line by line as it
   was written (§6): the proxy's entries of model replies, Antigravity's and Kiro's
   transcripts. Transcripts that repeat the telemetry (Claude Code's, Copilot CLI's) stay out,
   or Insights would count their calls twice.
2. **Flow names the person, the project and the session.** The container sets its own
   resource attributes and the agent controls its environment, so identity is never taken
   from there. Flow attaches it after the batch has proven its session (§4).
3. **Everything the agents report is forwarded,** prompts, replies, tool arguments and tool
   output included. Only the session's own secrets — the `secret` config items it was handed —
   are masked. A project is forwarded only when its export switch is on, and only its sessions
   turn on the agents' full telemetry (`docs/design/agent-telemetry.md` §4).
4. **Each connection has its own credential,** issued by Insights when an owner's one-time
   pairing code is redeemed (§3). A deployment credential exists only to redeem codes.
5. **Through an outbox.** The ingest writes; a sender on a one-minute cron delivers (§5). What
   Insights fails to take is tried again for about four hours, a rate limit is waited out for
   up to a day, and what Insights refuses is never sent again. There is no history to replay: a
   project switched on starts with the activity that follows.

## 2. The path of one batch

```
agent CLI ──OTLP──▶ otlp-ingest (Go) ──JSON──▶ POST /api/v1/internal/usage_statistics
                                                   │  UsageStatisticsService proves each
                                                   │  resource's session (token + key)
                                                   ├─▶ Flow's own usage (unchanged)
                                                   └─▶ Insights::Relay.capture
                                                         project exported? ─ no ─▶ nothing
                                                         │ yes
                                                         ▼
                                                   Insights::OtlpEnvelope (§4)
                                                         ▼
                                                   insights_otlp_batches (gzip, pending)
                                                         ▼  insights_relay_workflow, every minute
                                                   Insights::Relay.drain ──▶ Insights
                                                         POST {INSIGHTS_URL}/partner/v1/aixle_flow/{logs|metrics|traces}
```

The capture never fails the ingest: Flow records its own usage either way, and an error in
the relay is reported and dropped.

At a session's cleanup, once its logs are collected, `Insights::Relay.capture_logs` puts the
collected logs that carry what the telemetry leaves out through the same envelope into the
same outbox (§6).

## 3. Connection and project switch

- **Pairing.** An Insights owner creates a one-time code (eight characters, fifteen minutes).
  A company admin enters it on any project's Integrations page (**Connect → Aixle
  Insights**); Flow redeems it with the
  deployment's id and secret (`INSIGHTS_URL`, `INSIGHTS_DEPLOYMENT_ID`,
  `INSIGHTS_DEPLOYMENT_SECRET`) and receives the connection's own secret, stored encrypted
  in the integration's credentials. One connection per company (`Integration`, provider
  `insights`, no project), listed among the project's integrations as a company-wide row.
- **Rotate** swaps the secret in one call; **disconnect** revokes it at Insights first and
  forgets it only then; the list's generic Remove refuses it. A 401 or 403 on any call marks
  the integration `error`; its row offers a new code and pending batches wait for it.
- **Per project:** an export switch, and optionally the Insights project to attribute to
  (`projects.settings["insights"]`), in the row's **This project** dialog. Without a mapping
  Insights matches by repository.

## 4. What Flow changes in a batch

`Insights::OtlpEnvelope` keeps each resource that proves the session it belongs to — the same
token-and-key check as the usage ingest, on the resource's attributes or, when the resource
has none, on its records' (Kiro and others put them on data points) — as an outbox row of its
own, since Insights takes one resource per request. A resource that proves no session is
dropped. Then, per resource:

| Change | Why |
| --- | --- |
| `terminal_session_token` and `terminal_session_key` removed at every depth | The key proves a batch to Flow; outside Flow it is a credential for that session's usage. |
| Session's `secret` config items masked in every string (`Sessions::SecretRedactor`) | The one set of values Flow knows are secret. A token typed into a prompt or read from a file is not known, and is sent as it is. |
| Resource attributes `user.email`, `insights.project.id`, `vcs.repository.url.full` and `aixle_flow.*` replaced with Flow's | Identity comes from Flow's records, never the container. |
| `service.name` set to `aixle-flow`; the agent's own moves to `aixle_flow.agent.service.name` | Insights refuses a resource named anything else. `aixle_flow.agent.type` names the runtime either way. |
| `aixle_flow.record.id` added to each log record | A hash of the record's content: a re-send (Flow's, or the agent SDK's own retry) carries the same id, so Insights can drop the duplicate. Spans already carry `traceId` + `spanId`; metric points are keyed by series and time. |

The resource attributes Flow sets (`Insights::Metadata`), each left out when unknown:

Every value is a string; Insights refuses a request whose `aixle_flow.session.id` is not.

| Attribute | Value |
| --- | --- |
| `service.name` | `aixle-flow` |
| `aixle_flow.agent.service.name` | the `service.name` the agent wrote, when it wrote one |
| `aixle_flow.version` | Flow's version |
| `aixle_flow.company.id` | the session's company |
| `aixle_flow.project.id`, `aixle_flow.project.name` | the session's project |
| `aixle_flow.session.id`, `aixle_flow.session.type` | the terminal session |
| `aixle_flow.workflow_run.id`, `aixle_flow.step_run.id` | for a workflow step's session |
| `aixle_flow.agent.type` | Flow's runtime id (`claude_code`, `kiro_cli`, …) |
| `aixle_flow.agent.billing_mode` | how the session's tokens are paid for: `subscription` (a plan with a usage limit) or `api_usage` (per token) |
| `aixle_flow.agent.subscription_type` | the plan, when the login names it; only beside `subscription` |
| `aixle_flow.agent.inference_provider` | who bills the tokens, when the login says: `anthropic`, `aws_bedrock`, `openai`, `google`, `xai` |
| `user.email` | the person the session ran for |
| `insights.project.id` | the project's mapping, when set |
| `vcs.repository.url.full` | the session's repository when it has exactly one, else the project's; userinfo removed |

`user.email` is sent whether or not Insights knows the person; Insights decides what to do
with an address that is not one of its members. Every session that runs an agent has a
person: a workflow run is owned by the person or trigger author who started it (or the team
member it was handed to), and a session without one gets no credential and does not start.
The credential a session runs on is always that person's, in the session's company or their
agency, so its owner's address is the same one.

The three billing attributes describe the credential the session's container was handed at
launch (`Agents::BaseAdapter#billing_profile`, kept in the session's metadata), not the
person's credential now: a person who signs in another way later does not change what an
earlier session ran on. They carry no part of the credential itself.

| Runtime | Login | `billing_mode` | `subscription_type` | `inference_provider` |
| --- | --- | --- | --- | --- |
| Claude Code | claude.ai sign-in | `subscription` | `pro`, `max`, `team`, `enterprise` | `anthropic` |
| Claude Code | API key, Claude Platform sign-in | `api_usage` | — | `anthropic` |
| Claude Code | Amazon Bedrock | `api_usage` | — | `aws_bedrock` |
| Codex | ChatGPT sign-in | `subscription` | the ChatGPT plan (`plus`, `pro`, `team`, …) | `openai` |
| Codex | API key | `api_usage` | — | `openai` |
| Gemini CLI | API key | `api_usage` | — | `google` |
| Grok | xAI sign-in | `subscription` | — | `xai` |
| Grok | API key | `api_usage` | — | `xai` |
| Kiro, Cursor, Copilot CLI, Antigravity | any | `subscription` | — | — |
| OpenCode | any | — | — | — |

OpenCode fronts many providers, each with its own ways to pay, so its sessions send none of
the three. A session that starts with no credential (a first sign-in inside an interactive
session) sends none either.

Everything else — the agent's other resource attributes, the scope, every record and its
attributes — is the agent's.
Record-level identity an agent writes (Claude Code's `user.email` is the account its
credential belongs to, which in Flow may be a company's shared login) is left as written;
Insights must attribute by the resource's `user.email`.

## 5. Delivery

`insights_otlp_batches` holds one row per captured resource: connection, project, session,
signal, gzipped payload, record count, state, attempts, next attempt, lease, last error.

`Insights::Relay.drain` runs every minute (`insights_relay_workflow`, overlap skip). Per
active connection it claims up to 2 000 due rows with a ten-minute lease (Claude Code exports
each signal every two seconds, about 90 rows a minute per session). Rows of the same
signal and the same resource are merged into one request — one resource entry with all their
scopes — of at most 1 000 records and 4 MB gzipped. A connection gets at most 50 requests per
drain (Insights allows 60 a minute), the signals taking turns; the rest waits for the next
drain.

| Insights answers | The relay |
| --- | --- |
| 2xx, nothing rejected | deletes the rows |
| 2xx with `partialSuccess` rejections | marks the rows `failed` with Insights' message; never sent again |
| 401 / 403 | marks the integration `error`; rows wait for a new code |
| 413 | splits the request in half; a single row too large is `failed` |
| 400 / 422 | marks the rows `failed` |
| 429 | holds the rows until `Retry-After` (else one minute) and stops this connection's drain; rows rate limited for a day turn `failed` |
| any other status (404, 5xx, …), or no answer | backs off 1, 2, 4 … 128 minutes; a row that fails again after the eighth retry, about four hours, turns `failed` |

Insights answers a condition on its own side with 5xx or 429 and keeps 422 and `partialSuccess`
for data that is wrong (its contract, amended 2026-12-04), so a refusal is final and a failure
is not. A `failed` row is reported to Sentry when it fails.

`failed` rows are deleted seven days after they failed. Disconnecting deletes the
connection's rows with it. The row's **This project** dialog shows how many batches wait,
since when, how many were not accepted, and the last error.

## 6. What the agents send

The relay forwards whatever each runtime emits to `otlp-ingest`; it neither adds nor
filters records. What each runtime emits, and the switches its adapter sets, belong to the
runtime adapters (`docs/design/agent-telemetry.md`). Insights should expect the formats of
every runtime in `config/agent_runtimes.json`.

- **Copilot CLI** exports a turn's spans when the turn ends. The turn that calls
  `finish_session` is still open when the session's container stops, so cleanup sends the CLI
  a SIGTERM first (`Agents::BaseAdapter#telemetry_flush_process`) and waits up to five
  seconds: the CLI closes the turn and exports it (1.0.114, measured in the TUI). A session
  cleaned up while still ready, or being suspended, is left alone, since
  `Sessions::Checks::AgentExited` fails a step whose CLI exits.
- **OpenCode** exports traces and logs, no metrics, and no content. Its usage is on the
  `SessionStep.attempt` spans (`gen_ai.usage.*`, `opencode.usage.cost_usd`, `session.id`);
  most of its spans and all its logs are its own internals. Cleanup stops it the same way as
  Copilot CLI so its last spans leave.
- **otlp-ingest** answers an agent 503 when the batch did not reach Flow (Flow down, slow or
  overloaded), which OTLP exporters retry, and 400 when Flow refused it (an unknown session, a
  wrong key), which no retry would change.

**Session log records.** `Insights::LogRecords` turns two kinds of collected log into OTLP
log records, one per line, sealed as in §4. They arrive once, at cleanup, at most 200 to an
outbox row.

- **The proxy's log, entries with a body.** The proxy in each agent container logs the model
  API calls of its runtime and keeps the body only of those its usage is read from
  (`Agents::BaseAdapter#mitm_logged_bodies`): Grok's and Kiro's model replies, Codex's replies
  and metrics. A reply can carry what the CLI's telemetry does not: Grok's
  `usage.cost_in_usd_ticks` (the CLI reports no cost), Kiro's `usage["kiro:credits"]` per call.
  An entry logged without its body (`<omitted: …>`) is left out. Codex's are the same calls
  its telemetry already reports.
- **Transcripts, every line** (`Agents::BaseAdapter#transcript_for_insights?`):
  Antigravity's conversation transcript (`<conversation id>.transcript.jsonl`), whose
  `PLANNER_RESPONSE` lines hold each call's model and tokens, which its hooks lack; Kiro's
  session transcripts (`sess_<id>.messages.jsonl`, a sub-agent's `sess_<id>.sub-<uuid>.jsonl`),
  whose `creditSplit` entries hold the session's cost for both of its model APIs, one of which
  the proxy does not keep. Their prompts and tool calls repeat the hooks'. A session restored
  from a suspended one gets its transcripts back from the checkpoint, lines its predecessor
  already sent included, so it sends only the lines written since it started.

| Field | Proxy entry | Transcript line |
| --- | --- | --- |
| resource | the session's, as in §4; `aixle_flow.agent.service.name` = `aixle-flow-proxy` | the same, with `aixle-flow-transcript` |
| `body.stringValue` | the entry's JSON line as the proxy wrote it: `ts`, `direction`, `host`, `path`, `url`, `method` or `status_code`, `headers` (credential headers `<redacted>`), `content_length`, `body`, `body_encoding` (`text` or `base64`), `body_truncated`; a streamed reply is the whole SSE stream | the line as the CLI wrote it |
| `event.name` | `aixle_flow.http_log` | `aixle_flow.transcript` |
| `aixle_flow.log.name` | `http.log` | the stored name above |
| `timeUnixNano` | the entry's `ts` | Antigravity's `created_at`, Kiro's `timestamp` |
| `aixle_flow.record.id` | as for every log record | as for every log record |

## 7. What Insights has to provide

In place: `POST /partner/v1/connections/claim` (deployment Basic auth, the company id as a
string), `GET /partner/v1/connection/projects`, `POST /partner/v1/connection/rotate`,
`DELETE /partner/v1/connection` and `POST /partner/v1/aixle_flow/{logs,metrics,traces}`
(connection Bearer). Each takes one resource per request, named `aixle-flow`, of at most
1 000 records and 5 MB gzipped, 60 requests a minute per connection; Flow sends that (§4, §5).
The logs endpoint stores the agents' own records, deduplicated on `aixle_flow.record.id`. It
parses those of Claude Code, Codex, Gemini CLI, Kiro and Cursor, and the activity of Grok and
Antigravity; the session log records (§6) give Grok's usage from its replies, Antigravity's
from its transcript and Kiro's session cost from its transcripts' `creditSplit`, one running
total per Kiro session. Traces are stored, and Copilot CLI's `chat` spans are its usage.
Records Insights cannot read are skipped, not refused. A `user.email` that is not one of the
organization's members is stored unattributed. Metrics are answered 200 and not stored.

Still to come:

- Storing metrics. Until then Kiro's cost arrives once, at cleanup, from its transcripts: its
  per-turn `kiro_cli_credits_consumed` metric reaches Insights and is dropped.
- Parsing OpenCode, whose usage is on its traces.
- Reading the billing attributes (§4) for its cost-saving recommendations.

## 8. Security and privacy

- **Content.** A switched-on project sends prompts, model replies, tool arguments and tool
  output. Only the session's known secrets are masked. The switch's description says so;
  projects run for clients should stay off.
- **The session key never leaves Flow,** and nothing in the agent container changes: no
  Insights URL, id or secret reaches it.
- **The connection secret** is stored encrypted, read only by the sender, never shown or
  logged. It writes into one organization.
- **The outbox** holds masked payloads for at most a minute in the normal case, about four
  hours while Insights fails (a day while it rate limits), and a week after a row turns
  `failed`.
- **Session log records** carry model requests and replies as the proxy logged them
  (credential headers redacted) and transcripts with the model's replies and tool output; the
  session's secrets are masked twice, in the container and by §4.

## 9. Alternatives considered

- **A Flow-made record per model call, prompt and tool call** (this design's first form):
  a normalized, priced record from every runtime, exported per session. Rejected in favour of
  the raw stream: Insights wanted the vendors' own telemetry, and real time over per-session
  delivery.
- **Relaying from `otlp-ingest` directly.** It forwards without storing, so every Insights
  outage loses data, and it cannot tell which company's connection a batch belongs to
  without the session lookup the Rails ingest already does.
- **An organization ingest token held by Flow:** whoever holds it writes as anyone in the
  organization. Replaced by a credential per connection.
