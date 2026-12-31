# Base Agent Container Image

Base Docker image for AI coding agent containers. Provides ttyd and tmux (the web terminal's session), a VS Code server (browser IDE), MITM proxy (request logging), and auth-check service.

## Components

| Component | Port | Session Type | Purpose |
|-----------|------|-------------|---------|
| ttyd | 7681 | all | Websocket onto the tmux session for the session's owner (release binary; the page renders the terminal itself) |
| ttyd (read-only) | 7682 | all | The same session for everyone else, input refused |
| VS Code server | 8443 | agent_session | Browser IDE (file tree, editor, search) |
| Watcher / auth-check | 4040 | all | File tree and file reads; `/auth` for auth_setup |
| Image upload | 4041 | all | Images pasted into the owner's terminal, stored under `/tmp/aixle-uploads` |
| MITM proxy | 8888 | all | API request/response logging |

## Resource Limits

### IDE Memory Usage

Proportional set size of every IDE process, measured on arm64 with a small workspace:

| Scenario | Memory | Notes |
|----------|--------|-------|
| No browser connected | ~130 MB | Server process only |
| Editor open | ~400 MB | Server, extension host, file watcher and language servers |

### Recommended Container Memory Limits

| Use Case | Memory Limit | Rationale |
|----------|-------------|-----------|
| auth_setup | 256 MB | ttyd + auth-check only, no IDE |
| agent_session (minimum) | 512 MB | ttyd + IDE |
| agent_session (recommended) | 1024 MB | Headroom for agent CLI (Claude, Codex, etc.) |
| agent_session (heavy workload) | 2048 MB | Large repos, multiple agent tools running |

### inotify Watches

The IDE watches files with inotify, whose limit is the host's. Raise it on production Docker hosts:

```bash
# /etc/sysctl.d/99-vscode.conf
fs.inotify.max_user_watches=524288
```

Apply with `sysctl --system` or reboot.

### File Watcher Exclusions

The IDE is configured to exclude these patterns from file watching (via `files.watcherExclude` in Machine settings):

- `**/node_modules/**`
- `**/.git/objects/**`, `**/.git/subtree-cache/**`
- `**/venv/**`
- `**/__pycache__/**`
- `**/.claude/**`
- `**/tmp/**`, `**/cache/**`
- `**/.code-server/**`

Agent context files (CLAUDE.md, AGENTS.md, GEMINI.md) are hidden from the explorer via `files.exclude`.

## Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `SESSION_TYPE` | — | `auth_setup` or `agent_session` |
| `AGENT_NAME` | Agent | Display name in terminal |
| `TTYD_CMD` | bash | CLI command for terminal |
| `VSCODE_TOKEN` | — | Connection token for IDE auth |
| `ROUTE_TOKEN` | — | Traefik route token for URL paths |
| `WORKSPACE` | /workspace | Working directory |
| `REPO_URL` | — | Git repo to clone at start |
| `REPO_BRANCH` | — | Branch to clone |

## Browser IDE

The IDE is the VS Code server inside a [code-server](https://github.com/coder/code-server)
release, started directly (`/opt/code-server/bin/code-server-oss`) and not through the
`code-server` command. Only the server itself takes a connection token and a base path, which
the session's `/t/<route token>/ide` route and `ws_auth` rely on; the command has neither.

`ide/install.sh` unpacks the release and changes two things:

- Copilot's native agent and extension are removed (220 MB and 40 MB; AI features are off in
  `vscode-settings.json`).
- User settings go back to the browser's IndexedDB, where VS Code itself keeps them.
  code-server keeps them on the server's disk, and an open editor then misses a theme change.

`ide/probe.sh` starts the result during the image build and checks the token, the base path and
the default folder, because code-server does not document starting the server this way.

### Raising the version

1. Set `CODE_SERVER_VERSION` and both `CODE_SERVER_SHA256_*` in `docker/base/Dockerfile`. The
   checksums are the `digest` of the release's `linux-amd64` and `linux-arm64` tarballs:
   `gh api repos/coder/code-server/releases/tags/v<version>`.
2. Build the image. If `install.sh` says `userRoamingDataHome` has changed, update its
   replacement.
3. Open the IDE in a session and switch the app between light and dark: the open editor has to
   follow. The watcher's `/preload` and `/theme` pages write to VS Code's browser databases by
   name, and the theme names come from `extensions/theme-defaults`.

### Flags

`host/host-support.sh` starts it with:

```
--server-data-dir $HOME/.code-server
--host 0.0.0.0            # 127.0.0.1 in a host-mode session
--port 8443
--server-base-path /t/<route token>/ide
--connection-token $VSCODE_TOKEN
--default-folder /workspace
--disable-workspace-trust
--disable-update-check
--disable-telemetry
```

`--disable-telemetry` is needed next to `telemetry.telemetryLevel: off` in
`vscode-settings.json`: the server does not take that setting from the Machine settings, and
code-server's build sends usage events to `v1.telemetry.coder.com`.

`/opt/code-server/bin/code-server-oss --help` lists the rest.

The app opens it with `?folder=/workspace`, and has to: without it this build opens the default
folder under a placeholder host, and the file tree misses what is written on disk.

### Settings

`vscode-settings.json` is written to the Machine settings, without the theme, and the watcher's
`/preload` page puts it, with the theme of the app, into the browser's user settings. Panel
visibility (Outline, Timeline) is kept in the browser's IndexedDB, not on the server.

## Building

```bash
docker build -t aixle/agent-base-core:latest -f docker/base/Dockerfile docker/base
```
