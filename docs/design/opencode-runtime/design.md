# OpenCode runtime — design

**Status:** Phase 1 built. Where the build departs from the proposal, the section says so.

**Runtime id:** `opencode`, the ninth built-in runtime.

The reference for every provider OpenCode signs in to is [provider-auth.md](./provider-auth.md);
the test cases and what each one measured are in [auth-variants.md](./auth-variants.md).
This document decides how Flow runs the CLI.

## 0. Summary

**What.** Run [OpenCode](https://github.com/anomalyco/opencode) V2 (a single binary, `opencode`)
as an agent runtime. OpenCode is one coding agent in front of many model providers: a person
signs in to one of them (an API key for any of 312 providers, or a subscription such as
ChatGPT, GitHub Copilot, SuperGrok, GitLab Duo, Snowflake Cortex) and the sessions run on it.

**Why.** It opens every provider OpenCode knows without Flow writing a sign-in for each:
OpenRouter, Mistral, DeepSeek, Groq, a company's own Azure OpenAI or Bedrock, a ChatGPT
subscription in a CLI that is not Codex. Teams whose model vendor Flow has no runtime for can
use Flow.

**The rule that bounds it.** Flow accepts a sign-in that OpenCode can finish inside its own
terminal, and only stores what OpenCode produced and hands it back later. Flow builds no
sign-in screen of its own for any provider.

**How hard.** Medium to large. Sign-in, delivery and renewal reuse what Flow already has (the
login terminal, the credential write-back, the refresh broker). The new parts are that OpenCode
keeps its credentials in SQLite rather than a file, and that the provider behind one runtime
differs per person, so Flow renews tokens for five OAuth providers and reads each one's errors.

## 1. Product facts (OpenCode 2.4.6)

Measured in containers; the per-provider results are in [auth-variants.md](./auth-variants.md).
The pin is now 2.6.7. Re-checked on it: the image build's probe (credential export and import,
the sidecar's copy, a conversation's import and its totals), the OTLP capture (the same
attributes, `SessionStep.attempt` unchanged), the screens behind `TurnEndDetector` and
`PromptReadyDetector`, and a source diff of the CLI flags, the database tables Flow reads, the
limit and sign-in messages and the token endpoints.

| Fact | Consequence |
| --- | --- |
| One 267 MB binary per platform, published with `SHA256SUMS` on the GitHub release | The image downloads the pinned release and checks it, like Kiro and Antigravity |
| Credentials live in `~/.local/share/opencode/opencode.db` (SQLite, table `credential`, plain-text JSON), next to sessions | Flow never stores the database. `opencode auth export` prints the credentials as JSON and `opencode auth import <file>` restores them in a fresh home |
| At start-up OpenCode renews every stored OAuth credential that is due, not only the one a run uses | A session gets exactly one credential, never a person's whole set |
| Its traffic honours `HTTPS_PROXY` and `NODE_EXTRA_CA_CERTS`: model calls, the catalogue (`models.opencode.ai`) and token renewals all went through Flow's proxy in a Flow agent image | The HTTP log and the refresh broker work unchanged |
| A stored credential beats an environment variable, which beats an `apiKey` in the config | Delivery by import is enough; nothing in a project's environment can swap the account |
| With no credential, the `opencode` provider still runs its free models; `OPENCODE_DISABLE_FREE_MODELS=1` turns that off | Sessions set it, so a broken credential fails instead of quietly sending code to a free model |
| Config: `~/.config/opencode/opencode.json` with `model` (`provider/model#variant`), `permissions`, `mcp.servers` (`local` with `command`, `remote` with `url` and `headers`), `instructions`, `skills`, `update`, `share` | One generated file covers model, MCP, permissions and context |
| Two interactive interfaces: the full TUI, `opencode [--standalone] [--auto] [--prompt <text>]`, which draws on the alternate screen, and `opencode mini [--standalone] [--session <id>] [--prompt <text>]` (2.5), which prints the conversation into the terminal under a one-line input box and a status line. `mini` has no `--auto` | Sessions run `mini`, so the stored session log keeps the conversation; the config's allow-all `permissions` rule answers every permission |
| Exports OpenTelemetry traces and logs (JSON, through `HTTP_PROXY`) when `OTEL_EXPORTER_OTLP_ENDPOINT` is set, every 5 seconds and on exit, and honours `OTEL_RESOURCE_ATTRIBUTES`; each model step's `SessionStep.attempt` span carries its tokens and `opencode.usage.cost_usd`. No metrics, and no signal carries prompts, replies or tool output | Usage streams from the step spans; OpenCode's SQLite totals fill in at cleanup what the spans missed (§4.9) |
| `OPENCODE_CONFIG_CONTENT` is a config layer over `opencode.json`, read at start-up | The session's model goes in through it, so the generated config stays one file for every session |

