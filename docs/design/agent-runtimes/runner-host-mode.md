# The `host` execution mode on Coder

**Status:** proposed, round 2 (task #324, "Runners 20a"). Round 1 (PR #1015) was decided by Alex on 2026-12-06, challenged, and the challenge was decided on 2026-12-07 (Alex's decision, 2026-12-07). This text follows those decisions. Written against `origin/develop` after rows 17 to 18, 28 and #289 (a runner per workflow step) and PR #1006 (the cloud-role helpers written into `/workspace/.aixle/bin`).
**Row 20f built 2026-12-11 (task #338):** the keys, the immutability refusal (in `Management.save`, the shared save path), the `external_runners_host` flag, `Runners::Infrastructure::Gateway::HostMode`, the `RunnerRuntime` branch (`host.start`, `host.stop`) and the host runner's loopback callback. `Runners::Infrastructure::Gateway::HostMode.ports` is the tunnel's five, the proxy's and `mitm_port` (the block's sixth port).
**Row 20g built 2026-12-14 (task #346):** the form, the runner page and the guide. The form (`RunnerFormModal`) shows `execution_mode` for a `coder` runner only with `external_runners_host` on (a radio at creation; read-only with the line "switching needs a new runner" when editing, also for a host runner with the flag off) and `host.agent_sudo` in host mode only. In host mode the `container.*` options are hidden except `container.image_override`, and choosing host drops any other container option already entered. The 20f keys did render in the generic `ConfigSchema` form without the flag; `SchemaFields` now hides `execution_mode` and `host` and the form draws them. The lines of §3.9 and §4.1 sit under the reuse policy, without steering to `fresh`. The runner page shows the mode and `host.agent_sudo`. The guide (`docs/user-guide/runners.md`, its portal mirror) has a "Host mode" section in the Coder part, with its claims checked in both copies by `test/docs/runners_guide_test.rb`.
**Parent:** [`DESIGN.md`](DESIGN.md) §6.8 (rewritten by this task), §2.7, §7.1, §7.2, §15 row 20 (cut into 20b to 20h by this task), §16 (P2).
**Scope:** design and split. No application code, no runner (Go) code, no schema change. `manual`, Kubernetes (row 19) and the relay rows 24 to 27 are out.

## 1. Overview

On a `coder` runner with `config.execution_mode: host`, the **agent CLI runs on the workspace's machine** and not in the session container. The agent works on a full development machine: it uses the toolchain the template installed, and it can run `docker compose up` as a developer would. Container mode stays the default.

**Everything else stays in a container.** One *support container*, started from the stock agent image with the host's namespaces, holds ttyd, tmux, the watcher, openvscode-server and the mitm stack. Only the managed CLI and the smallest shim it needs come onto the machine.

Decisions already taken (Alex's decisions: `DESIGN.md` §6.8, 2026-11-06; 2026-12-06; 2026-12-07):

- `coder` only, one session per workspace. `host` is not planned for `manual`. The workspace is the unit of isolation: no per-session OS user, no airtight scrub of §7.2.
- `execution_mode` is a key of the runner's `config` (§2.7), **set when the runner is created and never changed**. To switch, an administrator creates a new runner.
- The runner runs as root; the agent gets Docker; `reset` is offered; the callback proxy is the runner's loopback listener; only `host.cli_source: managed` exists now; `external_runners_host` hides only the UI; 20b and 20h run on our v3 staging template; the pin is raised once, after 20e; isolation risks are stated with no steering to `fresh`; several sessions per machine are deferred.

The document covers how each part works on a Coder workspace (§3), how the mode fits what was built after the old text (§4), where the second path forks (§5), the data model (§6), the tests (§7) and the split (§8).

### What the old text got wrong for Coder

1. **Almost nothing of the session path needs a second implementation on the platform.** The session ops (`exec`, `write_file`, `read_file`, `batch`, `status`, `logs`) are runner ops (§6.4); Rails only enqueues them. The fork is in the runner's handlers.
2. **The tunnel already has the right dial.** With `network: host` the runner dials `127.0.0.1:<port>` with ports the platform assigns (`runner-relay.md` §3.3, `Runners::Tunnel.ports`). The support container runs with host networking, so the same dial serves it.
3. **The runner is a system service on a Coder workspace** (`runner-coder.md` §8.3: root or passwordless sudo is a precondition). An unprivileged service user that cannot create OS users, the old text's concern, does not apply.

## 2. Approach

**Chosen: one runtime and one protocol on the platform. The runner of a host-mode runner has a second backend for the session ops, and a `host.start` / `host.stop` pair beside `container.start` / `container.stop`. `host.start` starts the support container and then the CLI.**

| Alternative | Rejected because |
| --- | --- |
| A `HostRuntime < BaseRuntime` that runs commands over `SshRunner` or the Coder agent | Reintroduces exec over the Coder API, with no journal and no protection from a dropped connection (§1.2 reason 2). The runner is already on the machine |
| Extract ttyd, tmux, the watcher and openvscode-server onto the host as a kit (round 1) | Debian binaries may not run on the template; host service supervision; a transient scope per session; a kit cache with garbage collection. Replaced by the support container (Challenge proposal 1, accepted) |
| Reimplement `entrypoint.sh` in Go | A second copy of the service start that drifts from the image's |
| A per-session OS user | Alex's decision: the workspace is the unit of isolation |
| `execution_mode` changeable on a runner, frozen on `terminal_sessions` | A second persisted mode, a migration, a mode on the cleaning ops and a retirement hook. Replaced by an immutable mode (Challenge proposal 2, accepted) |
| `mitmdump` on the host | The dropped `native` mode. It stays in the support container |

## 3. How each part works on a Coder workspace

### 3.1 `config.execution_mode`, `host.agent_sudo`, and the keys not declared

| Key | Type | Default | Applies to |
| --- | --- | --- | --- |
| `execution_mode` | `container` \| `host` | `container` | `coder` only. `manual` and `kubernetes` refuse it with "applies to `coder`". Today the `later` rows of §2.7 name `manual`; row 20f narrows them |
| `host.agent_sudo` | boolean | `false` | `coder`, only meaningful with `execution_mode: host` |

- **Immutable.** `Runners::Core::Management.update` refuses a payload that changes `execution_mode` (`execution_mode_locked`), one comparison against the stored config, with no new schema mechanism. The runner's install also carries the mode (§3.7), so a runner and its machines cannot disagree. Consequence: no mode on `terminal_sessions`, no mode on `env.scrub` / `env.reset`, no retirement on a mode change, no mixed-mode recovery. A runner created before row 20f has no key and is a container runner for good.
- **`host.cli_source` is not declared** until `template` is built (it is Deferred, §12). Host mode is `managed`.
- **`container.*` keys on a host runner are accepted and ignored.** There is no `applies_when` rule. The form hides them in host mode (row 20g). `container.image_override` still applies: it names the image of the support container and the CLI's source (§3.2).
- **`host.agent_sudo`.** When on, `host.start` installs `/etc/sudoers.d/aixle-agent` (`aixle-agent ALL=(ALL) NOPASSWD:ALL`, mode 0440, checked with `visudo -cf` before it is moved into place); when off, `host.start` removes it. It fails `agent_sudo_unavailable` if `sudo` is not installed. **Changes made through sudo are not cleaned by a scrub or a reset, only by `fresh`**, and the guide says so.
- **Flag.** `external_runners_host`, declared in 20f like `external_runners_kubernetes` (§12.1): `default: false`. It hides only the UI, the host option of the runner form. Nothing else is gated by it.

### 3.2 The CLI on the machine: the managed kit

**The kit is the CLI directory of the session's runtime, copied from the stock image, plus the smallest shim.** Nothing else of the image is copied: the services run in the support container (§3.5).

| On the machine | Source |
| --- | --- |
| The CLI directory of the runtime (what the Dockerfile installs under the agent's home or `/usr/local`) | The image named by `container.image_override`, else the runner default. The version is the registry's `cli_version` pin (`config/agent_runtimes.json`), checked against `/etc/aixle-cli-version` of the image: a difference is logged and shown on the session, not refused |
| `/opt/aixle/host-bin/`: the shim: `host-shell` (§3.5), a `tmux` wrapper (§3.5) and `http2-logger.js` for `NODE_OPTIONS` (§3.4) | The image, same copy |

Location: `/opt/aixle/kits/<image-digest-12>/` (root-owned, read-only to the agent by mode; the agent is root-equivalent anyway, §3.9). A missing directory is built into a temporary name and renamed into place. A second session on the same digest costs nothing. **Kit garbage collection is Deferred** (§12): old digests stay until the disk matters.

**How it gets there is prototype 20b's first question.** Two candidates, both from the task text and the Challenge: (a) the support container's own script copies the directory to the host through its `/host` mount, with no `docker create`; (b) the runner runs `docker create` + `docker cp` of a fixed path list (`kit.json`) and `docker rm`. Row 20b measures both on the staging template and picks one. The design is written for (a), because the support container exists anyway, and keeps the host-side logic out of the runner.

**Which pieces run on the host is 20b's second question.** A CLI directory that is a Node bundle or a static binary travels. One that needs libraries the template lacks is 20b's finding and is decided there, piece by piece (§8).

**HOME.** The session payload carries the runtime's `HOME` (`/home/claude`, `/home/codex`, …) and the host backend uses it as the agent's `HOME`, so the adapters' paths do not change (22 call sites of `"#{home_dir}/…"` with `uid: container_uid`). 20b checks, per managed CLI, that it takes its home from `HOME` and not from passwd (the user's passwd home is not that path).

`template` as a source is not built (Deferred).

### 3.3 The agent's OS user

**One user, `aixle-agent`, uid 1001** (`Agents::BaseAdapter#container_uid`), gid 1001, in the `docker` group, shell `bash`. It is created at install (§3.7). No per-runtime users, no user generator from the registry.

- `write_file` / `read_file` carry `uid`/`gid` in the container's numbering. The host backend maps: the session's agent uid is `aixle-agent`, `0` is root, anything else is refused (`forbidden_owner`).
- The runtime's home directory (`HOME` from the payload) is created by `host.start` owned by 1001 when it is absent, and refused (`home_taken`) when it exists and is owned by another user.
- The agent does not see tools installed under the workspace user's home (`~/.nvm`, `~/.cargo`). It sees the system-wide ones and what its login shell reaches (`bash -l`: `/etc/profile.d`, so a template's system `nvm`, `pyenv` or `JAVA_HOME` arrives). A `host.user` key for the other case is Deferred.

### 3.4 MITM: the CA, the container and the three stores

**`mitmdump` generates its own CA**, in a mounted root-only directory, `/var/lib/aixle-runner/host/<key>/mitm/` (0700) mounted at the container's `~/.mitmproxy`. There is no CA generator in Go. The support container runs `mitmdump` as it does in the image (`start-mitm.sh`'s daemon half), with `--listen-host 127.0.0.1 --listen-port <mitm port>`. Host networking is needed because `refresh_broker.py` calls the callback proxy at `127.0.0.1:<proxy port>` (`CREDENTIAL_REFRESH_URL`), which must be the machine's loopback.

**The runner waits for `mitmproxy-ca-cert.pem` (the public certificate) and installs trust in the agent user's own stores.** The system store is never appended to: it is the machine's, and `apt` or `dnf` trusting an interception CA would outlive the session.

| Store | Host |
| --- | --- |
| Node: `NODE_EXTRA_CA_CERTS` | The certificate copied to `<HOME>/.mitmproxy/mitmproxy-ca-cert.pem` |
| OpenSSL, curl, git, Python | `<system bundle> + <CA>` written to `<HOME>/.mitmproxy/combined-ca-bundle.pem`, then `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE`, `GIT_SSL_CAINFO`. The system bundle is the first that exists of `/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/tls/certs/ca-bundle.crt` |
| NSS (Chromium, Playwright) | `nss-trust-mitm-ca.sh` into `<HOME>/.pki/nssdb` when `certutil` exists; otherwise skipped with a line in the start log |

`HTTP_PROXY`, `HTTPS_PROXY` (`http://127.0.0.1:<mitm port>`), `NO_PROXY` and `NODE_OPTIONS=--require /opt/aixle/kits/<digest>/host-bin/http2-logger.js` go into the session's environment file (§3.5). The variable list is shared with `start-mitm.sh` by splitting out `mitm-env.sh`, which both source (20e).

**Ports.** The platform assigns them as for `network: host` (`Runners::Tunnel.ports`): `Runners::Infrastructure::Gateway::HostMode.ports(session)` adds the mitm port to the tunnel's five and the proxy's one, and the runner checks that all are free (`ports_in_use`).

### 3.5 `host.start`: the support container, then the CLI

`host.start` replaces `container.start`. It does, in order, and returns when the last is ready:

1. Preflight of the session's needs: the agent user, `/workspace`, the ports, the image.
2. Pull the image (as `container.start` does), place the kit (§3.2), write the environment file, install or remove the sudoers drop-in (§3.1).
3. Start the **support container**: `docker run -d` of the stock image with `--network host`, `--pid host`, the host's root mounted at `/host`, the CA directory, the session's labels (`aixle.com/environment`, `aixle.com/session`, `aixle.com/role=host-support`) and the capabilities `nsenter` needs (20b fixes the minimum; `--privileged` is the fallback). Its command is the image's own script, `/opt/aixle/host-support.sh`, which holds the part of `docker/base/entrypoint.sh` from "Start MITM proxy" to "Container ready", moved into a script that `entrypoint.sh` also calls. What differs is parameterised, not forked. **Every service listens on `127.0.0.1`** (ttyd `-i 127.0.0.1`, openvscode-server `--host 127.0.0.1`, and a `WATCHER_HOST` the watcher gains): with host networking an all-interface bind would hand a writable terminal (`ttyd -W`, no password) to the workspace's subnet.
4. Wait for the script's ready line and the public CA certificate; install trust (§3.4).
5. Start the agent's pane. The CLI command is sent into tmux by the strategy as today (`send_tmux_command`).

**How commands reach the host.** The tmux server is in the support container. Its panes' shell is the shim `host-shell`: `nsenter --target 1 --mount --uts --ipc --net --pid` into the host's namespaces, then it drops to `aixle-agent` (`setpriv` or `runuser`, with the groups of `aixle-agent`) and starts `bash -l` with the session's environment file. So a command typed in the ttyd terminal runs on the host, with its toolchain. The same shim is the IDE's default terminal profile. A `tmux` wrapper in `/opt/aixle/host-bin/` (first on the `exec` PATH) forwards `tmux …` to `docker exec <support container> tmux …`, so the strategy's `tmux send-keys` over `exec` reaches the container's server. **The host needs no `tmux` and no `python3`** (the redaction filter runs in the container, §3.8). 20b checks the shim, the wrapper, and each of the claims below on the staging template:

- a command in the ttyd terminal and in the IDE's terminal runs on the host (`/proc/self/ns/*` of the process equals those of pid 1, `command -v <template tool>` finds the template's toolchain, not the container's);
- the IDE's language servers do too. Openvscode-server's extension host runs inside the container by default. If a setting or a wrapper cannot move them, the fallback order is: the IDE binary copied to the host with the kit and started through `host-shell`; then a documented limit (the editor runs in the container, its terminal on the host). 20b records the outcome in §11;
- if tmux were to move to the host, the container's tmux client would have to match its version (tmux needs a matching client and server): 20b only checks this if it moves it.

### 3.6 The tunnel: ttyd, the IDE and the watcher

The services listen on loopback (§3.5) with the ports of `Runners::Tunnel.ports`, and the runner serves exactly those ports for exactly the session the payload names (`runner-relay.md` §3.3). The tunnel's `Dialer` for `network: host` is used unchanged: a host runner takes the `network: host` branch. No sidecar, no `dial.sock`. The relay, `terminal-auth` and the browser side do not change.

**The callback proxy** is the host runner's own listener on `127.0.0.1:<proxy port>` (the `network: host` code of §6.9.3, built in 8b), not a sidecar. The platform's callback URL treats a host runner as `network: host` (`Proxy.host_network?`, behind the interface). The sidecar's reason (keeping the environment credential out of the agent's container) does not hold in host mode: the agent is root-equivalent (§3.9).

### 3.7 Delivering the machine: install, user, preflight

The runner of a Coder workspace is installed by `machine-install.sh` over `SshRunner` (`runner-coder.md` §8.2). For a host runner:

- `machine-install.sh` gets `--host-sessions`, which `CoderAdapter#inject_bootstrap` passes when the runner's config has `execution_mode: host`. It runs `aixle-runner service install --host-sessions`: the user `aixle-agent` (uid 1001, in `docker`), `/workspace` (owned by 1001, 0755), `/opt/aixle`, `/var/log/mitm`, and **a unit that runs as root**. The flag is persisted in the runner's own state so its backend is chosen at start, with no marker.
- **Why root.** Starting a process as another user, killing a user's processes and creating a user need it, and a sudo helper would be bypassed by the `docker` group the runner already needs (`runner-coder.md` §8.3).
- **The preflight** (`runner/internal/preflight`, a `facts.host` block reported at `register` and every `check-in`): `bash`, `tar`, `git`, `curl` (the cloud-role helpers call it, §3.9), `nsenter` and `setpriv` or `runuser` (util-linux), Docker as today, uid 1001 free or ours, `/workspace` absent or ours (the install records in the runner's state, which only root writes, that it made the directory; nothing is written into `/workspace`, where the agent could delete it and `env.reset` would), `sudo` when `host.agent_sudo` is on. `python3` is **not** required unless 20b moves tmux or the redaction to the host (Q8). A failed check fails the environment with the reason and deletes the workspace (`runner-coder.md` §8.4).

### 3.8 The redaction of the pane log

The pane log is redacted where it is written, as in the container: `tmux pipe-pane` through `redact-stream.py | tee`, both in the support container. The log's path on the host stays `/tmp/terminal_output.log`, because `BaseRuntime#container_logs` and the collectors read it by that name: the script writes it through the `/host` mount (`$AIXLE_HOST_ROOT/tmp/terminal_output.log`). The same goes for `/var/log/mitm/http.log`. Both are created mode 0666. `/proc/1/fd/1` has no counterpart on a workspace. The filter's failure falls back to the bare `tee`, with the same warning line.

### 3.9 Security: the agent is root on the machine

The agent is in the `docker` group, so it can mount `/` and become root. **The design does not rely on the agent being a non-root user.** What the agent can reach:

| Reachable | Consequence |
| --- | --- |
| The runner's state directory (`/var/lib/aixle-runner`), which holds the **environment credential** | The agent can act as the runner against the platform: read the payloads of later sessions on that workspace (their secrets), report results |
| The session's environment file | The session's own secrets, which it has anyway |
| The mitm CA's private key | It can mint certificates the session's own trust accepts. Kept root-0700 and mounted into the support container only, as hygiene, not as a barrier |
| The callback proxy's credential (the runner's memory) | Same as the environment credential |
| Every file of the machine, other sessions' checkouts under `reuse` and `reset` | See §4.1 |

- **`fresh`** deletes the workspace, and the environment's credentials are revoked at `tearing_down` (`runner-coder.md` §8.4, §9.3). 20f has a test that, after a `fresh` session ends, the environment's credential is refused by the gateway. So under `fresh` a stolen credential is dead; under `reuse` and `reset` it is not, and a later session on that workspace is exposed to it.
- **The runner form and the user guide say this plainly** (20g): under `reuse` and `reset` an agent can take the runner's credential and see later sessions of that workspace; what a scrub and a reset clean is §4.1's list. They do not steer to `fresh`. The administrator picks the policy and takes the risk (Alex's decision, 2026-12-06).
- The cloud-role helpers, the callback proxy and the MITM key therefore protect against a *mistaken* agent, not a hostile one.

### 3.10 The cloud-role helpers

PR #1006 writes `aixle-aws-creds`, `aixle-google-token` and `aixle-azure-token` into `/workspace/.aixle/bin` at step start, through `runtime.write_file(..., uid:)` (`CloudRoleHelpers.install!`). **No change**: `write_file` is a runner op, the host backend writes the file and maps the uid, and `/workspace/.aixle/bin` is the session's workspace on the host. The variables (`AIXLE_CLOUD_CREDENTIALS_URL`, `AIXLE_CLOUD_KEY`, `SESSION_ID`) travel in `env`. `curl` is a template requirement (§3.7); the old text's `aixle-runner` subcommands are not built. The agent's `~/.aws` is the home from the payload and starts empty, so the old "no `[default]` AWS profile" worry does not arise.

### 3.11 The toolcache session kits and prototype P2

**Toolcache kits: moved out.** They were designed for revision 3's `native` mode. In `host` mode the template is the toolchain. `toolcache.ensure` stays removed (`DESIGN.md` §6.4).

**P2 (usage parity for a CLI on the host): included, a check of row 20b,** and its result gates 20e. The path under test: `mitmdump` in the support container writing `/var/log/mitm/http.log` (`Agents::BaseAdapter::MITM_LOG_PATH`), `http2-logger.js` loaded in the host CLI through `NODE_OPTIONS`, and the redaction. Pass: for each runtime with credentials on staging, one model call produces the same fields in the MITM log as in container mode, and `grok` reports tokens. `cursor_cli` reads no MITM log: the cleanup lists the chats in the agent's home (`Agents::CursorCliAdapter#conversation_ids_command`) and Cursor's usage API prices them, so on the host that listing must run where the CLI keeps `.cursor/chats`, not in the support container. Runtimes without staging credentials are listed in §11 as unverified.

## 4. Fitting host mode to what was built after the old text

### 4.1 Warm environments (row 28, `runner-coder.md` §18): what a scrub and a reset clean

`reuse` and `reset` apply to host mode (the old `DESIGN.md` §7.1 line "`reset` is not offered in host mode" is dropped: `reset` is the default of every new `coder` runner, §18.1). The ops are the existing `env.scrub` and `env.reset` with **no new field**: a runner knows its mode (§3.7). `Runners::Adapters::Cleaning` (§18.3) is unchanged.

By ownership, never by enumeration (§7.2). The unit is the agent user's uid, the labels, and the paths below:

| | Host `env.scrub` (`reuse`) | Host `env.reset` |
| --- | --- | --- |
| The session's processes | `host.stop` stops the support container; then kill every process of uid 1001 (`pkill -KILL -u 1001`, repeated until `pgrep -u 1001` is empty). The session is a normal process group; no systemd scope | the same |
| The support container | Removed by label, then checked | the same |
| The runtime's home (`HOME` of each session the workspace has seen, recorded by `host.start` in the runner's state) | Contents removed, the skeleton restored | the same |
| `/tmp`, `/dev/shm/tmux`, `/var/log/mitm` | Files owned by uid 1001 removed (`find … -user 1001`); `/var/log/mitm` emptied | the same |
| `/workspace/outputs`, `/workspace/.aixle` | Emptied | Removed with everything under `/workspace` |
| `/workspace/repo` and the checkouts | **Kept** (what `reuse` keeps) | **Wiped** |
| The kit, pulled images | Kept | Kept |
| The session directory and CA (`/var/lib/aixle-runner/host/<key>`), the environment file | Removed | Removed |
| Docker objects of the session | Containers, networks and volumes that carry the session's label are removed (below). Images stay | the same |

**Docker objects.** The session has its own `COMPOSE_PROJECT_NAME` (`aixle-s<session id>`) and `aixle.com/session` label; `host.start` puts the project name in the environment file, so `docker compose` in the agent's shell uses it. The scrub removes objects that carry the compose project label or the session label. There is **no snapshot of the machine's Docker objects.** **Objects made by a bare `docker run`, or under a project name the agent overrides, can survive `reuse` and `reset`.** The guide says so, and `fresh` is the guarantee. Sudo-made changes (§3.1) are outside every row.

**A failed host reset** takes the container path on `coder` (§18.3): `mark_failed`, `begin_teardown`, the workspace deleted.

**Warm means heard** is unchanged (§18.2). A workspace that lost `aixle-agent` (a template rebuilt in place, which §18.4 says never happens) fails its next `host.start` with `host_not_ready`.

### 4.2 A runner per workflow step (#289)

Nothing to build. The mode is a property of the runner a session resolved to (`Runners::Resolver`), and it cannot change. A run whose steps name different runners runs each step in the mode of its own runner. Two tests cover it (§7): a step's runner may be `host` while the run's is `container`, and the `Runners::Selection` refusals read the runner's config, not the run's.

### 4.3 The cloud-role helpers as PR #1006 ships them

See §3.10. `/workspace/.aixle` is emptied by the scrub (§4.1), so the helpers are written again by each session's start, as in a container.

## 5. Where the second execution path forks

**Fork once, in the runner, behind the ops that already exist.** The platform adds a runner-mode read, two ops and a few payload fields.

### 5.1 `BaseRuntime` primitives (`app/services/container_runtime/runner_runtime.rb`)

| Primitive | Host runner |
| --- | --- |
| `pull_image` | No-op, as on a runner today. The runner pulls inside `host.start` |
| `create_container` | Sends **`host.start`** instead of `container.start`, with `{image, cli_version, env, home, uid, ports, mitm_port, proxy_port, tunnel, agent_sudo}`. `Runners::Infrastructure::Gateway::HostMode` (new, `app/services/runners/infrastructure/gateway/host_mode.rb`) builds the payload and the ports; `RunnerRuntime` has no branch and does not read the mode: it passes the session and the spec to `Runners::Interface.session_start_request` and gets back the op, the payload and the session's container name. `Runners::Infrastructure::Operations::SessionCalls` answers from `HostMode.session?` (the immutable config), not from a session column. The `container.start` payload is composed behind the interface too (`Operations::ContainerStart`), as `host.start`'s is: no lambda crosses it in either direction |
| `start_container`, `wait_for_ready` | Unchanged: `status` until running |
| `pane_shell(session)`, `exec_path(session, path)` | The shell that starts the agent's process in its tmux pane, and a file the session wrote as the shell `exec` runs sees it. The container answer is `bash` and the path itself. A host session answers `host-shell` and the path under the machine's root (`/host`), because `write_file` lands on the machine and `exec` runs in the support container. `AgentSessionStrategy` asks the runtime and never the execution mode: no code outside `app/services/runners` does, which the layering test checks (`host_session?`, `HostMode` and the `execution_mode` key) |
| `exec`, `exec!`, `write_file`, `read_file`, `read_file_result`, `container_status`, `container_logs` | **Unchanged on the platform.** The runner's handlers pick the host backend (§5.2) |
| `stop_container`, `cleanup_session` | `Runners::Interface.session_stop_op` answers `host.stop` instead of `container.stop`; then the existing `env.scrub` / `env.reset` |
| `callback_url(s)` | The loopback listener of `Runners::Infrastructure::Gateway::HostMode.ports` (the `network: host` answer) |
| `session_identity`, `session_absent?`, `cleanup_ready?`, `transient_error?`, `list_session_resources`, `delete_session_resource` | Unchanged |

For a host session `RunnerRuntime#create_container` ignores what is container-only in the strategy's spec (`host_config`, `exposed_ports`, the Traefik labels, `working_dir`), as it does today for runner sessions.

### 5.2 The runner (Go): `runner/internal/host`, a second backend beside `runner/internal/docker`

The runner's `machine` loop gets the handlers of the backend its install names. Each session op is the same function over a small interface:

```
type SessionBackend interface {
    Exec(ctx, session, ExecPayload) Result
    WriteFile(ctx, session, WriteFilePayload) Result
    ReadFile(ctx, session, ReadFilePayload) Result
    Status(ctx, session) Result
    Logs(ctx, session, LogsPayload) Result
}
```

so `Batch` and the journal, caps (1 MiB per stream, `timeout -k 5`, one symlink followed), `session_mismatch`, `no_session_container` and `interrupted` rules are written once. `docker.Environment` is refactored to satisfy it with no change of behaviour. `host.Backend` implements it: `exec` as `aixle-agent` with the environment file (no TTY, stdin written and closed, the shim directory first on `PATH`); files with `os` calls and `chown` to the mapped user; `status` from the support container's state and `docker exec … tmux has-session` (`running`, `terminated` with the pane's exit code from `remain-on-exit`, `missing`); `logs` the tail of `/tmp/terminal_output.log`.

