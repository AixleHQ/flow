# Antigravity CLI integration

Aixle runs Antigravity CLI as a separate runtime (`antigravity_cli`); it does not replace Gemini CLI.

The runtime image pins `agy` (1.6.4, `cli_version` in `config/agent_runtimes.json`) and
verifies Google's published SHA-256 checksum during the build.

## Authentication

Aixle connects Antigravity the same way as every other CLI: from Profile or Onboarding, "Connect"/"Authenticate" opens the standard auth-terminal session (`AgentAuthTerminal`), which launches the real `agy` binary directly — no bespoke form or script.

`agy`'s welcome prompt offers "Continue with Google" or "Use enterprise SSO", and no option to type in a raw API key. Google's redirect page (`https://antigravity.google/oauth-callback`) shows an authorization code that the user pastes into the terminal, so the container never has to receive anything back. After the code comes "Select plan": the account's own plan, or "Other plan options" for a Gemini Enterprise license or the Gemini platform API on the user's Google Cloud project. Enterprise SSO (Workforce Identity Federation) has not been checked with Flow.

With no D-Bus session bus in a container, `agy` keeps the login in a file instead of the OS keyring, so Flow captures it and moves it between containers like every other runtime's. There are two logins, each with its own Google OAuth client and files under `~/.gemini/antigravity-cli/`; a token is only good with the client that issued it.

| | Unified login: every sign-in since 1.6 | Older login: made before 1.6 |
|---|---|---|
| Token file | `antigravity-oauth-token-unified`, and the empty file `antigravity-oauth-token-unified-session` beside it | `antigravity-oauth-token` |
| Shape | `{"token":{"access_token","refresh_token","token_type","expiry"},"auth_method":"consumer","unified":true}`, and `tier_display_name` on a paid plan or `project_id` and `region` on a Google Cloud project (`"auth_method":"gcp"`) | `{"token":{…},"auth_method":"consumer"}` |
| Server-side refresh | `ANTIGRAVITY_UNIFIED_OAUTH_CLIENT_ID` / `_SECRET` | `ANTIGRAVITY_OAUTH_CLIENT_ID` / `_SECRET` |

- `agy` signs in from the unified file only when the JSON has `"unified": true` and the empty `-session` file is there. A Google Cloud login also needs its `project_id`; without any of these it opens the login screen.
- `agy` writes the unified file once a plan is chosen, not when the code is accepted, so Flow cannot take a half-finished sign-in for a complete one.
- Logins made before 1.6 keep working: `agy` reads the older file when there is no unified one, and Flow writes each stored login back to the file it came from. Signing in again replaces the older login with a unified one.
- `agy` also writes the account's email and domain (`id_token_email`, `id_token_hd`) to the file. Flow does not store them; `agy` adds them back.
- The refresh request is the same for both logins, and neither rotates the refresh token. While the platform has no client for a login, `agy` in the container renews the token itself.
- The model catalogue (`fetchAvailableModels`) needs the header `X-Aicode-Account-Track: consumer` for a unified token. Without it Google lists models the account cannot run and leaves out the ones it can.

`AgentAuthStrategy#before_cleanup` captures the token file into the encrypted `AgentCredential`, and `Agents::AntigravityCliAdapter#credential_files` writes it back before `agy` starts. Checked on 1.6.4 with a real Google Workspace account on the free plan, both logins: sign-in, a session started from the files Flow writes, chat mode, and the refresh by `agy` and by a server-side request. The Google Cloud project login was checked against a stand-in for Google's servers only.

## Runtime contract