## 2. Decisions at a glance

| Question | Decision |
| --- | --- |
| How a person signs in | The login terminal runs OpenCode's own `auth login`: the person picks the provider and the method in OpenCode's prompts. Flow captures `auth export` |
| What one Flow credential holds | One OpenCode credential (one integration), as `auth export` prints it. Signing in again replaces it |
| Which credentials are accepted | `key` and `oauth`. Refused with a message: `external` (AWS profile, Google ADC, `az`) until Phase 2, DigitalOcean, and LiteLLM's SSO sign-in (its API key is accepted) |
| Delivery | The credential file is written 0600 and imported by the launch script, which deletes it. A renewed token reaches a running session by the same import |
| Renewal | Every OAuth renewal goes through the refresh broker, so Flow renews once under the credential row's lock and every session gets the result. A sidecar copies the credential row out of SQLite for the write-back, for a renewal that reached the vendor directly |
| Model | From `opencode models` inside the container, filtered to the credential's provider; the session's model goes in through `OPENCODE_CONFIG_CONTENT` |
| Reasoning effort | Not offered in Phase 1; each model runs at its default variant |
| Usage | Streamed from the step spans over OTLP; at cleanup, what OpenCode's per-session totals in SQLite hold beyond them, copied out by the same sidecar |
| Free models | Off in every session |
| Suspend and restore | The newest conversation's `opencode session export` is saved, never the database; the restored session imports it and continues it with `--session` |

## 3. Scope and phases

**Phase 1 (this build).**

- Registry entry, image, adapter, launch commands, frontend type and badge, docs, changelog.
- Sign-in through OpenCode's own `auth login` for:
  - every `key` integration (the 312 catalogue providers and the key methods of the others);
  - every OAuth method that finishes in a container: ChatGPT (O1–O3), GitHub Copilot (O4, O5),
    SuperGrok (O6), the OpenCode Console (O7), GitLab (O8, O9), Snowflake (O10), Poe (O11).
- Server-side renewal and the refresh broker for every OAuth method that renews (§4.4), so
  parallel sessions are safe also for the strict-rotation providers (GitLab, the OpenCode
  Console, Snowflake with single-use refresh tokens).
- Interactive and automatic sessions, workflow steps, `aixle-tools` MCP and the project's MCP
  servers, the session context, skills, the model catalogue and per-session usage.

**Phase 2.** `external` credentials through Flow's cloud access (AWS, Google, Azure OIDC):
OpenCode's Bedrock profile, Vertex ADC and Azure `az` paths. These need the cloud credentials in
the session container, which the cloud-access design keeps out of agent containers today.

**Out of scope.** Local and self-hosted model servers (Ollama, LM Studio, vLLM): they need the
container to reach a host on the customer's network, which is the external runner's job, not
this runtime's. DigitalOcean: its sign-in returns to `localhost:1456` in the browser and cannot
finish in a container.

## 4. Design

### 4.1 Registry entry and image

```json
{
  "id": "opencode",
  "label": "opencode",
  "product_name": "opencode",
  "vendor": "Anomaly",
  "image": "opencode",
  "dockerfile": "docker/opencode/Dockerfile",
  "cli_version": "2.6.7",
  "cli_latest": null,
  "cli_releases": { "github": "anomalyco/opencode", "tag_prefix": "v" },
  "reasoning_effort": { "levels": [], "models": [], "note": "opencode runs each model at its default reasoning variant." }
}
```

`docker/opencode/Dockerfile` builds on `agent-base-core` like every runtime:

- a user `opencode`, home `/home/opencode`;
- the release tarball for the platform, checked against a checksum pair kept in the Dockerfile
  per release (the registry test already demands a pair for the pin);