New ops: `host.start`, `host.stop` (`PROTOCOL.md` §6, a minor addition that `[N-1, N]` support absorbs, `DESIGN.md` §14.4). `host.stop` stops and removes the support container and keeps the agent's files for the output collection that `before_cleanup` does by `read_file` before the scrub.

#### 5.2.1 As built (row 20d, task #330)

Where the build departs from, or fixes, what §5.2 and §4.1 say:

- **The interface.** `docker.SessionBackend` has the methods `RunExec`, `RunWriteFile`, `RunReadFile`, `RunStatus` and `RunLogs`, on payloads that `docker.SessionOps` has decoded and validated (`write_file` also gets its decoded content, `logs` its byte limit). `docker.Environment` keeps its `Exec`, `WriteFile`, … methods that take the raw payload, so its suites run unchanged. `Batch`, the payload rules, the output buffers and uploads, the timeout rules and `session_required` are in `internal/docker/backend.go` and serve both backends. The journal and `interrupted` are in the ops loop (`internal/machine`), which both backends already share.
- **The session on the machine** is the **support container**, found by the labels `aixle.com/environment`, `aixle.com/session` and `aixle.com/role=host-support`. `status` is `missing` without one, `starting` while it is created or its tmux has no `agent` session, `terminated` once it has exited or the pane is dead (`#{pane_dead_status}` is the exit code), `running` otherwise.
- **The runner's state for a host session** (`host.start` of row 20e writes it; 20d reads it): `host/<key>/env`, the environment file, NAME=value entries ended by a NUL byte (a value can hold a newline); `host/<key>/` for the CA; and `host-homes`, one `HOME` per line, which `host.RecordHome` adds to and a scrub empties. A scrub removes `host/<key>/` and keeps `host-homes`.
- **`exec`** starts the command itself, with the agent's uid, gid and groups as a `syscall.Credential`, in its own process group, under coreutils `timeout -k 5`. The environment is built from the user's defaults, the file and the payload, never from the runner's.
- **New classes:** `forbidden_owner` (the uid map) and `read_failed` (a host file that exists and cannot be read). `host.stop` is in `RunnerOperation::OPS`, so that the platform can enqueue it; nothing sends it before row 20f.
- **Scrub and reset** also remove `/tmp/terminal_output.log`, which the support container writes as root and the rule "files owned by uid 1001" leaves; Docker objects are selected by the environment's label, by any `aixle.com/session` label, or by a compose project `aixle-s<digits>`. An object with none of them survives, which is what §4.1 says. A link where `/workspace/outputs` or a recorded home should be is removed, never followed.
- **Wiring:** `machine.go` chooses the backend from the persisted mode. A mode it cannot read gets no ops, and the check-in says why. `container.start` and `container.stop` have no handler on a host machine, so the loop answers `unsupported_op` (`host.start` gained its handler in row 20e, §5.2.2).
- **Links the agent makes (Alex's decision, 2026-12-10).** The parent directories of a path in `write_file` and `read_file` are not protected against links the agent makes, and `logs` follows a link at the log's path (`/tmp/terminal_output.log`). There is no guard, because the agent is root-equivalent (D12): it is in the `docker` group and can reach the whole machine anyway.
- **Unregister-on-stop on a host-mode machine.** The host mode is installed only as a service, whose unit never unregisters on stop. The teardown on unregister-on-stop (`stopMachine` calls `docker.Environment.Shutdown`, which knows no support container and no uid 1001 process) is not built in row 20d. Row 20e decided it with the lifecycle of `host.start`: §5.2.2.
- **Tests:** `internal/host/contract_test.go` runs the session-op cases against `docker.Environment` and `host.Backend` over one fake daemon whose container is the machine itself; `realhost_test.go` (build tag `realhost`, as root, with `aixle-agent`) runs the backend against the real OS.

#### 5.2.2 As built (row 20e, task #333)

Where the build departs from, or fills in, what §3.2 to §3.8 and §11.3 say:

- **The image's scripts.** `docker/base/host/host-support.sh` is the part of `entrypoint.sh` from "Start MITM proxy" to "Container ready.", moved. `entrypoint.sh` sources it, and its `cleanup` calls the script's `aixle_stop_services`. The support container runs the same file as its command. What differs is parameterised by variables that, unset, leave an agent container as it was: `AIXLE_BIND_HOST` (every service's interface: `ttyd -i`, `--host`, `--listen-host`, the watcher's new `WATCHER_HOST`), `AIXLE_HOST_ROOT` (the pane log and the pasted images written through `/host`, and no `/proc/1/fd/1`), `AIXLE_PANE_SHELL` (the pane's shell, `host-shell`, also the IDE's default terminal profile through `sudo -n`, since the IDE runs as uid 1001 and `host-shell` needs root to enter the namespaces), `AIXLE_IDE_UID` (the IDE as the image's runtime user, D-20b-4) and `AIXLE_HOST_SUPPORT` (mitmdump runs; no trust store and no proxy variable is set in the container, where the agent is not). `docker/base/logger/mitm-env.sh` holds the variable list of §3.4, which `start-mitm.sh` exports in an agent container.
- **The kit's path list ships in each runtime's image** as `/opt/aixle/kit.manifest` (`copy <path>`, `path <dir>`, `node`), next to `docker/<runtime>/Dockerfile`. `docker/base/host/kit-build.sh` reads it (D-20b-5): it copies the paths at the same place under the kit, rewrites absolute links inside the copied trees to relative ones, adds the image's `node` and `libatomic.so.1` behind a `bin/node` wrapper for a runtime that says `node` (D-20b-6), copies the shim, `http2-logger.js`, `aixle-redact.js` and `nss-trust-mitm-ca.sh` into `host-bin/`, and renames the tree into place. A kit whose `kit.path` exists is not built again.
- **One one-shot container per session.** `host.start` runs the image once, labelled `aixle.com/role=host-kit`, with `/` at `/host` and no network: it places the kit when the digest has none, and prints the MITM variables (`mitm_env_vars` of `mitm-env.sh`, with the machine's paths for the CA, the combined bundle, the system bundle and `http2-logger.js`) and the image's `/etc/aixle-cli-version`. So the variable list has one home, the image, and the runner holds none. The run costs one container start when the kit exists.
- **What the CLI finds on the machine.** The environment file starts from the image's own `ENV` (without its `PATH`, `HOME` and `HOSTNAME`), so `COPILOT_HOME`, `COPILOT_AUTO_UPDATE` and the like hold as in a container. A copied path under the runtime's `HOME` (Copilot's package cache) is linked from the agent's home to the kit, since the CLI looks for it there; the kit lists its copies in `kit.copied`.
- **The CLI's command.** The support container does not get `TTYD_CMD`: its script would start the CLI before the trust stores exist. The runner sends it into the pane with `tmux send-keys` after step 4. The environment file does not carry it either.
- **The environment file** is the image's `ENV`, the session's `env`, the MITM variables, `HOME`, `USER`, `LOGNAME`, `PATH` (`<kit>/host-bin`, the kit's `path` directories, the system's), `COMPOSE_PROJECT_NAME=aixle-s<session id>` and `AIXLE_SUPPORT_CONTAINER`, the name the `tmux` wrapper forwards to.
- **Ports.** `Runners::Infrastructure::Gateway::HostMode.ports(session)` is the session's block of `Relay::Tunnel` (`host_ports`, whatever `container.network` says, since the support container always shares the machine's network), the mitm port as the sixth port of that block, which `BLOCK` already reserves, and `Gateway::Proxy.host_port`. `host.start` checks the six container ports on `127.0.0.1` (`ports_in_use`) and opens the proxy listener itself (`proxy_port_in_use`).
- **The support container** carries `aixle.com/proxy-port` and `aixle.com/tunnel-ports`, so `host.Backend.Resume` serves its listener and its tunnel again after a restart of the runner, as `docker.Environment.Resume` does for a `network: host` container. A missing or malformed session, proxy or tunnel label, or a listener that cannot be opened again, stops the support container, and the session fails. The labels are all read before anything is served, and the log names the bad one.
- **New classes:** `host_not_ready`, `home_taken`, `agent_sudo_unavailable`, `kit_failed`, `support_container_unusable`, `mitm_not_ready` (PROTOCOL.md §6.6).
- **Known gaps left to 20f:** `Agents::CopilotCliAdapter` runs `node /opt/aixle/copilot-models.mjs`, which the kit does not place at that path on the machine; the staging check of this row lists what else it finds.

**The lifecycle of `host.start` and of the session's end, decided in row 20e.**

1. `host.start` is the session's start: the platform (20f) sends it where it sends `container.start`, then polls `status` until `running`. It is not idempotent: over the environment's own support container it answers `container_exists`, over another session's `session_mismatch`, and it starts nothing. A failure removes what it started (the support container, the listener, the tunnel's grant) and leaves the files for the scrub. A restart of the runner during the op is the journal's `interrupted`, and the platform's cleanup follows.
2. The session ops run while the support container runs. The CLI ending leaves the pane dead (`status` `terminated`), and the support container keeps running so the outputs can be read.
3. The session ends in this order: the platform collects the outputs by `read_file` and `logs` (`before_cleanup`), then sends `host.stop`, then `env.scrub` or `env.reset` by the environment's policy. After `host.stop` the support container is gone and the session ops answer `no_session_container`, so nothing may be collected after it (row 20d's finding).
4. **Unregister-on-stop:** `stopMachine` calls the backend's `Shutdown`. On a host-mode machine that is `host.Backend.Shutdown`: every container of the environment (the support container, a kit's one-shot), every process of uid 1001, the session directory (the environment file and the CA) and the proxy listeners go, and then the machine unregisters. The agent's home, `/workspace` and the kits stay: the machine leaves the platform, and `fresh` deletes the workspace anyway. The installed host mode never unregisters on stop today (the service's unit), so this path runs only for a runner started by hand with the setting on.