- Interactive sessions run `agy --dangerously-skip-permissions` inside the existing container sandbox.
- Automatic sessions run the TUI too: `agy --dangerously-skip-permissions -i "<prompt>"` (the `-i` comes from `#prompt_argument`, so nothing appended to the command can come between the flag and the prompt) submits the step's prompt and stays at the prompt afterwards, so the session ends through `finish_session` (agy loads MCP tools on demand, so `mcp_config.json` marks that tool `eager` and the server lists it with `_meta` `antigravity/alwaysLoad`), a turn end is reminded (`TurnEndDetector`: the footer starts with `? for shortcuts` at rest and `esc to cancel` while a turn runs) and the live terminal shows the conversation. A turn that left a command running in the background is not a turn end: agy resumes it when the command ends.
- The effort is part of the model id (`gemini-3.8-flash-high`); `--effort` only applies to a model group, which the model list never offers, so Flow passes none (task #324). In the TUI agy does not stop on a model it does not know, or on `--effort` with a model id: it runs the account's default model and writes the reason only to its own log (`model_config_manager.go … Failed to resolve model flag`). A chosen model is therefore looked up in the account's live catalogue when the session is created (`SessionService#preflight_model!`, for every adapter whose `runs_default_model_for_unknown?` is true), and a model the account does not offer fails the step before any container starts, saying `Antigravity CLI does not offer the model … on this account (it offers …)`. A catalogue that did not answer stops nothing. Print mode refused the same launches with exit 1. Measured on 1.5.13, 2026-11-21.
- MCP servers use `~/.gemini/config/mcp_config.json` and the documented `serverUrl` schema.
- Antigravity imports Gemini-compatible `GEMINI.md` and skills, so Aixle writes those established paths.
- Telemetry follows the user's Google account, not this image. Since 1.1.28 `agy` syncs it from the account's server-side setting and ignores `settings.json`'s `enableTelemetry` (it drops the key when it rewrites the file); no setting, environment variable or flag overrides it up to 1.5.13 (checked 2026-11-20; `--disable-telemetry` exists only on `agy acp`, and the main CLI rejects it). The user sets it in `/config`, or on the "Terms of Service & Data Use" onboarding step, whose box came pre-ticked up to 1.5.22 and starts empty in 1.6; the auth terminal leaves that step to the user. Even 1.1.27 lost the image's `enableTelemetry: false` once a user passed that step with the box ticked. Antigravity does not expose an OTLP export contract; token counts come from its transcript (below).
- Token usage is read at cleanup from each conversation's transcript, `~/.gemini/antigravity-cli/brain/<conversation id>/.system_generated/logs/transcript.jsonl`, which agy writes in the TUI and in print mode alike and Flow stores as `<conversation id>.transcript.jsonl`. Every model call is a `PLANNER_RESPONSE` line with that call's `model`, `input_tokens` (without cache reads), `cache_read_tokens` and `output_tokens` (with thinking); their sums equal print mode's `result.usage`. Thinking tokens on their own are only in `conversations/<id>.db` (protobuf), which Flow does not read. Each bucket is priced on its own: input does not contain the cache reads.
- Every session container is a fresh install, so agy would open each interactive session with its first-run onboarding (colour scheme, terms, then "Do you trust the contents of this project?"). Session containers get the file agy writes when onboarding finishes (`~/.gemini/antigravity-cli/cache/onboarding.json`; not for a Google Cloud project login made before 1.6, whose onboarding was never observed) and `/workspace` in `trustedWorkspaces`, so the session opens at the prompt. The auth terminal is not seeded with the onboarding file.
- The CLI updates itself. Run as root, the image's user, it replaces `/usr/local/bin/agy` with the vendor's newest release a second after it starts, so the session would run whatever shipped that day instead of the pin. `AGY_CLI_DISABLE_AUTO_UPDATE=true` in every container's environment (`Agents::AntigravityCliAdapter#default_env_vars`) stops it.

Build from the `docker/` directory:

```sh
docker build -f antigravity-cli/Dockerfile -t aixle/antigravity-cli:latest .
```

The image downloads the pinned `agy` release and verifies Google's published SHA-256 checksum during each build. Record the emitted `agy --version` value with the published image digest for rollback traceability.