- `/etc/aixle-cli-version` from `opencode --version` (which prints `opencode v2.6.7`);
- `OPENCODE_DISABLE_AUTOUPDATE=1` and `OPENCODE_DISABLE_FREE_MODELS=1` in the image environment;
- scripts in `/opt/aixle/`: `opencode-login` (§4.2), `opencode-session` (§4.5),
  `opencode-import`, which hands OpenCode the credential file (§4.4), `opencode-sync`, the
  sidecar that copies the credential and the usage totals out of SQLite (§4.4, §4.9),
  `opencode-conversation`, which saves and loads a suspended conversation (§4.12), and
  `opencode-env`, the proxy variables the exec'd ones source (§4.4);
- an integration-boundary check at build time: import a fake key and a fake OAuth credential,
  compare what the sidecar reads from SQLite with `opencode auth export`, and require the
  `session_v2` columns the usage copy reads. A release that renames either table or its columns
  fails the build instead of every session's write-back or usage. The same check hands over a
  renewed token and a second sign-in as §4.4 does, and requires each to replace the credential
  its provider had. It also imports a fake conversation and requires its id, its exported totals
  and its `session_v2` totals to come back as §4.12 reads them, and the sidecar's usage query,
  which also reads `session_message`, to return them.

### 4.2 Sign-in

`AUTH_COMMANDS["opencode"]` is `/opt/aixle/opencode-login`
(`docker/opencode/aixle-opencode-login.sh`). It starts from an empty database, runs
`opencode auth login --standalone`, exports what OpenCode stored, and writes the export to
`~/.aixle/opencode-auth.json` (0600) only when Flow can run sessions on it. Otherwise it prints
why, clears the database and lets the person choose again. The proposal chained `auth login` and
`auth export` directly; the wrapper exists so a refused sign-in is explained in the terminal
instead of ending in an empty capture.

- OpenCode asks which provider and which method (key, browser, device code, plus the forms a
  provider needs: Azure resource name, Snowflake account). Flow adds no screen.
- Browser sign-ins that call back to `127.0.0.1` end with OpenCode asking for the address the
  browser was sent to; the person pastes it into the same terminal. Measured for ChatGPT, GitLab,
  Snowflake and Poe's shape (auth-variants O1, O8, O10, O11).
- The watcher reports done when the export file contains `"integrationID"`.
- A company's own LiteLLM proxy signs in with OpenCode's LiteLLM integration.
  Its "LiteLLM API key" method asks for the proxy address in OpenCode's form and keeps it in the
  entry's `metadata.baseURL`, so the export restores it, and the models are discovered from the
  proxy. `baseURL` is part of the credential's identity, like a GitLab `instanceUrl`. "Sign in
  with LiteLLM" (SSO) renews its token in the container and is refused until that is checked.

At cleanup the adapter's `extract_credentials` applies the same rules again, and keeps the
export only when:

- it holds exactly one credential;
- its `value.type` is `key` or `oauth` (an `external` credential is refused);
- its integration is not `digitalocean` (its sign-in cannot finish in a container anyway);
- it is not a LiteLLM `oauth` sign-in.

A refused capture stores nothing.

### 4.3 The stored credential

`config_data` is the one export entry:
`{id, integrationID, label, active, value}`.

`value` is one of:

- `{type: "key", key, metadata?}`;
- `{type: "oauth", methodID, access, refresh, expires, metadata?}`.

Form answers travel in `metadata` (Azure `resourceName`, Snowflake `account`, GitLab
`instanceUrl`). The credential's own `metadata` gets the provider id (`opencode_integration`)
and the model list (`opencode_models`, §4.8).

### 4.4 Delivery and renewal

**Delivery.** `credential_files` writes the entry, as a one-element export array, to
`~/.aixle/opencode-import.json` (0600). `/opt/aixle/opencode-import`
(`docker/opencode/aixle-opencode-import.sh`) hands it to OpenCode and deletes it: the launch
script (§4.5) calls it before OpenCode starts, and a token Flow renews while a session runs, or a
new sign-in, reaches the session the same way (`deliver_credential` writes the file and execs the
script).

In a fresh home the script runs `opencode auth import`. That command only adds: it skips an id
the database already holds, imports a second sign-in to the same provider as inactive, and exits 0
for both. So when the database has a credential for the provider, the script replaces the value of
the active row itself, in SQLite, and keeps the row's id, which the running session refers to it
by. OpenCode reads the row on every model request, so the next request uses the new token
(measured on 2.6.7 with a running `opencode mini`).