### 5.3 The tunnel, usage accounting, the relay

- **Tunnel:** §3.6. No change to `runner/internal/docker/tunnel.go`'s dial beyond choosing the `network: host` branch for a host runner.
- **Usage accounting:** unchanged on the platform; P2 (§3.11) checks that the log it reads is written.
- **The relay service** (`runner-relay/`), health, observe and `ContactLoss`: unchanged.

### 5.4 Test matrix this adds

| Area | Container mode today | Added for `host` |
| --- | --- | --- |
| Runner session ops | `internal/docker` suites with a fake daemon, `realdocker_test.go` | The same contract suite run over both backends (§7), and a `realhost_test.go` behind a build tag, run on a CI container with a pre-made user |
| `host.start` / `host.stop`, scrub, reset | `container_test.go`, `scrub_test.go` | New suites with an injected command runner |
| Protocol | `fixtures/v1/ops/container_start.json` | `host_start.json`, `host_stop.json` |
| Platform runtime | `runner_runtime_test.rb`, `runner_session_launch_test.rb` | The same scenarios with a host runner against `Runners::Testing`'s fake runner |
| Config schema | `config_schema_test.rb` | The new keys, `manual` refusing `execution_mode`, the immutability refusal |
| Image | `docker/base` tests | `host-support.sh` and `entrypoint.sh` both end in "Container ready"; loopback binds |
| Staging | §12.4, §12.5 | §12.6 (new, row 20h) |

