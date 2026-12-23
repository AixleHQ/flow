# Runtimes

A **runtime** is the actual LLM CLI that runs inside an agent's
container. The persona decides *who* the agent is; the runtime decides
*what model and tool it drives*. The same persona can run on any of the
nine supported runtimes — pick the one whose model and credentials you
have.

## Supported runtimes

| Runtime           | LLM provider | Docker image            | Notes                                                                   |
| ----------------- | ------------ | ----------------------- | ----------------------------------------------------------------------- |
| `claude_code`     | Anthropic    | `aixle/claude-code`     | Default; also runs on your own Amazon Bedrock account.                  |
| `cursor_cli`      | Cursor AI    | `aixle/cursor-cli`      | Editor-style autocomplete and edits.                                    |
| `codex`           | OpenAI                                                                                     |
| `gemini_cli`      | Google       | `aixle/gemini-cli`      | Google Gemini CLI.                                                      |
| `antigravity_cli` | Google       | `aixle/antigravity-cli` | Google Antigravity CLI; separate runtime, not a Gemini CLI replacement. |
| `grok`            | xAI                                                                                        |
| `kiro_cli`        | AWS          | `aixle/kiro-cli`        | AWS Kiro CLI, run on its V3 engine. Metered in credits, not tokens.     |
| `copilot_cli`     | GitHub       | `aixle/copilot-cli`     | GitHub Copilot CLI; one Copilot plan, models from several vendors.     |
| `opencode`        | Anomaly      | `aixle/opencode`        | The open-source OpenCode agent, on the model provider you sign in to.   |

Locally the platform starts a step's container from these images:
`make setup` and `make pull-agents` pull the ones a release published and
tag them with these names, and `make build-agents` builds them from the
checkout. A deployed environment pulls them from its registry instead (`AGENT_IMAGE_PREFIX`,
`AGENT_IMAGE_TAG`). Each runtime has an adapter under
`app/services/agents/` (`*_adapter.rb`) that knows how to launch the
CLI, feed it the assembled context, wire up MCP servers, and record
usage and cost.

## Credentials

Each user connects each runtime once per company, on their **Profile**
page (admins can inspect them under **Admin → Agent Credentials**). The
connection opens a terminal in the page and runs the CLI's own login;
the credential file the CLI writes is captured, stored encrypted, and
injected only at container start — it never lives in the image.
[Connecting an agent](/docs/connecting-agents) has the steps for each one.

| Runtime           | What you sign in with                                                                  |
| ----------------- | -------------------------------------------------------------------------------------- |
| `claude_code`     | An Anthropic API key, a Claude subscription login, or an Amazon Bedrock connection.    |
| `cursor_cli`      | A Cursor account (`agent login`).                                                      |
| `codex`           | A ChatGPT account, signed in with the device-code flow.                                    |
| `gemini_cli`      | A Gemini API key.                                                                      |
| `antigravity_cli` | A Google account, signed in through `agy`'s own interactive OAuth login.               |
| `grok`            | An xAI account, signed in with the device-code flow (or an xAI API key).                   |
| `kiro_cli`        | A Kiro account, signed in with the device-code flow.                                   |
| `copilot_cli`     | A GitHub account with a Copilot plan, signed in with the device-code flow.             |
| `opencode`        | One model provider, signed in through OpenCode's own `opencode auth login`: an API key, a LiteLLM proxy's address and key, or a ChatGPT, xAI, GitLab, OpenCode Console, Snowflake Cortex, GitHub Copilot or Poe sign-in. |

An OpenCode connection is one sign-in to one model provider, made in
the login terminal in OpenCode's own provider picker. GitLab takes
gitlab.com or a self-managed instance over https. The terminal refuses,
with a message, a sign-in that uses a cloud profile on the machine
(Amazon Bedrock with an AWS profile, Google Vertex with application
default credentials, Azure through `az`), DigitalOcean's sign-in,
LiteLLM's SSO sign-in (its API key works), and a login to more than one
provider at once. A company's own LiteLLM proxy connects with its
address and a LiteLLM key; the model picker then lists the models the
proxy serves. Flow keeps the ChatGPT, xAI,
GitLab, OpenCode Console and Snowflake sign-ins renewed; an API key, a
GitHub Copilot sign-in and a Poe sign-in have nothing to renew. The
model picker lists the signed-in provider's models as OpenCode reports
them when the login finishes; until then it offers only OpenCode's
default model.

A step fails immediately with a "no credentials" error if the runtime's
credentials aren't configured for the user who triggered the run.

## Cost tracking

The platform records `cost_cents` and token counts per session. Where
the numbers come from depends on the runtime:

| Runtime           | Usage source                                                                               |
| ----------------- | ------------------------------------------------------------------------------------------ |
| `claude_code`     | OpenTelemetry, streamed during the session.                                                |
| `cursor_cli`      | What Cursor bills, Cursor's token rate on Teams plans included: its usage API, read at cleanup for the session's own chats, its subagents' included. |
| `codex`           | OpenTelemetry, streamed; the proxy log at cleanup as a fallback.                           |
| `gemini_cli`      | OpenTelemetry, streamed.                                                                   |
| `antigravity_cli` | Per-model token totals from `agy`'s conversation transcripts, read at cleanup, priced from each model's configured pricing. |
| `grok`            | The session's proxy log, priced from the xAI model catalogue.                              |
| `kiro_cli`        | Credits: the CLI's own credit telemetry, else the running total in its session transcript, else the credits on its model responses in the proxy log, else the change in the account's credit counter. |
| `copilot_cli`     | GitHub AI credits per model call, from the CLI's OpenTelemetry traces, streamed (`COPILOT_AI_CREDIT_USD` per credit). |
| `opencode`        | OpenTelemetry traces, streamed: each model call's tokens and OpenCode's cost for it; at cleanup, what OpenCode's own session totals hold beyond them. The cost is the provider's where it reports one, else OpenCode's catalogue price; a ChatGPT or Copilot sign-in reports 0. |

A Kiro session that pins no model shows `auto` under **Models**: Kiro routes
each call to a model itself and does not say which.

If `cost_cents` is `null` on a finished session, the runtime didn't emit
usage events; check **Admin → Session Logs**.

### The proxy in the session container

Every session container starts [mitmproxy](https://mitmproxy.org) on
`localhost:8888`. The container makes its own certificate authority when it starts,
trusts it, and points the agent's `HTTPS_PROXY` at the proxy, so the agent's HTTPS
calls pass through it. The proxy writes `http.log`, and only for the runtime's own
provider hosts (`api.anthropic.com` for Claude Code, `chatgpt.com` for Codex, and so
on); everything else passes through unlogged.

- **What a line holds.** Method, URL, status and headers, with credential headers
  (`Authorization`, cookies, API-key headers) replaced by `<redacted>`. A body is kept
  only for the calls a runtime's usage is read from (Codex's responses and metrics,
  Grok's completions, Kiro's responses), never for sign-in or token endpoints, and the
  session's own secrets (config items, tokens, cloud credentials) are masked in it.
- **Where it goes.** At cleanup the container uploads `http.log` to the platform's file
  storage with the session's other logs. Codex (as a fallback), Grok and Kiro price
  their usage from it, as the table above says. When a project sends its telemetry to
  Aixle Insights, the entries that kept a body go there too.
- **Who sees it.** Only a platform super admin can download it, from
  **Admin → Session Logs**, and each download is recorded in the operator audit log. It
  is deleted with its session or project.

## Usage limits

The Usage limits card on the Profile page shows each runtime's *remaining*
subscription quota. A runtime whose login bills per token (an API key, a
Bedrock connection) has no subscription window, so it is omitted from the card.
The source depends on the runtime:

| Runtime           | Remaining-quota source                                                                 |
| ----------------- | -------------------------------------------------------------------------------------- |
| `claude_code`     | Anthropic's OAuth usage endpoint — 5-hour and weekly windows (subscription logins only). |
| `codex`           | ChatGPT's usage endpoint — primary/secondary windows and monthly spend (ChatGPT logins only). |
| `cursor_cli`      | Cursor's dashboard `usage-summary` — plan allowance, Cursor Models / Other Models, on-demand. |
| `grok`            | The CLI's billing endpoint — weekly credit and monthly spend (signed-in sessions only).    |
| `kiro_cli`        | Kiro's credit allowance for the billing period, from its control-plane API.            |
| `antigravity_cli` | A snapshot of `agy`'s own `/usage` view, captured at the end of each session.          |
| `gemini_cli`      | — (API-key only; no subscription quota to read).                                       |
| `copilot_cli`     | — (one Copilot plan, no per-window quota reading).                                     |
| `opencode`        | — (no quota reading for the signed-in provider).                                       |

## MCP support

Every runtime's adapter writes the CLI's own MCP configuration, so all
nine reach the same MCP servers. The internal `aixle-tools` server
(board tools, progress, session lifecycle) is always connected
regardless of runtime — see [MCP servers](/docs/mcp).

## See also

- [Agents](/docs/agents) — personas, the container layout, and how context
  is assembled.
- [MCP servers](/docs/mcp) — the tool layer every runtime shares.