`opencode auth import` starts OpenCode, and OpenCode renews every due credential when it starts. A
command exec'd into the container does not inherit the proxy variables the entrypoint exports, so
the script sets them itself before the import when the proxy's CA is in the home
(`/opt/aixle/opencode-env`, which the conversation save in §4.12 sources too): without them,
OpenCode would renew a due token at the vendor, past the broker, and for the single-use OpenCode
Console and Snowflake tokens that revokes the sign-in. The import's own output is dropped, because
a schema error quotes the file.

**Lifecycle, per integration.** `credential_lifecycle` declares `expiry: :token`,
`refresh: :server`, `rotation: :rotating`; `rotation_for(config)` answers `:rotating` for the
OAuth credentials of `openai`, `xai`, `gitlab`, `opencode` and `snowflake-cortex`, and `:static`
for the rest. A `key` credential has no expiry; because the runtime declares `expiry: :token`,
the sweep still selects it while `expires_at` is empty, and `perform_refresh!` answers
`not_needed`, as for a Claude Code API key.

| Integration | Expiry | Rotation | Parallel sessions |
| --- | --- | --- | --- |
| any `key` | none | static | fine |
| `github-copilot` | none | static | fine |
| `poe` | the API key's, if Poe sets one | static | fine |
| `openai` (ChatGPT) | 1 hour or 10 days | rotating, but a spent refresh token still renews | fine |
| `xai` | 6 hours | as `openai` | fine |
| `snowflake-cortex` | 10 minutes | static by default; rotating with chain revocation if the account requires single-use tokens | fine, through the broker |
| `gitlab`, `opencode` | 2 hours, 30 days | strict: each renewal cuts every other copy off, and the OpenCode Console revokes the whole chain when a spent token is reused | fine, through the broker |

**Refresh broker.** `refresh_broker_endpoints` lists the fixed token endpoints, all measured
going through the proxy: `auth.openai.com/oauth/token`, `auth.openai.com/api/accounts/oauth/token`,
`auth.x.ai/oauth2/token`, `gitlab.com/oauth/token`, `opencode.ai/console/auth/device/token`.
Snowflake's endpoint is per account and a self-managed GitLab's is its `instanceUrl`, so the
proposal's wildcard did not work: the in-container proxy matches `host/path` exactly. The build
adds `BaseAdapter#refresh_broker_endpoints_for(credentials)`, which the session's
`CREDENTIAL_REFRESH_TARGETS` and the broker's check both use; OpenCode answers with the one
endpoint the stored credential renews against, and the other runtimes with their fixed list.
The broker's check of a stored block's expiry moved behind `refresh_block_expires_at`, because
OpenCode keeps it as `expires`, not Claude's `expiresAt`.

The adapter renews each integration server-side (`perform_refresh!`) with the request OpenCode
itself sends (client id from the stored `metadata`, Snowflake's Basic header, the Console's
JSON body), and answers the CLI with `token_response`: access token, refresh token, lifetime.
OpenCode reads a ChatGPT sign-in's account from the answer's `id_token` and throws without one,
so for `chatgpt-browser` and `chatgpt-headless` the answer repeats the access token there, which
carries the same claim. A host taken from the credential (a GitLab instance) has to be `https`,
and the token request goes through `SafeHttp`, which refuses a private address and pins the one
it checked. A Console credential is renewed only against `opencode.ai/console`. Every renewal
then happens once, in Flow, under the credential row's lock; a CLI that presents a token Flow
already replaced gets the tokens that replaced it, and the sweep renews idle credentials before
they lapse.

**Write-back.** A renewal reaches the vendor directly when the broker cannot be reached. OpenCode
then writes the result to SQLite, which the watcher cannot read. The sidecar the launch script
starts (`/opt/aixle/opencode-sync`) checks the `credential` rows' `time_updated` every three
seconds and, when one changes, writes the rows in export form to
`~/.aixle/opencode-credential.json`. That file is the adapter's `writeback_file_paths`, so the
existing live write-back (`AgentCredentialSyncController`) and the cleanup merge take it.