## 6. Data model changes

None. `execution_mode` and `host.agent_sudo` are `config` keys of `runners`. The check-in's `facts.host` is a jsonb sub-key of the existing `facts`. There is no migration and no column on `terminal_sessions`.

## 7. Testing approach

Conventions of each area apply: Minitest and FactoryBot with no fixtures on the platform (`docs/testing.md`); table tests, fixtures and tagged integration tests in `runner/`; the repository's frontend test runner (the form is generated from `configSchema`).

- **Runner, contract suite over both backends.** One test file runs the session-op cases of `session_test.go` (output caps, `exec_timeout`, a symlinked file, the read cap, `batch` stopping at the first failure, `session_mismatch`, `no_session_container`, the `interrupted` redelivery) against both backends through `SessionBackend`. A divergence is a failing test: one matrix, two columns.
- **Runner, host.** Table tests with an injected command runner for `host.start` (the order of §3.5, the environment file's mode, no secret in a log line, the sudoers drop-in on and off), the port check, the kit's atomic placement, the trust files, and the scrub's ownership rules (only uid 1001's files, only labelled Docker objects). The real-OS suite starts a session on a CI container.
- **Protocol fixtures** for the new ops in the format of `runner/protocol/fixtures/README.md`.
- **Platform.** `ConfigSchema` (keys, `manual` refusal), `Management.update` refusing a mode change, `RunnerRuntime` for a host runner (the op sequence, the payload), `Runners::Infrastructure::Gateway::HostMode.ports`, the layering test (`test/services/runners/layering_test.rb`) green, the fresh-session credential revocation (§3.9).
- **Frontend:** the form shows `execution_mode` for `coder` behind the flag, hides the container options in host mode, and shows server errors at their fields.
- **Security tests:** a `host.start` log never contains a value of `env`; the services listen on loopback only (`ss -ltn` in the real-OS suite).

