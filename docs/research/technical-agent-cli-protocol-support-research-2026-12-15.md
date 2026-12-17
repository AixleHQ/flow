# Agent CLIs over a protocol: which of the nine runtimes Flow could drive without its TUI

**Date:** 2026-12-15
**Status:** research — nothing decided, nothing built
**Scope:** whether a session read as a chat could drive its agent over a structured protocol (chiefly
ACP, the [Agent Client Protocol](https://agentclientprotocol.com)) instead of the terminal UI, and
what each of the nine runtimes Flow runs supports today

---

## 1. Why look

A session read as a chat today (`Sessions::Chat::Reader`, `Sessions::ChatInput`) works the way a
person at the terminal would, and that is where it breaks:

- **It reads the CLI's private transcript file.** The format is the vendor's internal one and
  changes between releases: Antigravity, Grok and Cursor each needed parser fixes on real
  transcripts.
- **It types into the tmux pane.** A message is keystrokes, so it may only go in while the box is
  empty and no dialog is drawn.
- **It guesses from the screen whether the agent is free.** `PromptReadyDetector` and
  `TurnEndDetector` hold one screen signature per CLI and version. Kiro V3's start
  (`Initializing · type to queue a message`) was read as a running turn until a signature was
  added for it.
- **The CLI's own commands never reach the transcript.** `/model` or `/compact` sent from the chat
  is answered in the terminal only; Flow now keeps the ones the chat sends
  (`TerminalSession#chat_commands`) so the chat can at least show that they were sent.

A protocol replaces all four with requests and typed events.

## 2. What ACP offers

ACP is JSON-RPC 2.0 over the agent's stdio (some CLIs also serve it over a port). The parts that
matter here:

| Need | ACP |
| --- | --- |
| Send a message | `session/prompt` — a request, not keystrokes; no screen to read first |
| See the answer and the work | `session/update` notifications: message and thought chunks, tool calls with their status and diffs, plans |
| Stop | `session/cancel` |
| Questions the agent asks | `session/request_permission`, answered by the client (allow once / always / reject) |
| Commands | `available_commands_update`: the agent lists the commands it takes; the client sends them as prompt text |
| Model, effort, mode | `session/set_config_option` (`configOptions`), `session/set_mode` |
| MCP servers | `mcpServers` in `session/new` and `session/load` |
| Usage | token counts on the prompt result, `usage_update` (newer, not everywhere) |
| Resume | `session/load` replays an earlier session's history |

What ACP does not carry: the CLI's terminal-only commands (pickers and settings such as `/model`,
`/config`, `/theme`, `/login`, `/resume`). Model, effort and mode move to config options the client
shows as its own controls; the rest has no ACP counterpart.

## 3. Support by runtime

Our pins are from `docs/architecture/agent-runtime-registry.md`. "Adapter" means a separate program
that speaks ACP on one side and drives the CLI on the other.

| Runtime (our pin) | ACP | Other programmatic surfaces | Resume | Cancel | Permissions | Commands over the protocol | Model / mode | MCP servers from the client | Usage | Login |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **Claude Code** (2.1.334) | Adapter only: `@agentclientprotocol/claude-agent-acp`, on the Agent SDK; runs our `claude` via `CLAUDE_CODE_EXECUTABLE` (needs ≥ 2.1.328) | `claude -p` with `stream-json` in and out; Agent SDK | `session/load`; list, resume and fork in ACP v2 (preview) | Yes | Yes | Claude Code's list minus terminal-only ones, plus `/mcp`, `/plugin`; custom commands and skills work; `/clear` refused | Config options: model, effort, fast, permission mode | Yes | Per-model tokens on the prompt result; `usage_update` | The CLI's own credentials |
| **Codex** (0.173.0) | Adapter only: `@agentclientprotocol/codex-acp`, on `codex app-server`; ships Codex ^0.177.4, `CODEX_PATH` points it at ours (0.173 untested) | `codex app-server` (OpenAI's own JSON-RPC protocol); Codex SDK | `session/load`, fork; app-server `thread/resume`, `thread/fork` | Yes (`turn/interrupt`) | Yes | `/status /mcp /skills /goal /review /compact /logout` and skills; no `/model`, `/login` | Model, effort, approval, sandbox | Yes | Token usage events; app-server `thread/tokenUsage/updated`, rate limits | `auth.json` (ChatGPT sign-in) |
| **Gemini CLI** (0.60.0) | Native: `gemini --acp` (`--experimental-acp` is a deprecated alias) | `-p` with `json` / `stream-json` | `session/load`; no list or close at 0.60 | Yes | Yes | `/memory /extensions /init /restore /about /help` only; custom TOML commands and skills not listed | Modes Default, Auto Edit, YOLO, Plan; `unstable_setSessionModel` | Yes (`session/new`, `session/load`) | Per-model tokens in `_meta.quota`; `usage_update` only from 0.64.0 | The same Google login |
| **Antigravity CLI** (1.5.22) | Native: `agy acp`, since 1.5.0 | `agy -p` with `json` / `stream-json` | load, resume, list; fork from 1.5.23 | Yes | Yes | CLI commands and skills listed; `/usage` from 1.5.31 | Config options `model`, `thought_level`, `mode` (default, accept-edits, auto, plan) | Yes (fixed in 1.5.9) | Combined token usage per turn (1.5.15); the field is not documented | The cached `agy` login |
| **Cursor CLI** (2026.12.02) | Native: `agent acp` | `agent -p` with `json` / `stream-json`; `@cursor/sdk` (beta) | `session/load` documented, bugs reported | Yes | Yes | `available_commands_update` sent; `/compact` not exposed | Modes agent, plan, ask; model through config options reported broken, `--model` at launch works | Reported broken for `session/new` servers; `.cursor/mcp.json` works | **None over ACP** (`-p` JSON does report it) | `agent login` credentials or `CURSOR_API_KEY` |
| **Kiro CLI** (3.8.1) | Native: `kiro-cli acp` (V3 engine by default) | `chat --no-interactive --output-format stream-json` | `session/load` (replays), list, fork | Yes | Yes (`_meta.kiro.consent`) | `available_commands_update` exists, but most V3 built-ins moved to the client or to `_kiro/*` methods | Model and effort via config options (V3 has no `set_model`); modes are agents (`session/set_mode`) | Yes, on new and load; not kept, the client resends them | `session_info_update` (context usage, turn completion), `_kiro/account/getUsage` | The CLI login |
| **Copilot CLI** (1.0.119) | Native: `copilot --acp`, **public preview** | Copilot SDK; `--headless --port`; `--ui-server` (TUI plus SDK server) | `session/load`; ACP sessions show in the TUI's history | Stops the current turn | Yes; allow-all / autopilot as config options | Built-ins (`/compact`, `/context`, `/usage`, `/plan`, `/review` …) and skills; `/diff`, `/resume`, `/settings`, `/login` not | Config options `model`, `reasoning_effort`, `agent`; modes agent / plan / autopilot | stdio, HTTP, SSE | Usage on the prompt result, `usage_update`; **no OpenTelemetry in `--acp`**, which Flow's Copilot usage comes from | `copilot login` or `COPILOT_GITHUB_TOKEN` (`docker/copilot-cli/aixle-copilot-models.mjs` already runs `--acp` this way) |
| **Grok Build** (1.0.98) | Native: `grok agent stdio`; also `agent serve` (WebSocket) | `-p` with `json` / streaming JSON | `session/load`, list; one store for TUI, headless and ACP | In the code, not documented | Yes | Agent-side built-ins (`compact`, `context`, `goal`, `loop` …), skills; `/theme`, `/resume`, `/model` not | Config options `model`, `reasoning_effort`; `session/set_mode` in the code | In the code, not documented | Not confirmed on the agent side | `~/.grok/auth.json` |
| **OpenCode** (2.5.1) | Native: `opencode acp` | `opencode serve` (experimental HTTP API); `run --format json`; SDK | `session/load` (replays), resume, fork, list | Yes, plus steering | Once / always / reject, with a diff | Custom commands, `compact`, skills | Config options `model`, `effort`, `mode` | stdio and HTTP (no SSE, no MCP OAuth) | Usage on the prompt result, `usage_update` with cost | `opencode auth login` credentials |

## 4. Notes per runtime

- **Claude Code.** No native ACP; the request for one ([anthropics/claude-code#6686](https://github.com/anthropics/claude-code/issues/6686)) was closed as not planned. The adapter is maintained by the ACP organisation, with Zed and JetBrains engineers as its main contributors, not by Anthropic ([repo](https://github.com/agentclientprotocol/claude-agent-acp)). In `-p` mode skills and custom commands work; `/login` does not ([headless docs](https://code.claude.com/docs/en/headless.md)).
- **Codex.** No native ACP. Zed's Rust adapter was archived in favour of the TypeScript one on app-server ([agentclientprotocol/codex-acp](https://github.com/agentclientprotocol/codex-acp)). App-server is what OpenAI's own IDE extension uses; parts of it sit behind `experimentalApi` ([app-server docs](https://learn.chatgpt.com/docs/app-server)).
- **Gemini CLI.** [ACP docs](https://geminicli.com/docs/cli/acp-mode/); the docs place MCP servers in `initialize`, the 0.60.0 source reads them from `session/new` and `session/load`. Plan exists only as a mode.
- **Antigravity CLI.** [ACP guide](https://antigravity.google/docs/ide/extensions/acp/); [release notes](https://github.com/google-antigravity/antigravity-cli/releases) — 1.5.15 fixed load replay and cancel. `--disable-telemetry` exists only on `agy acp` (`docs/operations/antigravity-cli.md`).
- **Cursor CLI.** Cursor's docs and changelog now redirect to Grok Build pages, after a reported rebrand of Cursor's CLI as Grok Build; not verified here, and `agent` is said to keep working. Its ACP adds blocking `cursor/ask_question` and `cursor/create_plan`. The gaps in the table come from [forum reports](https://forum.cursor.com/tag/acp/375), not from Cursor's docs.
- **Kiro CLI.** V2 and V3 are different protocols on the wire: V3 dropped `_kiro.dev/*` and `session/set_model`, and refuses `--agent`, `--model`, `--effort` and `--trust-*` on `acp`. Clients are told to read `agentCapabilities._meta.kiro.extensionMethods` rather than infer support from the version ([ACP](https://kiro.dev/docs/cli/acp/), [V3 migration](https://kiro.dev/docs/cli/v3/acp-migration/)). Its interactive chat uses ACP internally. `--workspace-trust` needs 3.9.0.
- **Copilot CLI.** [ACP server reference](https://docs.github.com/en/copilot/reference/acp-server): public preview; tool filters and effort are fixed at launch. Open issues that bear on Flow: no OpenTelemetry under `--acp` (github/copilot-cli#5376), credits and cost over ACP (#4233, #4363). `--ui-server` — a TUI that SDK clients attach to — could keep a terminal and a protocol on one session; it is barely documented.
- **Grok Build.** ACP guide in [xai-org/grok-build](https://github.com/xai-org/grok-build) (`docs/user-guide/15-agent-mode.md`); that repo is a snapshot without issues, so the "in the code" cells are from it, not from 1.0.98. `updates.jsonl`, which `Sessions::Chat::GrokTranscript` reads, is the ACP `session/update` stream the agent sends its own TUI.
- **OpenCode.** [ACP docs](https://opencode.ai/v2/docs/cli/acp/): `opencode acp` does not join the shared background service, so an ACP client and the terminal cannot share one live session. The background service's HTTP API is labelled experimental.

## 5. Gaps that matter for Flow

1. **Usage.** Flow bills worker time and reports tokens per session. Over ACP, Cursor reports no
   usage, Copilot loses the OpenTelemetry stream Flow reads today, Antigravity's field is
   undocumented, Gemini needs 0.64+ for `usage_update`, and Grok's is unconfirmed.
2. **Pins.** Several capabilities need newer CLIs than we run: Gemini 0.64 (usage), Antigravity
   1.5.23 (fork) and 1.5.31 (`/usage`), Kiro 3.9 (`--workspace-trust`), and the Codex adapter
   expects 0.177.4.
3. **Who maintains it.** Claude Code and Codex only speak ACP through adapters that their vendors
   do not maintain; ACP v2 is not frozen.
4. **One session, one surface.** Over ACP a session has no terminal. Only Copilot's `--ui-server`
   and Grok's `--leader` hint at a TUI and a protocol client sharing one live session, both
   unverified.
5. **Commands.** Commands work where the agent lists them and answer into the chat; the
   terminal-only ones do not exist, and Flow would show model, effort and mode as its own controls.
6. **Terms.** Each vendor words the use of a subscription from a hosted or third-party client
   differently. For legal to assess, per runtime, before any of this ships.

## 6. What a chat-mode session would need (not a design)

- A bridge in the container that runs the CLI's ACP server and relays its stdio to Flow (the
  runner relay or the session's existing websocket), with the events stored as the session's log.
- The chat reading those events instead of transcript files; the composer sending
  `session/prompt`; Stop sending `session/cancel`; permission requests shown as questions in the
  chat.
- Model, effort and mode as controls fed by `configOptions`; the command list from
  `available_commands_update` as the composer's autocomplete.
- Usage from the protocol where it is reported, and a fallback where it is not.
- Restore through `session/load`, page and review delivery through `session/prompt`, sign-in
  renewal without a terminal.
- The view picked at launch: a chat session runs over the protocol, a terminal session stays as
  it is today.

Runtimes to try first, on what the table shows: OpenCode and Kiro (native, documented, usage
reported), then Copilot (native, but preview and the OpenTelemetry gap) and Antigravity. Claude
Code and Codex depend on third-party adapters.

## 7. Before deciding

- A live probe per candidate in our own images, at our pins: start the ACP server, open a session
  with Flow's MCP servers, prompt, cancel, answer a permission request, list commands, switch model,
  load the session in a new container, and read the usage it reports.
- The legal review in §5.6.