- `merge_container_credentials` is OpenCode's own: from an `oauth` credential the container may
  replace `access`, `refresh` and `expires`, only with a later expiry, and nothing else. The
  provider, method and `metadata` stay the stored ones, so a container cannot redirect the next
  renewal to a host of its own. A `key` credential has nothing a container may replace.
- `credential_identity` is the integration, the method and the identity fields of `metadata`
  (`accountID`, `account`, `clientID`, `instanceUrl`, `server`, `email`); a copy whose identity
  differs is refused.

### 4.5 Launch

Files written per session:

- `~/.config/opencode/opencode.json`:
  - `permissions`: allow everything;
  - `mcp.servers`: `aixle-tools` as `remote` with the session key header, then the project's
    servers;
  - `instructions`: the session context file;
  - `update: "disable"`, `share: "disabled"`, `snapshots: false`;
- the session context (§4.6);
- the credential file (§4.4).

Environment: `OPENCODE_DISABLE_FREE_MODELS=1`, `OPENCODE_DISABLE_AUTOUPDATE=1`,
the proxy variables the entrypoint already sets.

Command: `[OPENCODE_CONFIG_CONTENT='{"model":"<provider/model>"}'] /opt/aixle/opencode-session
mini --standalone [--prompt "$(cat <prompt file>)"]` in the `agent` pane. The launch script
(`docker/opencode/aixle-opencode-session.sh`) imports and deletes the credential file, starts the
sidecar once per container, and `exec`s OpenCode with its arguments. The proposal put `model`
into `opencode.json`; it moved to `OPENCODE_CONFIG_CONTENT` because the config files are built
from the credential and the session's telemetry settings, not its model, and the launch command
is where every runtime takes its model. Interactive and automatic sessions use the same command; an automatic one gets the
prompt.

The first build ran the full TUI with `--auto`. The TUI draws on the alternate screen, so once
OpenCode exited the stored session log replayed to a bare shell prompt. `mini` prints each prompt,
reply and turn summary into the terminal and leaves them there when it exits, which is what the
log replays. It has no `--auto`; the generated config's allow-all `permissions` rule answers every
permission (measured: a bash tool call ran without a question). `OTUI_USE_ALTERNATE_SCREEN=false`
was the other option: it keeps the TUI on the main screen, but the TUI still repaints one
screen-sized frame, so earlier turns never reach the scrollback.

### 4.6 Context, instructions, skills

The session context goes to `~/.config/opencode/aixle-session-context.md`, named in
`instructions`. Skills install into `~/.config/opencode/skills`, which OpenCode reads as its
global skills directory. OpenCode also loads `.claude/skills` and `.agents/skills` in the project
(its compatibility plugin; measured with a skill in `/workspace/.agents/skills`), so BMAD uses
the installer's `opencode` tool id, which writes `.agents/skills`.

### 4.7 MCP

`mcp_config` renders `mcp.servers` in `opencode.json` (`mcp_merge_strategy :merge_json`).
`aixle-tools` is `remote` with `X-Session-Key`; a project's stdio server becomes `local` with
`command` and `environment` from `mcp_stdio_args` / `mcp_stdio_env`.

### 4.8 Models and reasoning effort

