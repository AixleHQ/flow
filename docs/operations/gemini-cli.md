# Gemini CLI operations

## Decision

Aixle continues to use Gemini CLI for its `gemini_cli` runtime. The integration
authenticates with a company-scoped Google AI Studio API key through
`GEMINI_API_KEY` and selects `gemini-api-key` in `~/.gemini/settings.json`.
Google's June 2026 individual-account transition does not remove this supported
API-key path.

Antigravity CLI is therefore not a drop-in replacement for this runtime. Its
account authentication, executable, configuration directory, plugin model, and
telemetry contract differ. Supporting it should be a separate runtime and adapter
rather than changing the meaning of `gemini_cli` or silently migrating stored
credentials.

## Runtime contract

- Image package: `@google/gemini-cli`, pinned by `cli_version` in
  `config/agent_runtimes.json` (0.60.0). **Do not raise it past 0.60.x yet:** from 0.61.0
  `--yolo` no longer approves edits to build files (`package.json`, lockfiles,
  `Dockerfile`, `Makefile`, …) — the CLI opens a "Build File Modification" dialog that no
  one answers in a headless session (upstream #29250). From 0.63.0 (#29506) `--yolo` also
  asks "Untrusted Command Flags" before a shell command whose arguments appeared in
  earlier tool output, and every shell output counts as untrusted, local commands
  included: a `find` in the workspace followed by `cat` of a file it listed prompts.
  0.64.0 narrowed it (#29672) but kept the prompt, so nearly every session would stop
  there. Neither has a setting, flag or policy rule that turns it off: both override an
  allow decision, an admin policy's included (checked against 0.65.0 on 2026-10-26, live
  against a scripted model API; rechecked on 0.66.0 on 2026-11-04, on 0.70.0 on
  2026-11-20, on 0.71.1 and 0.72.0 on 2026-12-02, and on 0.74.1 and 0.75.0-preview.1 on
  2026-12-27). Upstream #29833 (in every release from 0.67.0) limits the second check to
  external output, but running a workspace script that an earlier `find` listed still
  prompts (upstream #30004, open), and MCP tool output and `gh`/`curl` output count as
  external, so a path a Flow tool returned would prompt too. The build-file dialog stays
  in every release. Upstream PR #30552, which would have skipped both checks under `--yolo` in a
  trusted folder, is closed. Its successor #30841 only stops local output from counting as
  untrusted and leaves the build-file dialog. Recheck when a stable release has a switch for
  both checks. The weekly canary keeps reporting the
  newer release; that is expected until then.
- Executable: `gemini`.
- Authentication: `GEMINI_API_KEY`; personal OAuth is not captured or injected.
- Configuration: `/home/gemini/.gemini/settings.json`.
- Context: `/home/gemini/.gemini/GEMINI.md`.
- Skills: `/home/gemini/.gemini/skills`.
- Folder trust: `/home/gemini/.gemini/trustedFolders.json`.
- MCP: `mcpServers` merged into the settings file; stdio and HTTP transports are supported.
- Invocation: `env -u NO_PROXY -u no_proxy gemini --yolo`, with an optional `--model`.
  Gemini CLI breaks every HTTP MCP server when `NO_PROXY` is set on Node 26 (below).
  Automatic sessions write
  the initial prompt to `/tmp/.aixle-prompt` in the container and pass it as a
  positional argument (`"$(cat /tmp/.aixle-prompt)"`), using the same CLI
  invocation without a launcher-side lifecycle callback.
- Hooks and extensions: provided by the upstream CLI; Aixle does not rewrite their config.
- Telemetry: local OTLP metrics/logs are correlated with `terminal_session_token`.

Gemini CLI 0.57.0 rejects `general.defaultApprovalMode: yolo`; the persisted
setting accepts only `default`, `auto_edit`, or `plan`. Aixle therefore omits it
and supplies YOLO approval only through the explicit `--yolo` invocation.

The authentication container preselects `gemini-api-key`. Google-login OAuth
credentials are intentionally unsupported by this integration. Reconnect any
credential created by an older image so the stored value is an AI Studio API key
rather than an OAuth access token.

## MCP and `NO_PROXY` on Node 26

The agent images run Node 26, whose built-in `fetch` is undici 8. Gemini CLI bundles undici 7
(7.24.5 in 0.60.0; the releases from 0.70.0 bundle 7.30.1, which works on Node 26). When
`NO_PROXY` or `no_proxy` is set, its `createUrlTransport` (`packages/core/src/tools/mcp-client.ts`) passes an `EnvHttpProxyAgent` from
that bundled undici as the `dispatcher` of Node's `fetch`. Node 26 returns such a response with its
status and no headers, so the MCP SDK fails `initialize` with `Streamable HTTP error: Unexpected
content type: null` and the server shows as Disconnected. The container always exports `NO_PROXY`
(`docker/base/logger/start-mitm.sh`), so from the Node 26 base image (#384, 2026-10-01) until this
was found, Gemini sessions had no Flow tools. It reproduces without Gemini: in `node:26-slim`
with `undici@7` installed, `fetch(url, { dispatcher: new Agent() })` returns the status and no
headers; in `node:24-slim` the headers are there.

The launcher unsets `NO_PROXY` for the CLI. Gemini then uses its global dispatcher, which Node 26
still accepts, and its traffic, MCP included, goes through the container's proxy. The proxy logs
only the Google hosts (`mitm_tracked_domains`) and nothing parses that log, so nothing reads MCP
traffic on the way. Node 24 (undici 7) has no such problem. If a later Node stops accepting the
global dispatcher too, run Gemini on Node 24 in its image.

## Verification

After building the image, run:

```sh
docker run --rm --entrypoint gemini aixle/gemini-cli:latest --version
docker run --rm --entrypoint gemini aixle/gemini-cli:latest --help
```

The version must match the `gemini_cli` pin in `config/agent_runtimes.json`; help must
list `--model`, `--yolo`, `mcp`, `skills`, and `hooks`. For an authenticated end-to-end
smoke test, inject a test API key and run headlessly without printing the key:

```sh
docker run --rm -e GEMINI_API_KEY --entrypoint gemini \
  aixle/gemini-cli:latest --yolo --output-format json -p \
  'Reply with exactly AIXLE_GEMINI_OK'
```

The command must exit zero and return `AIXLE_GEMINI_OK`. A 401/403 indicates an
invalid or unsupported key; an individual-account migration message indicates an
OAuth credential was used instead of the required API-key mode.

To check that Flow's tools connect, write a `~/.gemini/settings.json` whose
`mcpServers.aixle-tools.httpUrl` points at a reachable `/mcp` with a session key, set
`NO_PROXY=localhost,127.0.0.1,::1` as the container does, and run the session command
(`env -u NO_PROXY -u no_proxy gemini --yolo -p hi --debug`). The output must contain no
`MCP error`; the same run with plain `gemini` shows the failure described above. `gemini mcp
list` is no check: it only sends a ping.

## Upgrade and rollback

To upgrade, raise `cli_version` for `gemini_cli` in `config/agent_runtimes.json`,
build the image (`make build-agents`), run the adapter tests and
the image/E2E checks above, then publish the immutable image before updating the
deployment. Review upstream changes to settings, authentication, MCP, skills,
hooks, invocation flags, Node requirements, and OTLP event names on every upgrade.

To roll back, deploy the previous immutable Gemini image digest. If a source
rollback is needed, revert the version pin and settings migration together, rebuild,
and repeat the smoke test. Do not delete or transform stored company API keys, so
rollback requires no credential migration.
