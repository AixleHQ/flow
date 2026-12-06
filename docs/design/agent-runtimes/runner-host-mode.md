# The `host` execution mode on Coder

**Status:** proposed (task #324, "Runners 20a"). Written against `origin/develop` after rows 17 to 18, 28 and #289 (a runner per workflow step) and PR #1006 (the cloud-role helpers written into `/workspace/.aixle/bin`).
**Parent:** [`DESIGN.md`](DESIGN.md) §6.8 (rewritten by this task), §2.7, §7.1, §7.2, §15 row 20 (cut into 20b to 20h by this task), §16 (P2).
**Scope:** design and split. No application code, no runner (Go) code, no schema change. `manual`, Kubernetes (row 19) and the relay rows 24 to 27 are out.

## 1. Overview

On a `coder` runner with `config.execution_mode: host`, the agent CLI runs **on the workspace's machine** and not in the session container. The agent works on a full development machine: it uses the toolchain the template installed, and it can run `docker compose up` as a developer would. Container mode stays the default.

Alex's decisions, already in `DESIGN.md` §6.8 (2026-11-06) and unchanged here:

- `coder` only, one session per workspace. `host` is not planned for `manual`.
- The workspace is the unit of isolation. There is no per-session OS user and no airtight scrub of §7.2.
- `execution_mode` is a key of the runner's `config` (§2.7).
- The services that can run in Docker (`mitmdump`, the callback proxy, the others) stay in containers with their ports reachable on the machine.

**What this document adds** is how each part works on a Coder workspace (§3), how the mode fits what was built after the old text was written (§4), where the second execution path forks (§5), the tests (§7), and the split (§8). §10 lists the questions for Alex with options and a recommendation each. The design goes ahead on the recommendations; none of them blocks it.

### What the old text got wrong for Coder

`DESIGN.md` §6.8 ("Deferred to the last phase (7)") predates three facts:

1. **Almost nothing of the session path needs a second implementation on the platform.** The session ops (`exec`, `write_file`, `read_file`, `batch`, `status`, `logs`) are runner ops (§6.4), and the Rails side only enqueues them. The fork is in the runner's handlers, not in `BaseRuntime` (§5).
2. **The tunnel already has the right dial.** With `network: host` the host runner dials `127.0.0.1:<port>` itself, with ports the platform assigns (`runner-relay.md` §3.3, `Runners::Tunnel.ports`). So does the callback proxy (§6.9.3). Host mode is "`network: host` without a container".
3. **The runner is a system service on a Coder workspace** (`runner-coder.md` §8.3: root or passwordless sudo is a precondition). The old text's concern, an unprivileged service user that cannot create OS users, does not apply.

## 2. Approach

**Chosen: the platform keeps one runtime and one protocol. The host runner gets a second backend for the session ops, selected by a mode that the session carries, and a `host.start` / `host.stop` pair beside `container.start` / `container.stop`.** The pieces the image's `entrypoint.sh` starts are started by the runner, from a **kit** extracted from the stock agent image, so the host path and the container path run the same scripts.

| Alternative | Rejected because |
| --- | --- |
| A second `HostRuntime < BaseRuntime` on the platform that runs commands over `SshRunner` / the Coder agent | Reintroduces what §1.2 reason 2 avoided: exec over the Coder API, a second journal-less path, no protection from a dropped connection. The runner already is on the machine with a journal |
| Reimplement `entrypoint.sh` in Go | A second copy of the service start (ttyd twice, IDE, watcher, tmux, pipe-pane, redaction) that drifts from the image's. Kept as the fallback for one piece at a time if the prototype (§8, row 20b) shows the kit's script cannot run on a template |
| A per-session OS user, as the old §7.2 text had | Alex's decision: the workspace is the unit of isolation |
| Run the agent as the workspace's own login user | The scrub could not own the home directory, the adapters' hard-coded paths (`/home/claude/...`) would need an indirection through the runtime, and the machine's own AWS or git credentials would shadow the session's (§3.8). See Q1 |
| The mitm stack on the host too (no containers) | That is the dropped `native` mode (§6.8 "Dropped"). `mitmdump` in a container keeps usage accounting working for every runtime without Python's mitmproxy on the template |

## 3. How each part works on a Coder workspace

### 3.1 `config.execution_mode` and `config.host.cli_source`

Both keys leave the "arrives later" table of §2.7 in row 20f, together with the code that reads them.

| Key | Type | Default | Applies to |
| --- | --- | --- | --- |
| `execution_mode` | `container` \| `host` | `container` | `coder` only. `manual` refuses it with "applies to `coder`" (§2.7's "A key that does not apply to the runner's type is refused"). Today the `later` keys name `MACHINE` types, which includes `manual`; row 20f narrows them |
| `host.cli_source` | `managed` \| `template` | `managed` | `coder`, only with `execution_mode: host` |

**Cross-key rules in `Runners::Infrastructure::ConfigSchema`** (one new kind of rule, `applies_when`, as §2.7 has none): with `execution_mode: host`, the `container.*` keys that describe a container are refused with "applies to container mode": `workspace_volume`, `cache_mounts`, `home_mount`, `extra_mounts`, `acknowledged_writable_mounts`, `network`, `pid`, `allow_privileged_mounts`, `docker_socket`, `resources`. `container.image_override` still applies: it names the image the kit is extracted from and the image `mitmdump` runs from (§3.2, §3.4). `host.*` with `execution_mode: container` is refused the same way.

**The mode a session runs in is frozen when its runtime takes the environment.** `terminal_sessions.execution_mode` (a nullable string, null = container or hosted, written once in `create_container`, where `runner_id` is frozen, `DESIGN.md` §2.4). The release and the cleaning read it, never the runner's current config, so a runner that is edited while a session runs cleans that session the way it ran. A change of `execution_mode` on a runner retires its idle environments, with the hook row 28 added for `reuse_policy` (`Adapter#retire_idle_environments!`, `runner-coder.md` §18.5): `Core::Management.update` calls it when `reuse_policy` **or** `execution_mode` changed. An environment installed for one mode may be wrong for the other (§3.7). A busy environment is retired at its release by the existing re-read of the policy under the lock, which now compares the mode too.

**Flag.** `external_runners_host`, declared in 20f like `external_runners_kubernetes` (§12.1): `default: false`, override on for the test company first. Without it `Runners::Infrastructure::ConfigSchema` refuses `execution_mode` as "not supported yet" for that company. See Q7.

### 3.2 The CLI on the machine: kits

**Decided: a kit is what is extracted from the stock agent image for the session's runtime, and the services always come from it.** `cli_source` decides only where the *CLI* comes from.

| Piece | Source |
| --- | --- |
| The agent CLI | `managed`: the kit. `template`: the template's own, found on `PATH` of the agent user (§3.8) |
| `ttyd`, `tmux`, the watcher, openvscode-server, `/opt/mitm/*` (`http2-logger.js`, `aixle-redact.js`, `redact-stream.py`, `aixle_redact.py`, `nss-trust-mitm-ca.sh`), the session scripts of §3.5 | Always the kit. They are Aixle's, not the template's, and `tmux` must be 3.6 or later (`docker/base/Dockerfile`: mode 2031) |
| `mitmdump` | Not on the machine: it runs in a container (§3.4) |

**The extraction** is the prototype of `DESIGN.md` §6.8 ("`docker create` + `docker cp` first"), done by the host runner during `host.start` when the kit of that image is missing:

1. `host.start` carries the image reference (`runner_image`, §6.8: `container.image_override`, else the runner default) and the registry's `cli_version` pin.
2. The runner pulls the image (as `container.start` does), reads its digest, and looks for `/opt/aixle/kits/<digest-12>/` (root-owned, mode 0755, read-only to the agent).
3. If missing: `docker create`, `docker cp` of a **fixed path list** (a manifest `kit.json` in the runner, one list for the services and one per runtime for the CLI directory), then `docker rm`, then the directory is renamed into place (atomic). A second session on the same digest costs nothing. The runner keeps the two newest kits per runtime and removes older ones when it is idle.
4. `/etc/aixle-cli-version` of the kit is compared with the pin. A difference is logged and shown on the session, **not refused**: an image tag skewing from the pin is a build matter and the session still works (§10 Q6 asks if it should refuse).

The kit's binaries are Debian-built. Whether they run on the template's userland (Amazon Linux 2023 was the staging template of row 14: glibc, libevent, ncurses versions) is **the question of row 20b**, not an assumption. The prototype's pass criteria and the fallback for each piece are in §8. `ttyd` is a static release binary in the image (`ttyd.<arch>`, `docker/base/Dockerfile`), so it travels; `tmux` is built from source and is dynamic; openvscode-server and the CLI bring their own runtimes in part.

**`template`** is an opt-in. The check-in report (`facts.host.template_cli`, a `<cli> --version` run as the agent user per runtime) is compared with the pin and shown on the runner page. The version found against the pin is a warning, not a refusal (`DESIGN.md` §6.8: "a check-in report of the version found against the pin"). A runtime whose CLI is not found falls back to the kit's with a message on the session, not a failure (§10 Q6).

### 3.3 The agent's OS user

**Decided (Q1 recommendation): one fixed OS user per runtime, with the name and home the image has** (`claude` and `/home/claude`, `codex` and `/home/codex`, … from the images' Dockerfiles), **all with the uid `Agents::BaseAdapter#container_uid` (1001), shared** (`useradd -o -u 1001`). The users are created once, by the installer (§3.7). They are not per session: the same user serves every session of its runtime on that workspace.

Why: every adapter writes `"#{home_dir}/.claude/..."`, `"#{home_dir}/.aws/config"` and the like with `uid: container_uid` (22 call sites in `SessionContextService`, the adapters, `Sessions::Checkpoint` and `Restore`). With the image's names, homes and uid the platform code does not change, and a workspace that is `reuse`d across two runtimes has one uid on `/workspace`. The scrub (§4.1) owns a directory that is Aixle's, wiped and recreated from the skeleton, as removing a container layer is. A user with its own home also keeps the workspace user's `~/.aws`, `~/.gitconfig` and `~/.ssh` out of the session, so the "no `[default]` AWS profile" worry of the old text goes away (§3.8).

**The uid rule for file ops.** `write_file` and `read_file` carry `uid`/`gid` in the container's numbering. The host backend maps: a payload uid equal to the session's agent uid is that user, `0` is root, anything else is refused (`forbidden_owner`). The installer's preflight fails when uid 1001 belongs to a user that is not ours.

The cost, stated: the agent does not see tools that the template installed **under the workspace user's home** (`~/.nvm`, `~/.cargo`). It sees what is system-wide and what the agent's login shell reaches (§3.5). A customer who needs the former gets a Q1 follow-up: a `host.user` key naming an existing user, deferred (§9).

### 3.4 MITM: the CA, the container and the three stores

**The runner generates the CA** at `host.start` (Go `crypto/x509`, RSA 2048, the validity of today's mitmproxy CA, in mitmproxy's file layout: `mitmproxy-ca.pem` with key and certificate, `mitmproxy-ca-cert.pem`), in `/var/lib/aixle-runner/host/<key>/mitm/` (root, 0700). This is the reverse of today, where the container makes its own. Whether `mitmdump` accepts a CA made outside of mitmproxy in that layout is a check of row 20b.

**The container.** The runner starts `mitmdump` from the stock agent image (`aixle-<key>-<session>-mitm`, labelled `aixle.com/environment`, `aixle.com/session`, `aixle.com/role=mitm`, so scrub's by-label removal finds it), with `--network host` and `--listen-host 127.0.0.1 --listen-port <mitm port>`, `--cap-drop ALL`, `no-new-privileges`, a read-only root, the CA directory mounted read-only and `/var/log/mitm` read-write. It runs as root, so **the CA's private key is not readable by the agent user**, which is stricter than container mode, where the key sits in the agent's own `~/.mitmproxy`. `--network host` and not a published port, because `refresh_broker.py` calls the callback proxy at `127.0.0.1:<proxy port>` (`CREDENTIAL_REFRESH_URL`), which must be the machine's loopback.

**The ports.** One session per workspace, but a port that is fixed can collide with the template's own services, so the platform assigns them as for `network: host` (`Runners::Tunnel.ports`): a new `Runners::HostMode.ports(session)` adds the mitm port to the tunnel's five and the proxy's one, and the runner checks that they are free (`ports_in_use`).

**The three stores**, written by the runner as the agent user, nothing in the machine's system store:

| Store | Host |
| --- | --- |
| Node: `NODE_EXTRA_CA_CERTS` | the public certificate in `~/.mitmproxy/mitmproxy-ca-cert.pem` of the agent user |
| OpenSSL, curl, git, Python: the combined bundle | `cat <system bundle> <CA>` into `~/.mitmproxy/combined-ca-bundle.pem`, then `SSL_CERT_FILE`, `CURL_CA_BUNDLE`, `REQUESTS_CA_BUNDLE`, `GIT_SSL_CAINFO`. The system bundle is the first that exists of `/etc/ssl/certs/ca-certificates.crt` (Debian), `/etc/pki/tls/certs/ca-bundle.crt` (Red Hat family). **The system store itself is not appended to**: it is the machine's, and `apt` or `dnf` trusting an interception CA outlives the session |
| NSS (Chromium, Playwright) | `nss-trust-mitm-ca.sh` into the agent user's `~/.pki/nssdb` when `certutil` exists; otherwise skipped with a line in the session's start log. See Q8 |

`HTTP_PROXY`, `HTTPS_PROXY` (`http://127.0.0.1:<mitm port>`) and `NO_PROXY=localhost,127.0.0.1,::1` are set in the environment of the tmux server (§3.5), as `start-mitm.sh` does. The runner does not source `start-mitm.sh`: the daemon half is the container, the environment half is Go. To keep one copy of the variable list, `start-mitm.sh` is split in row 20e into `mitm-env.sh` (what it exports, shared) and the existing start; the hosted and container path source both.

### 3.5 What `entrypoint.sh` did, as the runner does it: `host.start`

`host.start` replaces `container.start` for a host session. It does, in order, and returns when the last is ready (the same moment the container's "Container ready." line marks):

1. Preflight of the session's own needs (the agent user, `/workspace`, the ports, the kit).
2. The kit (§3.2), the CA and the mitm container (§3.4).
3. The environment file, `0600` root, from the payload's `env` (which carries the session's secrets, as `container.start`'s does, and is never logged) plus `PATH`, `HOME`, `LANG`, `TMUX_TMPDIR=/dev/shm/tmux`, the proxy and CA variables and the five service ports (`TTYD_PORT`, `VIEW_PORT`, `WATCHER_PORT`, `UPLOAD_PORT`, `VSCODE_PORT`).
4. **The services and the tmux session, run as the agent user** by the kit's `host-session.sh`, which is the body of `docker/base/entrypoint.sh` from "Setup workspace" to "Container ready", moved into a shared script (`/opt/aixle/session.sh`) that both `entrypoint.sh` and the host runner call. What differs is parameterised, not forked: no `/proc/1/fd/1` (the pane sink is `tee -a /tmp/terminal_output.log` only, still behind `redact-stream.py`), and **every service listens on `127.0.0.1`** (ttyd `-i 127.0.0.1`, openvscode-server `--host 127.0.0.1`, and a `WATCHER_HOST` the watcher gains). In a container they listen on all interfaces of a private namespace; on a workspace's network that would hand a writable terminal (`ttyd -W`, no password) to the whole subnet.
5. `HOME`-relative state the images pre-made is created: `~/.config`, `/workspace/repo`, `/workspace/outputs`, the IDE's settings.

The agent's shell is a **login shell** (`bash -l`) so `/etc/profile.d` reaches it, which is how a template's system-wide `nvm`, `pyenv` or `JAVA_HOME` arrives. `exec` ops run through the same shell wrapper with the same environment file, as `docker exec` inherits the container's.

Supervision: the runner starts the services in a systemd transient scope per session (`systemd-run --scope --uid=<agent> -p KillMode=control-group`), so one `systemctl stop` ends every process of the session, including daemons the agent started. It is the host's equivalent of removing the container.

### 3.6 Tunnel: ttyd, the IDE and the watcher

The services listen on loopback with the ports of `Runners::Tunnel.ports` (§3.4), and the runner serves exactly those five for exactly the session the payload names (`runner-relay.md` §3.3). The tunnel's `Dialer` for `network: host` (the host runner dials `127.0.0.1:<port>`) is used unchanged: host mode adds a third value to the dial selection, "direct loopback", which is the `network: host` branch with no container behind it. No sidecar, no `dial.sock`. The relay, `terminal-auth` and the browser side do not change.

**The callback proxy** is the host runner's own listener on `127.0.0.1:<proxy port>` (the `network: host` branch of §6.9.3, built in 8b), not a sidecar container. The sidecar existed to keep the environment credential out of the agent's container; on the host the credential is in a root process's memory and the agent runs as a non-root user. Alex's text lists the callback proxy among the services that stay in containers: this is a deviation with a reason, and Q5 asks for confirmation. `ContainerRuntime::RunnerRuntime#callback_url` treats a host session as `network: host`.

### 3.7 Delivering the machine: install, users, preflight

The runner of a Coder workspace is installed by `machine-install.sh` over `SshRunner` (`runner-coder.md` §8.2). For a host runner:

- `machine-install.sh` gets `--host-sessions`, which `CoderAdapter#inject_bootstrap` passes when the runner's `execution_mode` is `host`. It runs `aixle-runner service install --host-sessions`: the agent users of §3.3 (the table is compiled into the runner from the registry by a generator in the runner's build, tested against `config/agent_runtimes.json`), `/workspace` (owned by uid 1001, mode 0755), `/var/log/mitm`, `/opt/aixle/kits`, and **a unit that runs as root** (Q2).
- **Why root.** Starting a process as another user, killing a user's processes, creating a user and `systemd-run --uid` all need it. A root-owned narrow sudo helper would be a second binary to keep in step with self-update, and it would be bypassed by the `docker` group membership the runner already needs, which is root-equivalent (`runner-coder.md` §8.3). Cost: the runner's state directory is root's, and the runner's attack surface is that of a root service; what protects the credential from the agent is the agent being a non-root user, with the state directory 0700.
- **The preflight** (`runner/internal/preflight`, one more block of `facts.host`, reported at `register` and every `check-in`): `systemd` and `systemd-run`, `tmux` is not required (the kit's), `bash`, `tar`, `git`, `curl` (the cloud-role helpers call it, §3.9), `python3` 3.8 or later (the redaction filter, §3.5; see Q8), uid 1001 free or ours, `/workspace` absent or ours, the free space for a kit (a constant, the kit measured in 20b), and Docker as today. A failed check fails the environment with the reason as any preflight does, and the workspace is deleted (`runner-coder.md` §8.4).
- **A runner older than the host protocol** is refused for a host runner by `CoderAdapter#launch_refusal` (a `Runners::Release` minimum), as a version below `min_version` is.

### 3.8 The redaction of the pane log

The pane log is redacted where it is written, as in the container: `tmux pipe-pane` through `redact-stream.py | tee -a /tmp/terminal_output.log`, both from the kit, run as the agent user. The log file, `/tmp/terminal_output.log`, is where `BaseRuntime#container_logs` and the collectors read it, so no platform path changes. `/proc/1/fd/1` has no counterpart (no cluster log stack on a workspace). The filter's failure falls back to the bare `tee`, as in the entrypoint, with the same warning line. `AIXLE_REDACT_*` inputs and the session's secret list reach the filter the way they do now, through the environment file.

### 3.9 The cloud-role helpers

PR #1006 writes `aixle-aws-creds`, `aixle-google-token` and `aixle-azure-token` into `/workspace/.aixle/bin` at step start, through `runtime.write_file(..., uid:)` (`CloudRoleHelpers.install!`). **That needs no change**: `write_file` is a runner op, the host backend writes the file and maps the uid (§3.3), and `/workspace/.aixle/bin` is in the session's workspace on the host. The environment variables (`AIXLE_CLOUD_CREDENTIALS_URL`, `AIXLE_CLOUD_KEY`, `SESSION_ID`) travel in `env` and the proxy URL is the loopback listener of §3.6. The old text's `aixle-runner` subcommands for the helpers, written because "the template may lack `curl`", are **not built**: `curl` is a preflight requirement (§3.7), the same one the scripts have in the image. Revisit if a template turns up with no `curl` and no way to add it (§9).

The other worry of the old text, "no `[default]` AWS profile which the machine's own credentials would shadow", is answered by §3.3: the agent user's `~/.aws` is its own and starts empty. `AwsOidc::SessionSetup` and `claude_code_adapter`'s `~/.aws/config` write behave as in a container.

### 3.10 The toolcache session kits and prototype P2

**Toolcache kits: moved out, explicitly.** They were designed for revision 3's `native` mode (`DESIGN.md` §6.8, `toolcache.ensure`), to give a CLI-on-host a pre-built toolchain. In `host` mode the template is the toolchain: the customer installs what the agent needs in the template, which is the point of the mode. A kit service that downloads toolchains would be a second package manager on a customer's machine. `toolcache.ensure` stays removed (`DESIGN.md` §6.4). Reinstate it only if a customer shows a toolchain that a template cannot carry.

**P2 (usage parity for a CLI on the host): included, as the second check of row 20b**, and its result gates 20e. The path under test is `mitmdump` in a container writing to `/var/log/mitm/http.log` (the path the adapters read, `Agents::BaseAdapter::MITM_LOG_PATH`), `http2-logger.js` loaded in the host CLI through `NODE_OPTIONS`, and the redaction of both. Pass: for each of the eight runtimes, a session that makes one model call produces the same fields in the MITM log as the same call in container mode, and `cursor_cli` and `grok`, whose usage is read from that log, report tokens. `NODE_OPTIONS=--require <kit>/opt/mitm/http2-logger.js` is exported with the other variables (§3.4); the CLIs that are not Node ignore it, as they do in the image. The log file is created by the runner mode 0666 so both the root container and the agent user append to it.

## 4. Fitting host mode to what was built after the old text

### 4.1 Warm environments (row 28, `runner-coder.md` §18): what a scrub and a reset clean

`reuse` and `reset` apply to host mode (Q4; the old `DESIGN.md` §7.1 line "`reset` is not offered in host mode" is dropped, because `reset` is the default of every new `coder` runner, §18.1, and a runner form that flipped to `host` could not keep its default). The ops are `env.scrub` and `env.reset`, with the payload field **`execution_mode`** (`container` by default), set from the session's frozen mode. The runner's host handler selects by it, since after `host.stop` there is no marker to read. `Runners::Adapters::Cleaning` (§18.3) is unchanged: it sends the ops and reads their results.

By ownership, never by enumeration, as in §7.2, the unit being the agent users and the paths below:

| | Host `env.scrub` | Host `env.reset` |
| --- | --- | --- |
| The session's processes | Stop the session's scope; then kill every process of uid 1001 (`pkill -KILL -u 1001`, repeated until `pgrep -u 1001` is empty) | the same |
| The mitm container | Removed by label, then checked | the same |
| The agent user's home | The home contents are removed and the skeleton restored, for every agent user (they share a uid; none is the session's alone) | the same |
| `/tmp`, `/dev/shm/tmux`, `/var/log/mitm` | Files owned by uid 1001 are removed (`find … -user 1001`: an owner, not a walk of the disk), `/var/log/mitm` emptied | the same |
| `/workspace/outputs`, `/workspace/.aixle` | Emptied | Removed with everything under `/workspace` |
| `/workspace/repo` and the checkouts | **Kept** (this is what `reuse` keeps; the checkout script of §7.2 never trusts a kept clone's config) | **Wiped** |
| The kit, pulled images | Kept | Kept |
| The session directory and CA (`/var/lib/aixle-runner/host/<key>`) | Removed | Removed |
| Docker objects the agent made (`docker compose up`: containers, networks, volumes) | Removed if they were created **after the session's start**: `host.start` records the IDs of containers, networks and volumes that exist; the scrub removes those that appeared since and are not Aixle's (`aixle.com/*`). Images stay | the same |

The last row is Q3: a compose database that survives into the next session's workspace is a leak between sessions, and the scrub's promise is that a session never sees what the one before left. The snapshot is taken by the runner and kept in its state; a runner restart reads it back.

**What is outside the guarantee, said plainly.** The agent user is in the `docker` group (that is what lets it `docker compose up`, Q3), which is root on the machine. An agent that wants to leave a file outside every path above can. This is the cost of the mode and the reason for Alex's decision that the workspace is the unit of isolation: `fresh` deletes the workspace and is the policy for a customer who needs the guarantee. The runner form and the user guide say so next to the three policies.

**A failed host reset** takes the same path as a container one on `coder` (§18.3): `mark_failed`, `begin_teardown`, the workspace deleted. The workspace is the unit, so the Rebuild escalation is the right last step, and no code of the escalation changes.

**Warm means heard** is unchanged (§18.2). The environment of a host runner is warm only if the runner service is heard and the preflight still passes, which `check_in` re-reads; a workspace that lost its agent users (a template rebuilt in place, which §18.4 says never happens) fails its next `host.start` with `host_not_ready`, and the launch fails by the existing path (§11).

### 4.2 A runner per workflow step (#289)

Nothing to build. The mode is a property of the runner a session resolved to (`Runners::Resolver`, frozen to `terminal_sessions.execution_mode` at create). A run whose steps name different runners runs each step in the mode of its own runner; a step in `host` mode on a runner that two steps reach in turn finds the environment warm and scrubbed in between. Two points the tests cover (§7): a step's runner may be `host` while the run's is `container`, and the `Runners::Selection` refusals (interactive, capabilities) read the runner's mode, not the run's.

### 4.3 The cloud-role helpers as PR #1006 ships them

See §3.9. The one new requirement is that `/workspace/.aixle/bin` is on a path the agent user can execute: the host backend creates `/workspace` mode 0755 owned by uid 1001, and the scrub empties `.aixle` (§4.1), so the helpers are written again by each session's start, as they are in a container.

## 5. Where the second execution path forks

The principle: **fork once, in the runner, behind the ops that already exist.** The platform adds a mode, two ops and a few payload fields.

### 5.1 `BaseRuntime` primitives (`app/services/container_runtime/runner_runtime.rb`)

| Primitive | Host session |
| --- | --- |
| `pull_image` | No-op, as on a runner today. The runner pulls inside `host.start` |
| `create_container` | Sends **`host.start`** instead of `container.start`, with `{image, cli_version, cli_source, env, user, home, uid, ports, mitm_port, proxy_port, tunnel}`. `Runners::HostMode` (new, `app/services/runners/host_mode.rb`) builds the payload and the ports and holds the agent-user table, so `RunnerRuntime` has one branch on `session.execution_mode`, not a type check (`runner-layers.md` §3: the branch is on the frozen mode of the session, not on the runner's type) |
| `start_container`, `wait_for_ready` | Unchanged: `status` until running |
| `exec`, `exec!`, `write_file`, `read_file`, `read_file_result`, `container_status`, `container_logs` | **Unchanged on the platform.** The ops keep their names and payloads. The runner's handlers pick the host backend (§5.2) |
| `stop_container`, `cleanup_session` | `host.stop` instead of `container.stop`, then `env.scrub` / `env.reset` with `execution_mode: "host"` |
| `callback_url(s)` | The loopback listener of `Runners::HostMode.ports` (the `network: host` answer). `ContainerRuntime::CallbackUrls` is unchanged |
| `session_identity`, `session_absent?`, `cleanup_ready?`, `transient_error?` | Unchanged |
| `list_session_resources`, `delete_session_resource` | Unchanged (a runner has none) |

The strategy (`AgentBaseStrategy`) keeps building the spec. For a host session `RunnerRuntime#create_container` ignores what is container-only in it (`host_config`, `exposed_ports`, the Traefik labels, `working_dir`): they are ignored for every runner session today, `runner_image` already replaces the image. Nothing in the strategies branches on the mode. Where a strategy sends tmux commands by `exec` (`send_tmux_command`), they run on the host through the host backend with `TMUX_TMPDIR` from the environment file.

### 5.2 The runner (Go): `runner/internal/host`, a second backend beside `runner/internal/docker`

`docker.Environment.Handlers()` is a map of op name to handler. The runner's `machine` loop gets the handlers of both backends. Each session op (`exec`, `write_file`, `read_file`, `batch`, `status`, `logs`) is wrapped by a dispatcher that reads **the marker the environment keeps** (`host-session.json` in the state directory, written by `host.start` before it returns, holding the session id, the agent user and the session directory) and calls the host handler when the marker names the op's session, the Docker handler otherwise. The `session_mismatch`, `no_session_container`, `interrupted`, journal and cap rules (1 MiB per stream, `timeout -k 5`, one symlink followed) are the same functions, parameterised over a small interface:

```
type SessionBackend interface {
    Exec(ctx, session, ExecPayload) Result
    WriteFile(ctx, session, WriteFilePayload) Result
    ReadFile(ctx, session, ReadFilePayload) Result
    Status(ctx, session) Result
    Logs(ctx, session, LogsPayload) Result
}
```

so `Batch` is written once. `docker.Environment` is refactored to satisfy it with no change of behaviour (the existing Go suites are the check). `host.Backend` implements it: `exec` through the session's scope wrapper (`systemd-run --scope --uid` with the environment file, no TTY, stdin written and closed), files with `os` calls and `chown` to the mapped user, `status` from the scope's state and the tmux session's existence (`running`, `terminated` with the agent's exit code read from the pane's `remain-on-exit` status, `missing`), `logs` the tail of `/tmp/terminal_output.log`.

New ops: `host.start`, `host.stop` (`PROTOCOL.md` §6, a protocol minor addition that `[N-1, N]` support absorbs, `DESIGN.md` §14.4), and the `execution_mode` field of `env.scrub` and `env.reset`. `host.stop` stops the scope, the mitm container, and keeps the agent's files for the output collection that `before_cleanup` does by `read_file` before the scrub, as `container.stop` keeps a stopped container's layer.

### 5.3 The tunnel, usage accounting, the relay

- **Tunnel:** §3.6; `runner/internal/docker/tunnel.go`'s dial selection moves to a small `tunnel.Dialer` choice made by the marker (`bridge` sidecar, `network: host`, `host`). `Runners::Tunnel.ports` is unchanged and `Runners::HostMode.ports` extends it.
- **Usage accounting:** unchanged on the platform; P2 (§3.10) checks that the log it reads is written. `Agents::*#collect_artifacts` read `/var/log/mitm/http.log` by `read_file`, which the host backend serves.
- **The relay service** (`runner-relay/`): unchanged.
- **Health, observe, `ContactLoss`:** unchanged. They read the machine, not the mode.

### 5.4 Test matrix this adds

| Area | Container mode today | Added for `host` |
| --- | --- | --- |
| Runner session ops | `internal/docker` suites with a fake daemon, `realdocker_test.go` | The same contract suite run over both backends (§7), and a `realhost_test.go` behind a build tag, run in CI on a container with systemd |
| `host.start` / `host.stop`, scrub, reset | `container_test.go`, `scrub_test.go` | New suites, the real-OS ones tagged as above |
| Protocol | `fixtures/v1/ops/container_start.json` | `host_start.json`, `host_stop.json`, scrub and reset with `execution_mode` |
| Platform runtime | `runner_runtime_test.rb`, `runner_session_launch_test.rb` | The same scenarios with a host session against `Runners::Testing`'s fake runner; the mode frozen on the session |
| Config schema | `config_schema_test.rb` | The new keys, the cross-key refusals, `manual` refusing `execution_mode` |
| Cleaning and adapters | `cleaning_test.rb`, coder adapter tests | A host session's release by each policy, a mode change retiring idle environments |
| Staging | §12.4, §12.5 | §12.6 (new, row 20h) |

## 6. Data model changes

- `terminal_sessions.execution_mode`: `string`, nullable, no default, no backfill. `enumerize` with `container`, `host` on the model, `null` meaning container or hosted. A check constraint: not null only when `runner_id` is not null.
- No change to `runners` (`execution_mode` and `host.cli_source` are `config` keys) or to `runner_environments`.
- The check-in's `facts.host` is a jsonb sub-key of the existing `facts`.
- No new table.

## 7. Testing approach

Conventions of each area apply: Minitest and FactoryBot with no fixtures and sequences in factories on the platform; the Go module's table tests, fixtures and `//go:build realhost`-style tagged integration tests in `runner/`; frontend tests with the repository's runner (the form is generated from `configSchema`).

- **Runner, contract suite over both backends.** One test file that runs the session-op cases of `session_test.go` (output caps, `exec_timeout`, a symlinked file, the 1 MiB read cap, `batch` stopping at the first failure, `session_mismatch`, `no_session_container`, the `interrupted` redelivery) against `docker` and `host` backends through `SessionBackend`. A divergence between the two is a failing test. This is the answer to "a second implementation and a second test matrix" of the old text: one matrix, two columns.
- **Runner, host.** Table tests with an injected command runner for `host.start` (the order of §3.5, the env file's mode, no secret in a log line), the port check, the kit (a fake `docker cp`, the digest key, the atomic rename, a half-extracted directory), the CA's files, and the scrub's ownership rules (only uid 1001's files, only after-snapshot Docker objects). The real-OS suite starts a session on a CI container with systemd and a pre-made user.
- **Protocol fixtures** for the new ops and fields in the JSON format of `runner/protocol/fixtures/README.md`, run by the Go conformance test.
- **Platform.** `ConfigSchema` (§3.1), the frozen session mode, `RunnerRuntime` for a host session (the op sequence, the payload, the cleanup ops carrying `execution_mode`), `Core::Management.update` retiring idle environments on a mode change, `Runners::HostMode.ports` (no collisions in the derived range), the layering test (`test/services/runners/layering_test.rb`) staying green. `RuntimeTransactionGuard` applies as it does to any runtime call.
- **Frontend:** the form shows `execution_mode` for `coder` only, hides the container options in host mode, and shows the server's errors at their fields.
- **Security tests:** a `host.start` log never contains a value of `env`; the CA's private key is not readable by uid 1001; the services listen on loopback only (`ss -ltn` in the real-OS suite).

Each row of §8 names the staging check it needs.

## 8. Implementation steps: the split of row 20

Each row is cut when the one before it has merged, against the code as it is then (`DESIGN.md` §15). All rows are behind `external_runners`; from 20f also behind `external_runners_host`. **The keys are not declared before 20f** (§2.7: a key is declared when what it controls is built), so rows 20b to 20e have no setting; their staging checks drive the runner by a test-only payload (`aixle-runner` flags and the fake-runner scenarios), and 20f is the first row with an end-to-end session from the console. The runner (Go) is released in its own lane, `runner-v*` (`DESIGN.md` §14.2); each Go row ends with a runner release and a pin.

| Row | Delivers | Tests | Staging check on a Coder workspace |
| --- | --- | --- | --- |
| **20b** Prototype | **No product code.** Throwaway scripts attached to the task, results written into this document (§11). **(1) The kit:** for all eight runtimes, `docker create` + `docker cp` of the §3.2 path list onto a workspace, then run `<cli> --version`, `tmux -V` (3.6+), `ttyd --version`, the watcher, openvscode-server and the redaction filter as the agent user. Templates: Amazon Linux 2023 (row 14's), Ubuntu 22.04 and 24.04. Pass: every piece runs on all three, or a named fallback (a static `tmux`, the host's `tmux`, a Go port of the filter) is chosen per piece. Also measured: the kit's size, the extraction time cold and warm. **(2) P2:** a CA generated outside mitmproxy accepted by `mitmdump`; `mitmdump` in a `--network host` container; the three stores; `http2-logger.js` in the host CLI; the log read through the adapters' path; the redaction. Pass: §3.10. **(3)** the `loginctl`/`systemd-run --scope --uid` supervision and the scrub's kill loop on the three templates. **(4)** `docker compose up` as the agent user, and the snapshot diff of §4.1 | None. The deliverable is the results table and the decision per piece | Is the staging check. Needs a workspace of each template and the eight runtimes' credentials. The results gate 20d, 20e and 20f |
| **20c** The machine | `machine-install.sh --host-sessions` and `aixle-runner service install --host-sessions` (agent users from the registry, `/workspace`, `/var/log/mitm`, `/opt/aixle/kits`, the root unit), the `facts.host` preflight, `CoderAdapter#inject_bootstrap` passing the flag by a `Runners::HostMode.install?(runner)` that 20f makes read the config (until then false), `CoderAdapter#launch_refusal` for an old runner. The generator that compiles the user table from `config/agent_runtimes.json` and its test | Go: `service install` against a temp root (the existing `service` suites), preflight table tests. Ruby: `MachineInstallScript` golden test for the flag, the adapter's refusal. The generator test fails when a runtime is added to the registry without a user | A workspace per template, installed by hand with the flag: users exist with uid 1001, `/workspace` is right, the unit runs as root, the check-in carries `facts.host`, a failed preflight (uid 1001 taken) fails the environment with its reason. A container-mode runner on the same template is unaffected |
| **20d** The host backend | `runner/internal/host` and the `SessionBackend` refactor of `internal/docker` (no change of behaviour). `host.start` up to step 1 and 3 of §3.5 (marker, env file, tmux session with the agent's shell, no services yet), `host.stop`, the session ops over the host backend, the uid map, host `env.scrub` / `env.reset` with the Docker-object snapshot. `PROTOCOL.md` §6, fixtures, the `execution_mode` field | The contract suite over both backends, host table tests, `realhost`, fixtures. The existing Docker suites unchanged | Driven by a script that enqueues ops through `Runners::Testing` on staging, the Rails console of the staging task or `aixle-runner` test flags: exec, files in `/workspace` and `~`, a scrub that empties the agent's home and leaves a checkout, a reset that wipes it, a stray container made by the agent removed |
| **20e** Services and MITM | The kit (`kit.json`, `docker cp` extraction, digest cache, GC), the CA, the mitm container, the three stores, `host-session.sh` (the shared script split out of `entrypoint.sh`, with `mitm-env.sh` split out of `start-mitm.sh`, both containers' images rebuilt and the hosted and container paths checked), loopback binds (`WATCHER_HOST`), ttyd twice, IDE, watcher, the pane pipe and redaction, the tunnel's direct dial, `Runners::HostMode.ports`, `cli_source` handling in the runner. Fallbacks chosen by 20b | Table tests for the kit and CA, a shell test of `host-session.sh` in both modes (the container's entrypoint still ends in "Container ready"), `ss`-based loopback test, the tunnel dial test. **The image tests of `docker/base`** run, because the entrypoint changed | The full session on a workspace driven by the test payload: each of the eight runtimes starts, the terminal and IDE open through the tunnel (16g's path), usage is read for `cursor_cli` and `grok`, the redaction hides a planted secret in `terminal_output.log`, a container-mode session on the same image still works |
| **20f** The platform path and the keys | `execution_mode` and `host.cli_source` in `ConfigSchema` with the `applies_when` rule, `coder` only; the flag `external_runners_host`; `terminal_sessions.execution_mode` and its migration; `RunnerRuntime` branches and `Runners::HostMode`; `host.stop` and the cleanup ops carrying the mode; the retire hook on a mode change; `template` for `cli_source`; `callback_url` for host sessions; the policies (`reset` kept, the §7.1 note dropped) | The platform tests of §7; `layering_test`; the existing runner suites unchanged | **The first end-to-end run from the console**: a host runner is created, a session runs, `docker compose up` works for the agent, a `reuse` scrub keeps the checkout, a `reset` wipes it, a changed mode retires the idle environment, a `manual` runner refuses the key, a step with its own runner (#289) runs in host mode in a run whose runner is container |
| **20g** The form, the page, the docs | The form (the key and `cli_source` for `coder` behind the flag, the container options hidden, the lines about the guarantee next to the policies), the runner page (the mode, the kit and the CLI version found against the pin), the user guide and its portal mirror (what host mode is, what the template must have: systemd, curl, git, python3, Docker, uid 1001 free; the isolation cost; `fresh` for a guarantee), `docs/architecture/runtime-layers.md`, DESIGN.md's built-state notes | Frontend tests for the form and page, the user-guide mirror pair check | A person fills the form on staging and reads the guide: the lines match what 20f does |
| **20h** QA run (§12.6) | The run, like row 18: a checklist on a staging Coder workspace of each template with the eight runtimes, recorded in §15; the first named company gets the flag after it passes | The QA's own | Is the staging check |

**Order and parallelism.** 20b first. 20c and 20d do not depend on each other and may be cut in either order; 20e needs both; 20f needs 20d and 20e's protocol (it may be cut while 20e is in review). 20g follows 20f. 20h is the last.

**What breaks for companies on `external_runners` today.** Nothing is identified. 20e changes `entrypoint.sh` and `start-mitm.sh`, which hosted pods and container-mode sessions run: its pull request states it and its staging check includes a hosted session and a container-mode runner session. 20d refactors `internal/docker` behind an interface with no behaviour change.

## 9. Edge cases and risks

| Case | Harm | Decision |
| --- | --- | --- |
| The kit's binaries do not run on the template (glibc, libevent) | H2, likely on some templates | The reason for row 20b: per-piece fallback chosen before 20d is cut. A `host.start` that cannot run a kit piece fails with `kit_unusable` and the piece's name; no half-started session |
| uid 1001 is taken by a template user | H2, sometimes | The preflight at install fails the environment with the user's name (§3.7). No remap |
| `/workspace` exists on the template and is not empty | H2, rare | The preflight refuses unless it is ours (a marker file). No takeover |
| A service listens on all interfaces by mistake | H1 | Tests assert loopback only (§7). The ports are not opened on the machine's interfaces by anything the runner does |
| The agent, in the `docker` group, reaches outside Aixle's paths | H1 for the customer, accepted | Alex's decision; `fresh` is the guarantee; the form and guide say it (§4.1) |
| A compose stack the agent leaves running | H3 | The snapshot diff removes it at scrub (§4.1). Stack volumes the agent created are removed too |
| The runner is root and has the agent's input in `exec` | H1 | The payload is run through the wrapper that drops to the mapped user before `exec`; no `exec` runs as root unless the payload's `user` is `root`, which the platform sends only for what it sends in a container (the write of `/etc` files by `SessionContextService`, if any: the implementation lists them and the contract suite covers each) |
| The mitm container is not up when the CLI starts | H2 | `host.start` waits for the port (5 s, as `start-mitm.sh`) and fails `mitm_not_ready` rather than starting a CLI that cannot log |
| A session's secrets in the environment file | H1 | 0600 root, removed at `host.stop`'s end and again by the scrub; never logged; the runner's journal drops results as for container ops (§6.8) |
| Two runtimes on one `reuse`d workspace | H3 | One uid; each runtime's home is wiped by the scrub for all users (§4.1), so none is left for the next |
| Warm workspace whose template was rebuilt in place | H3 | Not possible: §18.4. A missing user fails the next start with `host_not_ready` |
| Disk: kits (several hundred MiB each with the IDE) | H3 | Two newest per runtime kept; the preflight reports free space for information only, as the disk figure does elsewhere (`add-machine.md` §3.3) |
| `template` CLI differs from the pin | H3 | Shown, not refused (§3.2) |
| IDE and terminal on loopback are reachable by the workspace's other users | H3, accepted | The workspace is single-tenant; the tunnel's `terminal-auth` guards the browser side |

## 10. Decisions and assumptions, and questions for Alex

### Decisions, with their source

| # | Decision | Source |
| --- | --- | --- |
| D1 | Coder only, one session per workspace, workspace is the unit of isolation, no per-session OS user, container mode default, `config.execution_mode` | Alex, 2026-11-06 (`DESIGN.md` §6.8, §15 row 20); task #324 |
| D2 | The platform's session path does not fork; the runner's handlers do, behind the existing op names | Repository: `RunnerRuntime` only enqueues ops (§6.4, `runner_runtime.rb`); `docker.Environment.Handlers()` |
| D3 | `host.start` / `host.stop` are new ops; `env.scrub` / `env.reset` carry `execution_mode`; protocol minor addition | `DESIGN.md` §14.4 (`[N-1, N]` support); §6.4 (`session.start`/`stop` are reserved for the strategy's tmux launch and are not reused) |
| D4 | The mode is frozen per session in `terminal_sessions.execution_mode` | `DESIGN.md` §2.4 (`runner_id` is frozen the same way); `runner-coder.md` §18.5 (a config change must not change a running session's cleaning) |
| D5 | A changed `execution_mode` retires idle environments with the existing `retire_idle_environments!` | `runner-coder.md` §18.5 |
| D6 | The kit is extracted from the stock image by `docker create` + `docker cp`; services always from the kit; `cli_source` is about the CLI only | Task #324 and `DESIGN.md` §6.8 (prototype first, reuse the pins, no second publish lane); §16 |
| D7 | The CA is generated by the host runner and the key stays in a root-only directory | Task #324; `DESIGN.md` §6.8 |
| D8 | The system CA store is never appended to on the host | The Debian store is the container's own; the machine's is not ours (`start-mitm.sh` appends only when writable) |
| D9 | Every host service binds `127.0.0.1` | Repository: `entrypoint.sh` binds all interfaces, and `ttyd -W` has no password; a workspace is on a customer's network |
| D10 | The tunnel uses the `network: host` dial; no sidecar | `runner-relay.md` §3.3 |
| D11 | `entrypoint.sh`'s session part becomes a shared script called by both modes | Repository: avoids a second copy that drifts; §2 alternatives |
| D12 | Cloud-role helpers need no change; `curl` is a preflight requirement; no `aixle-runner` subcommands | PR #1006 (`CloudRoleHelpers.install!` writes through `write_file`); `docker/base/cloud/*` |
| D13 | Toolcache kits are moved out; P2 is included as part of 20b | Task #324 asks for one or the other, explicitly; §3.10 |
| D14 | `reuse` and `reset` apply to host mode | `runner-coder.md` §18.1, §18.8 (`reset` is the default of a new `coder` runner). This changes the old `DESIGN.md` §7.1 line, see Q4 |
| D15 | Rows 20b to 20h, the keys declared in 20f behind `external_runners_host` | `DESIGN.md` §2.7 ("keys are declared when what they control is built"), §12.1 (`external_runners_kubernetes` as precedent) |

### Questions for Alex

Each has a recommendation, and the design above is written on the recommendations. Where Alex picks another option, the section named changes.

| # | Question | Options | Recommendation | Changes if not |
| --- | --- | --- | --- | --- |
| **Q1** | Which OS identity does the agent run as? | (a) A fixed user per runtime, named and homed as the image's, all with uid 1001. (b) The workspace's login user. (c) One user `aixle-agent` with symlinks for the images' home paths | **(a).** No platform change to paths, a home the scrub owns, no shadowing by the machine's credentials. Cost: tools installed under the workspace user's home are not visible; `host.user` is the later answer (§9, deferred) | (b): the scrub would track every file it wrote, the adapters need a home indirection in the runtime, `[default]` AWS shadowing returns. Large. (c): symlink hacks; smaller than (b) |
| **Q2** | Does the runner run as root in host mode? | (a) Root unit. (b) The `aixle-runner` user plus a sudo helper | **(a).** Docker-group membership is already root-equivalent (`runner-coder.md` §8.3); a helper is one more binary to update | (b): add the helper and its self-update to 20c; the scrub and `host.start` call it |
| **Q3** | Does the agent get Docker, and does the scrub remove what it made? | (a) Yes to both. (b) Docker yes, scrub leaves it (`fresh` is the answer). (c) A `host.docker` key to turn Docker off | **(a)**: `docker compose up` is the reason for the mode, and a database left from session to session is a leak | (b): drop the snapshot and the last row of §4.1. (c): one more key and a user-group change |
| **Q4** | `reset` in host mode (the old §7.1 says it is not offered) | (a) Offer it. (b) `reuse` and `fresh` only; host runners default to `reuse`, not `reset` | **(a).** It is the default of every new `coder` runner (§18.1); a runner whose default is invalid in one mode is a form trap. It wipes `/workspace` and the agent homes | (b): the schema rejects `reset` with host and the form defaults to `reuse` for it, against Alex's rule that a new `coder` runner defaults to `reset` |
| **Q5** | The callback proxy in host mode | (a) The host runner's own loopback listener (the `network: host` code, no sidecar). (b) The sidecar container with host networking, as Alex's text lists the proxy among the container services | **(a).** The sidecar's job, keeping the credential out of the agent's container, is done by the agent being non-root. One fewer container per session | (b): 20e starts the sidecar with `--network host`; the loopback dial stays |
| **Q6** | `host.cli_source: template`: build it in this task, and refuse or warn on a version that differs from the pin? | (a) Build it in 20f, warn only. (b) Build it, refuse a different version. (c) Declare only `managed` now | **(a).** The task lists both values; a refusal makes `template` unusable while a template's CLI is updated by its owner. The managed kit's pin check is also a warning (§3.2) | (b): a `cli_version_mismatch` refusal at `host.start`. (c): `template` joins `later` and the row 20f is smaller |
| **Q7** | A new flag `external_runners_host` | (a) A new flag. (b) The existing `external_runners` override | **(a).** Companies that have `external_runners` for `manual` or container `coder` must not see host mode until 20h passes. `DESIGN.md` §12.2's phase-7 line already says the option appears "for companies with the override" and is ambiguous | (b): no flag; the first named company is the whole of `external_runners` |
| **Q8** | The template's own tools the mode relies on: `python3`, `curl`, `certutil` | (a) Preflight requires `python3` and `curl`; `certutil` optional (Chromium trust is skipped with a line). (b) A Go port of the redaction filter, so `python3` is not needed | **(a).** One redaction implementation (`aixle_redact.py`, with a parity test against the JS one), and a template for a dev machine has `python3`. Revisit after 20b shows what the three templates have | (b): a Go filter with a parity test against `aixle_redact.py` fixtures, in 20e |

## 11. Prototype results

Filled in by row 20b. Until then nothing in §3.2 about whether the kit runs on a template, and nothing in §3.4 about `mitmdump` accepting a CA made by the runner, is established.

## 12. Deferred, and what to check

- **`host.user`** (a runner key naming an existing workspace user), for a customer whose tools live under the login user's home. Settled by the first such customer (Q1).
- **`host.docker`** to take Docker access away (Q3, option c).
- **`manual`, Kubernetes, the relay takeover:** out of scope, as the task says. If `host` ever comes to `manual`, §3.3 and §4.1 are the parts that change (a machine we do not own needs the per-session OS user of the old §7.2 text, which this design removes from the plan).
- **A Go port of the cloud-role helpers**, if a template with no `curl` appears (§3.9).
- **More than one session per workspace in host mode:** needs one user per session, per-session ports registries and a per-session scrub. Not planned.
- **Windows and macOS workspaces, workspaces with no systemd:** refused by the preflight.
- **NSS trust on hosts without `certutil`:** Q8.
- **Kit garbage collection beyond "two newest per runtime":** when disks fill.
- **The staging measurement of a host session's start time**, against the container's 2 min 21 s of row 18 and the warm figure of §18.9: recorded by 20h. The kit's first extraction is the part to watch.