`collect_credential_metadata` runs `opencode models --standalone` in the login container after
sign-in, keeps the lines of the credential's provider, and stores them in the credential's
metadata (Copilot's pattern). The proposal also read them at session cleanup; that was dropped:
OpenCode renews every due credential when it starts, and a command exec'd into a session
container has none of the proxy variables the entrypoint exports, so the renewal would bypass
the broker and spend a refresh token Flow still holds. `fetch_available_models_with_source` returns that
list; until it exists the picker offers only the default, which OpenCode picks for the provider.
The proposal fell back to the catalogue's models; `opencode models` is the catalogue, so there
is no second source. The model id Flow stores is OpenCode's `provider/model`.

Reasoning effort is OpenCode's model variant (`provider/model#variant`). `opencode models` does
not list variants, and their names differ per provider, so Phase 1 offers no level: the
registry's `reasoning_effort` has only a `note`, and the session command passes no variant.

### 4.9 Usage and cost

**Streamed.** A session gets `OTEL_EXPORTER_OTLP_ENDPOINT` (the platform's collector, or a
runner session's callback) and `OTEL_RESOURCE_ATTRIBUTES` naming the session, as Copilot CLI
does. OpenCode exports traces and logs every 5 seconds and on exit, through the container's
proxy like its other traffic; the proxy logs only the vendors' hosts, so the collector's
traffic stays out of its log. Each model call closes a `SessionStep.attempt` span with
`gen_ai.provider.name`, `gen_ai.request.model`, `session.id` and the call's tokens
(`gen_ai.usage.input_tokens`, `output_tokens`, `cache_read.input_tokens`,
`cache_creation.input_tokens`) and cost (`opencode.usage.cost_usd`). `ingest_usage` records one
event per span: the input count includes the cached tokens, which the platform counts apart,
and the output count includes the reasoning tokens, which the platform counts as output.

**Reconciled at cleanup.** OpenCode keeps each session's totals in SQLite (`session_v2`:
`cost`, `tokens_input`, `tokens_output`, `tokens_reasoning`, `tokens_cache_read`,
`tokens_cache_write`, `model`). They also count what no step span reports (the title OpenCode
generates for a session) and the calls whose spans never left the container. So:

- the sidecar writes the `session_v2` rows to `~/.aixle/opencode-usage.json` whenever one
  changes. A session whose model came from the config (every session Flow starts on a picked
  model) has no `model` there; the sidecar takes it from the session's latest assistant message
  in `session_message`, so the totals are not recorded under an unknown model;
- cleanup sends SIGTERM to OpenCode (`mini` and the server it starts) and the sidecar
  (`telemetry_flush_process`): OpenCode exports its last spans and exits within a second, the
  sidecar copies the totals once more;
- `collect_usage` marks the session, then records, per OpenCode session (a subagent's
  included), what its totals hold beyond the events streamed for it. A span that arrives after
  the mark is dropped.

Measured on a three-step run: the spans held 3930 input, 276 output and 11392 cache-read
tokens, the totals 4034, 334 and 11776.

**Volume.** OpenCode traces its own internals too: about 400 KB of spans for a one-line answer.
They have no switch, and its logs, which are its own diagnostics, have none either
(`OTEL_LOGS_EXPORTER` is not read). Flow parses each batch for the step spans and drops the
rest; for a project exported to Aixle Insights, the relay forwards all of it.

**Cost.** The cost is OpenCode's own: the price the provider reports for a call where it does,
otherwise OpenCode's catalogue price. A sign-in to a subscription (ChatGPT, GitHub Copilot)
reports 0 (measured for ChatGPT), so such a session shows its tokens at no cost.

### 4.10 Failure signalling

Errors the detectors must read, from auth-variants:

| What happened | What OpenCode prints | Flow reads it as |
| --- | --- | --- |
| Bad or revoked key | `provider.auth` 401 | sign-in failure |
| Renewal with a dead refresh token | `provider.auth` `invalid_grant` | sign-in failure |
| Snowflake stale copy | `unknown` "Snowflake token request failed (400): … invalid_grant" | sign-in failure |
| GitLab revoked token | `provider.unknown` "GitLab API key is missing" | sign-in failure |
| No SuperGrok | `provider.internal` "personal-team-blocked:spending-limit" | quota (no subscription) |
| No GitLab Duo | `provider.unknown` "Access denied to GitLab AI features" | missing entitlement |
| Snowflake trial or plan | `provider.auth` 403 `003001` "This account is not allowed to access this endpoint" | missing entitlement, not sign-in |
| Overloaded model | `provider.internal` 503, retried | transient |
| Unknown model | `provider.no-route` | configuration |

OpenCode prints these in the pane. `AuthErrorDetector` reads the renewal and refusal messages
(ChatGPT's "sign-in has expired or was revoked", the Console's "Reconnect OpenCode Console to
continue", "GitLab API key is missing", Snowflake's "Invalid OAuth access token", Anthropic's
"invalid x-api-key", and `run opencode auth login`). `QuotaErrorDetector` maps `opencode` to its
own pattern list: OpenCode's limit messages, xAI's spending-limit code and the Anthropic, OpenAI,
Gemini and xAI quota messages it passes on. `TurnEndDetector` has a signature measured on
`mini` at 80 and 40 columns, after a turn and after an error turn, and `PromptReadyDetector`
reads the same status line and empty box before Pages types into the pane. The allow-all rule
leaves no permission prompt, so `InteractivePromptDetector` has no entry. The missing-entitlement rows have no
detector yet: those sessions end on the no-output check.

### 4.11 Security

- Free models are off, so code never goes to a provider the person did not choose.
- The credential is imported and its file deleted before the agent starts; the agent can still
  read OpenCode's database, as every runtime's agent can read its CLI's login.
- A container may only rotate the tokens of the stored credential (§4.4); it cannot replace the
  provider, the account or a key.
- GitLab's sign-in asks for scope `api`, full access to the person's GitLab account; the
  runtimes page says so.
- Whether a provider's terms allow its subscription to be used through OpenCode on a hosted
  service is for legal to assess.

### 4.12 Suspend and restore

OpenCode keeps its conversations in the SQLite database that also holds the credentials, so a
suspend never saves the database. It saves an export of the conversation instead:

- **Save.** `conversation_id_command` runs `/opt/aixle/opencode-conversation save` as the
  pane's user, root with `HOME=/home/opencode`, who owns OpenCode's files. It takes the newest conversation in `/workspace` (`opencode session list`),
  writes its `opencode session export` to `~/.aixle/opencode-conversation/<id>.json` and prints
  the id. `conversation_paths` is that directory, which `Sessions::Checkpoint` archives next.
  The save works while the TUI runs (measured on 2.4.6). The export holds the transcript and the
  totals, no credential.
- **Load.** `Sessions::Restore` puts the directory back. The launch script runs
  `opencode-conversation load` before OpenCode starts: `opencode session import` keeps the id,
  and the file is deleted. The launch command ends with `--session <id>`, which continues that
  conversation. `mini` replays the earlier turns into the terminal (`--replay`, on by default)
  and the next turn adds to them (measured on 2.5.1).
- **Usage.** An imported conversation brings the totals of the sessions before it into
  `session_v2`, and OpenCode adds the new calls to them. The load writes the exported totals to
  `~/.aixle/opencode-usage-baseline.json`, which cleanup collects with the usage file, and
  `collect_usage` subtracts them before comparing with the streamed calls (§4.9), so a
  conversation's earlier calls are recorded once, by the session that made them.

Only the newest conversation is carried, as for the other runtimes. A subagent's sessions are
not in the export.

## 5. Measured while building, and what is left

Measured: `mini`'s idle and running screens (§4.10), `instructions` and both skills
directories (§4.6), the OTLP content, its routing by `OTEL_RESOURCE_ATTRIBUTES` and its path
through the proxy (§4.9), that `opencode models` lists no variants (§4.8), and a conversation
saved, loaded into a fresh container and continued (§4.12).

Left open:

1. A login and a session end to end on a local stack, with the broker answering a live renewal.
2. A company's own gateway other than LiteLLM's key (§4.2), checked on a local LiteLLM in front
   of Ollama and not built:
   - **LiteLLM's SSO sign-in**: renews its token inside the container; whether the refresh
     broker can own that renewal is not checked.
   - **Well-known origin** (X2): the company serves `/.well-known/opencode` with its provider
     config and a login command. The command runs without a terminal, so it cannot ask for a
     key, but its stderr reaches the person: a device-style login (print a URL and a code,
     poll) works. The interactive provider list has no URL entry, so the login terminal would
     have to ask for the address and run `opencode auth login <url>`, and each session start
     would call `wellknown.add` for it.
3. Host mode on a runner machine. The image ships the session services (`base/host/`) like every
   runtime, and its `kit.manifest` carries the binary, but the wrappers the session and the login
   run (`/opt/aixle/opencode-*`) are not in the kit, so OpenCode is not checked in host mode.

## 6. Alternatives considered

- **Flow's own sign-in screens per provider** (a key form, Flow-side OAuth): ruled out by the
  rule in §0. OpenCode already has the flows, and Flow would have to keep up with every
  provider's changes.
- **Storing the SQLite database.** It also holds sessions and history, its schema is internal,
  and it is not portable between versions the way the export is.
- **`opencode serve` or ACP instead of a terminal interface.** The live terminal is how Flow shows
  a session and how a person steps in; `mini` keeps that the same as every other runtime.
- **The full TUI.** Built first and replaced by `mini`, whose output the session log keeps (§4.5).
- **Delivering credentials through environment variables.** Only some providers read one, and
  OAuth credentials have none.