## 8. Implementation steps: the split of row 20

Each row is cut when the one before it has merged, against the code as it is then (`DESIGN.md` §15). All rows are behind `external_runners`; from 20f also behind `external_runners_host`. **The keys are not declared before 20f** (§2.7), so rows 20b to 20e have no setting; their staging checks drive the runner by a test-only payload and 20f is the first end-to-end session from the console. The runner (Go) is released in its own lane, `runner-v*` (`DESIGN.md` §14.2). The pin is raised once, after 20e. Rows 20b and 20h run on our v3 staging template with the runtimes that have credentials on staging.

| Row | Delivers | Tests | Staging check on a Coder workspace |
| --- | --- | --- | --- |
| **20b** Prototype | **No product code.** Throwaway scripts, results into §11. **(1) The support container:** `docker run` of the stock image with `--network host --pid host -v /:/host`; the minimum capabilities; the shim (`host-shell`, `tmux` wrapper). Pass: a command in the ttyd terminal and in the IDE's terminal runs on the host with the template's toolchain; the IDE's language servers do, or the fallback of §3.5 is chosen; a stop of the container leaves no process of uid 1001. **(2) The kit:** the CLI directory by container-side copy and by `docker create` + `docker cp`, each run as `aixle-agent`; each managed CLI takes its home from `HOME`; size and time. **(3) tmux:** whether the container's tmux serves, or must be on the host (then the version match and `python3`). **(4) P2** (§3.11): `mitmdump` generating its CA in the mounted directory and the runner reading the public certificate, the three stores, `http2-logger.js`, the log read through the adapters' path. **(5)** `docker compose up` as `aixle-agent`, a scrub by project label. **(6)** the sudoers drop-in | None. The deliverable is the results table and one decision per piece | Is the staging check. Needs one v3 workspace and the runtimes with staging credentials. Gates 20d to 20f |
| **20c** The machine | `machine-install.sh --host-sessions`, `service install --host-sessions` (`aixle-agent`, `/workspace`, `/opt/aixle`, `/var/log/mitm`, the root unit, the mode persisted), the `facts.host` preflight, `CoderAdapter#inject_bootstrap` passing the flag by `Runners::Infrastructure::Gateway::HostMode.install?(runner)` (false until 20f) | Go: `service install` against a temp root, preflight table tests. Ruby: `MachineInstallScript` golden test | A v3 workspace installed by hand with the flag: the user and `/workspace` are right, the unit runs as root, `facts.host` arrives, a taken uid 1001 fails the environment with its reason; a container-mode runner on the same template is unaffected |
| **20d** The host backend | **Essential: the part with no shortcut.** `runner/internal/host`, the `SessionBackend` refactor of `internal/docker`, `host.stop`, the session ops over the host as `aixle-agent`, the uid map, scrub and reset by uid and label (§4.1), `PROTOCOL.md` and fixtures. Without a second implementation of `exec`, files and the scrub, nothing on the machine can be run or cleaned: `docker exec` has no equivalent. What the Challenge removed: the Docker snapshot, the scope, the mode field and the user generator | The contract suite over both backends, host table tests, `realhost`, fixtures. The existing Docker suites unchanged | Driven by a test payload: exec, files in `/workspace` and the home, a scrub that empties the home and leaves a checkout, a reset that wipes it, a project-labelled compose stack removed, a bare `docker run` container shown to survive (as the guide says) |
| **20e** The support container and MITM | **Built 2026-12-11 (task #333), §5.2.2.** **Essential: the image's script and the handoff.** **Decides the unregister-on-stop teardown on a host-mode machine (§5.2.1), together with the lifecycle of `host.start`.** `host-support.sh` split out of `entrypoint.sh` and `mitm-env.sh` out of `start-mitm.sh` (the hosted and container paths re-checked), loopback binds (`WATCHER_HOST`), `host.start` steps 2 to 5, the kit placement, the trust files, the pane log paths through `/host`, `Runners::Infrastructure::Gateway::HostMode.ports`. Because `entrypoint.sh` is shared, this row can break hosted pods. What the Challenge removed: five host binaries and their compatibility, host service supervision, a CA generator, the kit cache and its GC | Table tests for `host.start`, the image tests of `docker/base` (the entrypoint still ends in "Container ready"), the `ss` loopback test | The full session on a workspace by the test payload: the runtimes with staging credentials start, the terminal and IDE open through the tunnel, usage is read, a planted secret is redacted, a hosted and a container-mode session still work. **Moved here from 20b (§11):** for each runtime with staging credentials, one model call gives the same fields in the MITM log as in container mode, and `cursor_cli` and `grok` report tokens; runtimes without staging credentials are listed as unverified |
| **20f** The platform path and the keys | `execution_mode` and `host.agent_sudo` in `ConfigSchema` (`coder` only, no cross-key rule), the immutability refusal in `Management.update`, the flag `external_runners_host`, `Runners::Infrastructure::Gateway::HostMode`, the `RunnerRuntime` branch, `callback_url`, the policies (`reset` kept, the §7.1 note dropped), the `fresh` credential test | The platform tests of §7; `layering_test` | **The first end-to-end run from the console:** a host runner is created, a session runs, `docker compose up` works, `reuse` keeps the checkout, `reset` wipes it, `fresh` ends with the credential refused, a mode change is refused, `manual` refuses the key, a #289 step in host mode inside a container-mode run |
| **20g** The form, the page, the docs | The form (the key and `host.agent_sudo`, the container options hidden, the lines about the guarantee), the runner page, the user guide and its portal mirror (what host mode is, what the template must have, the risks of §3.9 and §4.1 stated plainly, what sudo changes survive), `docs/architecture/runtime-layers.md`, built-state notes in DESIGN.md | Frontend tests, the mirror pair check | A person fills the form on staging and reads the guide: the lines match what 20f does |
| **20h** QA run (§12.6) | A checklist on the v3 workspace with the runtimes that have staging credentials, recorded in §15; the first named company gets the flag after it passes | The QA's own | Is the staging check |

**Order.** 20b first. 20c and 20d do not depend on each other; 20e needs both; 20f may be cut while 20e is in review. 20g follows 20f. 20h is last. **What the cut leaves essential, and why:** 20d stays a separate row because it is the one new execution path in Go and carries the contract suite; 20e stays because it changes an image shared with hosted pods and holds the only handoff (CA trust, ports, log paths) that crosses between the support container and the machine. Everything else the first split had, the kit's services, the user table generator, the mode migration, the Docker snapshot and `template`, is gone.

**What breaks for companies on `external_runners` today.** Nothing is identified. 20e changes `entrypoint.sh` and `start-mitm.sh`, which hosted pods and container-mode sessions run: its pull request states it and its check includes a hosted session and a container-mode runner session.

## 9. Edge cases and risks

| Case | Harm | Decision |
| --- | --- | --- |
| The language servers of the IDE run in the container, not on the host | H3 | 20b decides (§3.5); the fallback is documented |
| A support container that does not have the capabilities to `nsenter` | H2 | 20b fixes the minimum; `--privileged` is the fallback; `host.start` fails `support_container_unusable` with the reason |
| A CLI that reads its home from passwd, not `HOME` | H2 | 20b checks every managed CLI; one that fails is excluded from host mode with a preflight message until fixed |
| uid 1001 is taken by a template user | H2, sometimes | The install preflight fails with the user's name. No remap |
| `/workspace` exists on the template and is not empty | H2, rare | The preflight refuses unless the runner made it (recorded in its state). No takeover |
| A service listens on all interfaces by mistake | H1 | Tests assert loopback only (§7) |
| The agent, root-equivalent, takes the runner's credential and sees later sessions | H1 for the customer, accepted | Alex's decision; stated in the guide and the form (§3.9); `fresh` revokes the credential |
| A compose stack left running | H3 | Removed by project label; objects from a bare `docker run` can survive (§4.1) |
| `host.agent_sudo` changes survive scrub and reset | H2, accepted | Said in the guide (§3.1) |
| The mitm service is not up when the CLI starts | H2 | `host.start` waits for the port and fails `mitm_not_ready` |
| A session's secrets in the environment file | H1 | 0600 root, removed by `host.stop` and the scrub, never logged |
| Disk: kits accumulate | H3 | Garbage collection deferred; the preflight reports free space for information |
| Two runtimes on one `reuse`d workspace | H3 | One uid; the scrub wipes every recorded home |

## 10. Decisions and assumptions

| # | Decision | Source |
| --- | --- | --- |
| D1 | Coder only, one session per workspace, the workspace is the unit of isolation, container mode default, `config.execution_mode` | Alex, 2026-11-06 (`DESIGN.md` §6.8, §15 row 20); task #324 |
| D2 | The platform's session path does not fork; the runner's handlers do, behind the existing op names | Repository: `RunnerRuntime` only enqueues ops; `docker.Environment.Handlers()` |
| D3 | `host.start` / `host.stop` are new ops; `env.scrub` / `env.reset` unchanged | `DESIGN.md` §14.4; §6.4 |
| D4 | `execution_mode` is set at creation and immutable; no session column, no migration, no retirement hook | Alex's decision, 2026-12-07 |
| D5 | Services stay in one support container with host namespaces; only the managed CLI and the shim come onto the host; `host.start` is "start the support container, then the CLI"; the image's own script starts it | Alex's decision, 2026-12-07 |
| D6 | Kit garbage collection is deferred | Alex's decision, 2026-12-07 |
| D7 | The scrub removes only Docker objects labelled with the session (`COMPOSE_PROJECT_NAME` and label); no snapshot; the guide states the limit | Alex's decision, 2026-12-07 |
| D8 | `mitmdump` generates its CA in a mounted root-only directory; the runner waits for the certificate and installs trust in the agent user's three stores | Alex's decision, 2026-12-07 |
| D9 | One user `aixle-agent`, uid 1001, `HOME` from the payload; 20b checks `HOME` handling; `host.agent_sudo`, off by default | Alex's decision, 2026-12-07 |
| D10 | `host.cli_source` is not declared; `container.*` keys are ignored; no `applies_when` | Alex's decision, 2026-12-07 |
| D11 | No systemd scope; stop and scrub kill by uid | Alex's decision, 2026-12-07 |
| D12 | The agent is root-equivalent; the design does not rely on a non-root agent; `fresh` revokes the credential and a test shows it | Alex's decision, 2026-12-07 |
| D13 | `curl` is required on the template; `python3` only if 20b leaves tmux or the redaction on the host | Alex's decision, 2026-12-07 |
| D14 | The runner is root, the agent has Docker, `reset` is offered, the callback proxy is the runner's loopback listener, `external_runners_host` hides only the UI, 20b/20h on the v3 template, the pin raised once after 20e | Alex's decisions, 2026-12-06 and 2026-12-07 |
| D15 | Cloud-role helpers need no change; toolcache kits are moved out; P2 is part of 20b | PR #1006; task #324; `DESIGN.md` §6.8 |
| D16 | The services bind `127.0.0.1` | Repository: `entrypoint.sh` binds all interfaces and `ttyd -W` has no password; host networking exposes them to the subnet |
| D17 | The tunnel uses the `network: host` dial; no sidecar | `runner-relay.md` §3.3 |
| D18 | A `tmux` wrapper in the shim forwards to the container's tmux, so the host needs no tmux (assumption, confirmed by 20b) | Design: Alex's decision, 2026-12-07 makes tmux's place a 20b decision |

**Open questions: none that block the design.** The ones that remain are findings of row 20b (§8), each with the fallback written in §3.5 or §9.

## 11. Prototype results

Recorded by row 20b (task #328) on 2026-12-07. Where a result differs from §3, the decision here wins and the row that builds the piece follows it. The scripts are throwaway and are attached to the task, not kept in the repository.

**Where.** One staging Coder workspace from our `aws-ec2-spot-v3` template: Amazon Linux 2023, kernel 6.1, x86_64, 4 vCPU, 16 GB, Docker 29.9 with Compose v5, cgroup v2, SELinux permissive. The template has `bash`, `tar`, `git`, `curl`, `nsenter`, `setpriv`, `runuser`, `sudo`, `python3` 3.9 and `tmux` 3.6a, and has no `node` and no `certutil`. The images were the stock agent images the registry pins today; each image's `/etc/aixle-cli-version` matched the `cli_version` of `config/agent_runtimes.json` for all eight runtimes. `aixle-agent` (uid 1001, in `docker`) and `/workspace` were created by hand, as 20c will do.

**No model call.** This step had no runtime credentials, so check 4 covers the P2 path without one. The comparison of the MITM log's fields on a real model call against container mode, per runtime, moves to row 20e's staging check, where full sessions run with the platform's credentials (§8). Until then every runtime is **unverified** for usage parity on a model call: `claude_code`, `cursor_cli`, `codex`, `gemini_cli`, `antigravity_cli`, `grok`, `kiro_cli`, `copilot_cli`.

### 11.1 Results

| # | Check | Result | Evidence |
| --- | --- | --- | --- |
| 1a | `nsenter` from the support container into pid 1's namespaces | **Pass**, with conditions | Needs root in the container (`--user 0`: the images' `USER` is the runtime user) and, from `--cap-drop ALL`, exactly `SYS_ADMIN`, `SYS_PTRACE`, `SYS_CHROOT`, `SETUID`, `SETGID`. Each smaller set fails with `reassociate to namespaces failed: Operation not permitted`. `--privileged` is not needed |
| 1b | A command in the ttyd terminal | **Pass** | Typed over ttyd's websocket into the pane (shell `host-shell`): it ran as `aixle-agent`, its `mnt` and `pid` namespaces equal pid 1's, `command -v dnf` finds the template's. The read-only port (`-R`, `attach -r`) refused input |
| 1c | A command in the IDE's terminal | **Pass** | Driven in headless Chromium: with openvscode-server in the container, a terminal profile whose path is `host-shell` gives the same result as 1b |
| 1d | The IDE's language servers | **Fail on the host; the second fallback of §3.5 is chosen** | With openvscode-server in the container, the extension host and `tsserver` (started by opening a `.ts` file) run in the container's mount namespace with the image's toolchain, so the language servers see the container's tools, not the host's. Run as the image's runtime user (uid 1001), they save files as `aixle-agent` on the host (`/workspace` is mounted, D-20b-3). The first fallback, the IDE directory copied to the host and started through `host-shell`, also works (the extension host, `tsserver` and the terminal run as `aixle-agent` in the host's namespaces) and is not taken (Alex's decision, 2026-12-07). The terminal keeps the `host-shell` profile (1c) |
| 1e | A stop of the support container leaves no process of uid 1001 | **Pass** | 10 to 13 processes of uid 1001 (the panes, the IDE on the host, `nohup` and `setsid` children) before `docker stop`, none 2 s after. A process started through `docker exec` and `nsenter` stays in the container's cgroup (the cgroup namespace is not entered), and with `--pid host` the runtime kills every process of that cgroup on stop |
| 1f | The services bind loopback only | **Pass** | `ss -ltn`: ttyd, the read-only ttyd, openvscode-server and `mitmdump` on `127.0.0.1` only, with `ttyd -i 127.0.0.1`, `--host 127.0.0.1`, `--listen-host 127.0.0.1` |
| 2a | The CLI placed by a copy from the container (a) and by `docker create` + `docker cp` (b) | **Pass**, both | Both give the same tree. All eight CLIs answer `--version` as `aixle-agent` from both kits, once the `node` of 2c is in place |
| 2b | Size and time each way | Measured | Table in §11.2. The two methods take the same time within 1 s on a cold page cache; with a warm cache (a) is up to 0.4 s slower, the start of its container |
| 2c | Which pieces travel | **Pass, with one addition** | Native binaries run as they are: `claude`, `agent` (Cursor), `agy`, `grok-native`, `kiro-cli`. The npm-installed CLIs (`codex`, `gemini`, `copilot`) need `node`, which the template lacks, and the image's `node` (from `node:26-slim`) needs `libatomic.so.1`, which the template also lacks. Shipping `libatomic.so.1` from the same image in the kit's `lib/`, with a `node` wrapper that puts that directory on `LD_LIBRARY_PATH`, makes all three run. Copilot's optional voice library (`libfoundry_local.so`) misses `libonnxruntime`; nothing the platform uses loads it |
| 2d | Each managed CLI takes its home from `HOME` | **Pass**, all eight | Each CLI was run as `aixle-agent` (passwd home `/home/aixle-agent`) with `HOME=/home/<runtime user>`: `claude -p`, `codex login status`, `gemini -p`, `agent status`, `agy -p`, `grok inspect`, `kiro-cli whoami`, `copilot instruction list`. Each wrote its state (`.claude`, `.codex`, `.gemini`, `.cursor`, `.gemini/antigravity-cli`, `.grok`, `.kiro`, `.copilot`) under `HOME` and nothing under the passwd home |
| 3 | tmux | **The container's tmux serves** | The server is the container's tmux 3.7c. From the host, as `aixle-agent`, the `tmux` wrapper (`docker exec <support> tmux …`) runs `send-keys`, `capture-pane` and `-V` against it. The template's own tmux is 3.6a, a version the container's client would not match, so moving the server to the host would need its own tmux. The pane log goes through `redact-stream.py` in the container and is written to the host as `/tmp/terminal_output.log` through `/host/tmp`: a planted secret echoed in the pane is masked there. The host needs no `tmux` and no `python3` |
| 4a | `mitmdump` generates its CA in the mounted root-only directory; the runner reads the public certificate | **Pass** | Directory 0700 root mounted at the container's `/root/.mitmproxy`: the CA was generated there (key 0600), reused on every later start, and `mitmproxy-ca-cert.pem` was read from the host side |
| 4b | The three trust stores of the agent user | **Pass** | Through the proxy, as `aixle-agent` on the host: `curl` and Python `urllib` with the combined bundle (`SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE`), `git ls-remote` with `GIT_SSL_CAINFO`, Node `https` and `http2` with `NODE_EXTRA_CA_CERTS`. Without the bundle `curl` fails with `unable to get local issuer certificate`, which shows the traffic was intercepted. NSS: without `certutil` the step is skipped with a line; with `nss-tools` installed for the test, `nss-trust-mitm-ca.sh` imported the CA into `<HOME>/.pki/nssdb`. The system bundle was unchanged |
| 4c | `http2-logger.js` loaded through `NODE_OPTIONS` | **Pass** | A host Node process (the kit's `node`) with `NODE_OPTIONS=--require …/http2-logger.js`: `http2.connect` is the patched one, and an HTTP/2 request appears in the log with `_source: http2-logger`. The logger needs `aixle-redact.js` beside it, so both files go into the kit's `host-bin/` |
| 4d | The MITM log at the adapters' path, with redaction | **Pass** | The host's `/var/log/mitm` is bind-mounted at the container's `/var/log/mitm`, so `http.log` and `redact.list` have the adapters' path (`Agents::BaseAdapter::MITM_LOG_PATH`) on both sides. `mitmdump` (root in the container) and `http2-logger.js` (`aixle-agent` on the host) append to the same file. A secret planted in `redact.list` and sent in a query string and in a header did not appear in the log; the log had the marker instead |
| 5 | `docker compose up` as `aixle-agent`, the scrub by project label | **Pass**, with a correction | Two services and a named volume came up with `COMPOSE_PROJECT_NAME`. Removing containers, volumes and networks by `com.docker.compose.project` emptied the project, and a bare `docker run` container survived. `docker rm -f` without `-v` left two anonymous volumes (the `VOLUME` of the `redis` image), which carry no project label; `docker rm -f -v` removes them |
| 6 | The sudoers drop-in of `host.agent_sudo` | **Pass** with the capability set of D-20b-1; **fail** with the minimum of 1a | Drop-in `/etc/sudoers.d/90-aixle-agent`, `aixle-agent ALL=(ALL) NOPASSWD: ALL`, mode 0440, checked with `visudo -cf` before it is moved into place (a malformed file is refused). On: `sudo -n` gives root, reads `/etc/shadow` and runs `dnf install`. Off (file removed): `sudo -n` refuses. With only the five capabilities of 1a, `sudo` fails in PAM (`Authentication service cannot retrieve authentication info`, `unable to send audit message`), because every process in the pane inherits the container's bounding set |

### 11.2 The kit: size and time

Seconds to place the CLI directory on the host; each cold figure was taken after the page cache was dropped. "Warm" is a repeat with the image's layers cached.

| Runtime | Kit size | (a) container copy, cold | (b) `docker cp`, cold | (a) warm | (b) warm |
| --- | --- | --- | --- | --- | --- |
| `claude_code` | 398 MB | 6.7 | 5.8 | 3.5 | 3.2 |
| `codex` (with `node`) | 550 MB | 9.1 | 9.0 | 4.8 | 4.4 |
| `gemini_cli` (with `node`) | 246 MB | 4.2 | 4.1 | 2.2 | 1.9 |
| `cursor_cli` | 540 MB | 9.0 | 8.8 | 4.8 | 4.8 |
| `antigravity_cli` | 273 MB | 4.7 | 4.5 | 2.3 | 2.2 |
| `grok` | 404 MB | 6.8 | 6.7 | 3.6 | 3.2 |
| `kiro_cli` | 208 MB | 3.6 | 3.5 | 1.7 | 1.7 |
| `copilot_cli` (with `node`) | 699 MB | 11.5 | 11.4 | 6.2 | 5.6 |

The cost is paid once per image digest (§3.2): a second session on the same digest finds the kit in place. `libatomic.so.1` adds 31 KB.

### 11.3 Decisions

| # | Piece | Decision | Instead of |
| --- | --- | --- | --- |
| D-20b-1 | The support container's privileges | `--user 0`, Docker's default capability set plus `--cap-add SYS_ADMIN --cap-add SYS_PTRACE`, Docker's default seccomp profile. Not `--privileged`. `host.start` fails `support_container_unusable` when `host-shell` cannot enter pid 1's namespaces | The minimum of 1a (`--cap-drop ALL` + five), which breaks `sudo` (check 6). **Stated limit:** everything the agent starts inherits this bounding set and the seccomp profile, so root through `sudo` lacks, for example, `NET_ADMIN` and `SYS_MODULE`. If a session needs full root on the machine, the fallback is `--cap-add ALL --security-opt seccomp=unconfined` (checked: `sudo` works, the full set is bounded, seccomp off), still not `--privileged` |
| D-20b-2 | The shim `host-shell` | `nsenter --target 1 --mount --uts --ipc --net --pid`, then `env -i`, the session's environment file read **as root** (it is 0600 root, §9), then `setpriv --reuid aixle-agent --regid aixle-agent --init-groups` (which gives the `docker` group), then `bash -l` or the given command in `/workspace`. Nothing of the container's environment reaches the agent | Dropping to the user before reading the file, which cannot read it |
| D-20b-3 | The support container's mounts | `/` at `/host`, the CA directory at `/root/.mitmproxy`, the host's `/var/log/mitm` at `/var/log/mitm`, and the host's `/workspace` at `/workspace` (the watcher and the IDE read the session's files) | Writing `http.log` through `/host` (§3.8): the direct mount gives the adapters' path on both sides with no prefix. The pane log stays as §3.8 says, written to `/host/tmp/terminal_output.log` |
| D-20b-4 | The IDE and its language servers | **The second fallback of §3.5** (Alex's decision, 2026-12-07). openvscode-server stays in the support container, as the image's runtime user (uid 1001), not as root, so files a person saves from the editor belong to `aixle-agent` on the host. It shows the session's files as on a hosted runner: the host's `/workspace` is mounted at `/workspace` (D-20b-3). Its terminal keeps the `host-shell` profile (1c), so a command typed there runs on the host. Nothing of `/opt/openvscode-server` is copied to the host. The limit is stated in the guide (20g): the editor's language servers see the container's toolchain, while the terminals run on the host | The first fallback (the IDE directory, 224 MB, copied to the host and started through `host-shell`), which works but adds a copy and a kit piece |
| D-20b-5 | How the kit reaches the host | **(a), a copy from the container**, as §3.2 wrote it: a one-shot `docker run --rm` of the session's image with `/host` mounted, `tar` of the path list into a temporary name, then a rename. The path list per runtime ships in the image (20e), so the runner holds none | (b), which is as fast but puts each runtime's path list in the runner |
| D-20b-6 | `node` in the kit | The npm-installed runtimes' kit carries the image's `node` and the image's `libatomic.so.1` in `lib/`, with `bin/node` a wrapper that sets `LD_LIBRARY_PATH` to that directory. The template needs no `node` and no `libatomic` | Adding `libatomic` to the template preflight, which would refuse templates for a 31 KB file |
| D-20b-7 | `HOME` | Confirmed for all eight managed CLIs: the payload's `HOME` is enough, no runtime is excluded (§9's case does not arise today) | |
| D-20b-8 | tmux | The container's tmux serves the panes; the `tmux` wrapper of the shim forwards to it. The host needs no `tmux` and no `python3`. D13 and D18 hold | tmux on the host, whose 3.6a does not match the container's 3.7c |
| D-20b-9 | MITM and trust | As §3.4: the CA generated by `mitmdump` in the mounted 0700 directory, the runner waits for `mitmproxy-ca-cert.pem` and installs the three stores in the agent's home; NSS only when `certutil` exists. `http.log` is created before the container starts, owned by root, group `aixle-agent`, mode 0664, in `/var/log/mitm` (root, group `aixle-agent`, 2775); `redact.list` is the agent's. The kit's `host-bin/` holds `http2-logger.js` and `aixle-redact.js` | |
| D-20b-10 | The scrub of Docker objects | By `com.docker.compose.project`, with `docker rm -f -v`, then the project's volumes and networks (20d). A bare `docker run` container survives, as §4.1 says | `docker rm -f` without `-v`, which leaves anonymous volumes |
| D-20b-11 | The sudoers drop-in | `/etc/sudoers.d/90-aixle-agent`, one line, mode 0440, written to a temporary name, checked with `visudo -cf`, then renamed; removed when the key is off. The template's `/etc/sudoers` includes `/etc/sudoers.d` | |

**What gates 20d to 20f.** Nothing blocks them. 20d takes D-20b-10. 20e takes D-20b-1 to D-20b-6, D-20b-8 and D-20b-9, and its staging check now carries the model-call comparison (§8). 20f declares `host.agent_sudo` with D-20b-11, and 20g states D-20b-1's limit on `sudo` in the guide, and D-20b-4's limit on the IDE: its language servers see the container's toolchain, while the terminals run on the host. 20e takes the IDE as D-20b-4 decides.

## 12. Deferred, and what to check

- **Host-mode hardening** (`DESIGN.md` §15, row 20i): mechanisms that let an administrator rely on stronger isolation of the agent even when it runs in host mode. Today the agent is root-equivalent (D12, §5.2.1). The mechanisms are for that row's own design.
- **Kit garbage collection** (Alex's decision, 2026-12-07): when measured disk growth requires it.
- **`host.cli_source: template`** and its declared key: when a customer asks (Alex's decision, 2026-12-06). It then needs the check-in version report and a transition rule.
- **`host.user`** (a runner key naming an existing workspace user), for a customer whose tools live under a login user's home.
- **Other templates** (Ubuntu and the like) for 20b and 20h: when a customer brings one (Alex's decision, 2026-12-06).
- **Several sessions per machine**, separated by OS user: far future, out of this design.
- **A Go port of the cloud-role helpers**, if a template with no `curl` appears.
- **`manual`, Kubernetes, the relay takeover:** out of scope.
- **Windows and macOS workspaces, workspaces with no Docker:** refused by the preflight.
- **The staging measurement of a host session's start time**, against the container's 2 min 21 s of row 18 and the warm figure of §18.9: recorded by 20h.
