# The Go runner relay service: the interactive tunnel, and the home of the runner's long-held connections

**Status:** accepted (task #253, "Runners 16a"), revised after Alex's review of PR #796 (2026-11-19). Rows 16b–16f of §13 are built (#815, #818, #821, #828, #276) and 16g (#277) lifted the interactive refusal in `Runners::Selection` (its staging validation is the QA of #277); of the takeover, rows 24, 25 and 26 are built (row 24 is designed in §10.2.1 to §10.2.6 and §13, task #331; row 26 is designed in §10.4 and cut into 26a to 26e, task #356) and row 27 is deferred. The `runner-gateway` process and deployment are gone: the web app serves `/runner/v1/*`, and the relay's `stateless` role takes the ops long-poll and the callback proxy in front of it. **Round 2 (task #267, "Runners 16b", 2026-11-19):** §5.7 compares our own multiplexer with smux, yamux and SSH channels and recommends keeping §5 (own protocol); §5.8, §12, §13 and §13.1 are written for it. The build took our own protocol: `runner/protocol/tunnel` imports no third-party multiplexer.
**Naming (Alex, 2026-11-19):** the service is **`runner-relay`** everywhere: the directory `runner-relay/`, the binary `aixle-runner-relay`, the image and the Helm workload `runner-relay`, the variables `RUNNER_RELAY_*`, the metric prefix `runner_relay_`, the Redis channel `runner_relay` and the internal endpoints `/api/v1/internal/runner_relay/…`. It is not `runner-gateway`: that name belongs to the Rails deployment until row 26, and the Go service never becomes the whole gateway (the token checks, `Rack::Attack` and every short endpoint stay in Rails). In the text, "the relay" means this service.
**Parent:** [`DESIGN.md`](DESIGN.md) §6.9.5 (the tunnel) and §15 row 16. It refines §6.9.5 and
replaces row 16 with the rows 16b to 16g of §13 below, and adds the rows 24 to 26 for the
takeover.
**Baseline:** `origin/develop` @ `af7bfbf0`. The fixes of #252 (#255 to #261) are in: the runner's
HTTP/2 liveness ping (#256, PR #768) and the check-in before the callback proxies serve (#258,
PR #792). The design builds on both.

## 1. What is decided, and what this document decides

_A section number with `DESIGN.md` in front of it is the parent document's; a bare one is this document's._

Alex decided four things on 2026-11-15 (task #253). They are inputs here, not questions:

1. **The relay is a separate Go service,** built as the future home of every long-held runner
   connection: it waits for signals itself and calls Rails only with short requests.
2. **The browser is authorized as hosted containers are:** Traefik's `terminal-auth`
   ForwardAuth middleware calls `GET /api/v1/internal/ws_auth`. The relay sits behind that
   middleware and adds no browser authentication of its own.
3. **One replica at the start.** The multi-replica options are recorded with their costs (§11).
4. **The runner's entry point is the gateway's host,** with a new path, `/runner/v1/tunnel`,
   that the ingress routes to the service. Customers get no new outbound destination (`DESIGN.md` §9.5).

This document settles the rest, in this order: the service (§2), the runner's connection (§3),
the relay protocol (§4 to §6), the browser side (§7), signals (§8), the live terminal view
(§9), the takeover (§10), multi-replica (§11), testing (§12), the cut (§13), and the risks
and open choices (§14 to §16). Every choice that is not Alex's carries its options and their
costs, and the recommendation is marked **Recommended**.

**Where the wire is written.** The task asked for `runner/protocol/PROTOCOL.md` to describe the
relay protocol too. That file states that it describes "protocol `1` as the gateway implements it
today, and nothing it does not implement yet", and each endpoint adds its section in the task that
builds it. So the frames of §5 are specified here, as the contract the tasks are written against,
and each task that builds a piece writes that piece's `PROTOCOL.md` section with its fixtures
(§13). This design PR changes no file but this document, `DESIGN.md` and `docs/index.md`.

## 2. The service

### 2.1 Where it lives

A new top-level Go module, **`runner-relay/`**, with its own `go.mod`, `Dockerfile` and CI job, as
`docker/otlp-ingest/` and `runner/` are. It is platform code and ships with the platform: it is
**not** part of `runner/`, because `runner/` is extracted into `AixleHQ/aixle-runner` (`DESIGN.md` §14.1) and
customers must not receive the platform's service with it. **Decided (Alex, 2026-11-19).**

**Sharing protocol code with `aixle-runner`.** The two ends of the relay protocol must frame,
window and limit identically. Options:

| | A. One public Go package in `runner/`, imported by `runner-relay/` | B. Both in the `runner/` module | C. Two implementations, one set of fixtures |
| --- | --- | --- | --- |
| How | `runner/protocol/tunnel/` (stdlib and the WebSocket library only, no `internal/`). `runner-relay/go.mod` requires the runner module with `replace => ../runner` | `runner/cmd/aixle-runner-relay` | Each side codes the frames, both run `runner/protocol/fixtures/v1/tunnel/` |
| Drift | None: one codec and one flow-control implementation | None | Possible, caught by fixtures only |
| Extract of `runner/` (`DESIGN.md` §14.1) | The `replace` becomes a version of the extracted module; one line in `runner-relay/go.mod`, and the Docker build copies the package from the module cache instead of the repo | The platform's service leaves with the runner | Clean |
| CI | Two Go jobs, and a change in the package builds both | One job | Two jobs |

**Decided (Alex, 2026-11-19): A.** The multiplexer is the hard part (windows, fairness, reset races), and two
copies of it would be two sets of bugs. The package is a codec and a stream multiplexer over an
abstract message connection (`type Conn interface { ReadMessage; WriteMessage }`), so it needs no
HTTP and its tests need no network. The relay's Docker build context is the repository root, so
`COPY runner/protocol/tunnel` works while the replace is in place.

**WebSocket library:** `github.com/coder/websocket` (context-aware API, no global state, small).
`gorilla/websocket` is the alternative and would also do; the choice is a one-line detail for 16b,
both ends use the same one. The package's dependency rule (the standard library and this library only) holds under the recommended multiplexer; §5.7 says what changes if a multiplexer library is chosen instead.

### 2.2 Process and configuration

One binary, `runner-relay/cmd/aixle-runner-relay`, one process, one HTTP server (`:8080`) and one admin server
(`:9090`: `/healthz`, `/readyz`, `/metrics`, never routed by the ingress). Configuration is
environment variables only, read once at start; the service never reads `config/`, `app/` or
`Settings`, as `runner/` does not (`DESIGN.md` §14.1).

| Variable | Meaning | Default |
| --- | --- | --- |
| `RUNNER_RELAY_LISTEN`, `RUNNER_RELAY_ADMIN_LISTEN` | Listen addresses | `:8080`, `:9090` |
| `RUNNER_RELAY_REDIS_URL`, `RUNNER_RELAY_REDIS_CHANNEL_PREFIX` | The platform's Redis. The prefix is `config/cable.yml`'s `channel_prefix` as it is (`aixle_<env>`, no colon), because Rails publishes through `ActionCable.server.pubsub`, which names the channel `<prefix>:<channel>`. **Both are required in both roles** (Action Cable always prefixes its channels): the process refuses to start without either, with the other configuration errors | none, none |
| `RUNNER_RELAY_RAILS_URL` | The web app's internal URL, for the short calls of §8.2 | none |
| `RUNNER_RELAY_GATEWAY_URL` | The web app's address (`http://web:4000` in the cluster, `http://127.0.0.1:${PORT:-4000}` in Compose), for the callback proxy's authorization (§10.3). Required | none |
| `RUNNER_RELAY_INTERNAL_TOKEN` | Bearer for those calls (§8.2) | none |
| `RUNNER_RELAY_TICKET_KEY` | HMAC key that verifies tunnel tickets (§3.1) | none |
| `RUNNER_RELAY_ROLE` | `full` or `stateless` (§10.2.6). `stateless` serves `/runner/v1/ops` and `/runner/v1/proxy/` only and needs only the Redis URL and prefix and the gateway URL | `full` |
| `RUNNER_RELAY_MAX_STREAMS`, `RUNNER_RELAY_MAX_FRAME`, `RUNNER_RELAY_STREAM_WINDOW` | The caps of §6, offered to the runner in `hello` | `64`, `32768`, `262144` |
| `RUNNER_RELAY_CHECK_INTERVAL` | The reconcile pass of §8.3 | `60s` |

Rails side: `Settings.runners.relay` in `config/settings.yml`, filled from `RUNNERS_RELAY_*`
(`Configuration/NoEnvInApp` forbids `ENV` elsewhere): the ticket key, the internal token and the
relay's public path. `RUNNER_RELAY_TICKET_KEY` is a key of its own, never `RUNNERS_SECRET_KEY`, so a
compromised relay cannot decrypt `runner_operations` payloads.

**Packages** (`runner-relay/internal/`): `tunnel` (the registry of connected machines and their
multiplexers), `ticket` (verification), `edge` (the browser-facing handler, §7), `signals`
(Redis subscriber and reconcile, §8), `railsclient` (the short calls), `admin` (health and
metrics). No package imports another module's `internal/`.

### 2.3 Deployment shape, and the `aixle-infra` part

Same image build lane as `docker/otlp-ingest` (`images.yml` gains `runner-relay`; the workflow file is
applied by Alex from the task's patch, since agents cannot push `.github/workflows/`, as for
`runner-release.yml`). In this repository: `docker-compose.yml` gains a `runner-relay` service and
`Procfile.dev` a `runner-relay` entry, so the tunnel is developed against the `local` adapter (`DESIGN.md` §12.2)
with the dev Traefik's `terminal-auth` middleware in front.

The `aixle-infra` part is built in its own task (row 16f). The facts below were given by Alex on
2026-11-19 from `aixle-infra` (`kube/helmfile/values/aixle-app/staging.yaml`, `doc/helm/runner-gateway.md`)
and are taken as stated. The chart must have, before phase 4 is validated on staging:

- a Deployment `runner-relay`, **one replica** (ops and the callback proxy are served by a Deployment of their own, §10.2.6), `RollingUpdate` with `maxSurge: 1` and
  `maxUnavailable: 0`, `terminationGracePeriodSeconds: 45` (the 30 s drain of §5.4), requests and limits sized by §14,
  and the variables of §2.2 from a Secret (the key and the token) and a ConfigMap;
- a Service, and a `ServiceMonitor` or scrape annotation for `:9090/metrics`;
- **two ingress routes**, both on the **same entrypoint as the hosted terminal routes**, which is
  `TRAEFIK_ENTRYPOINT`: unset on production, which means `websecure` (the app's default in
  `config/settings.yml`), and `intwebsecure` on staging. Staging is reached over the VPN, and its public copy
  comes back into `intwebsecure` through basic auth; the gateway's `/runner/v1` route is on `intwebsecure`
  there too. The chart takes the entrypoint from that value and **never hard-codes `websecure`**. The browser's
  `/t/` route matches the hosts the hosted routes use
  (`ContainerRuntime::KubernetesRuntime#route_domain_host`): with `SESSIONS_DOMAIN` set, every
  `<route_token>.<SESSIONS_DOMAIN>`, as one `HostRegexp`; otherwise the app's domain. The runner's tunnel route uses **the gateway's hosts** instead:
  - `Host(<the gateway's hosts>) && Path('/runner/v1/tunnel')` to the runner-relay, with **no** `terminal-auth`
    middleware (the runner authenticates with its ticket, §3.1), at an **explicit priority above 100**, the
    priority of the gateway's `/runner/v1` route on staging, so the longer path wins. The hosts are the same
    ones the gateway's `/runner/v1` route matches (on staging `staging.flow.aixle.com` and
    `www.staging.flow.aixle.com`), because the runner reaches the platform at its configured URL, as for every
    `/runner/v1/*` call (decision 4, the runner's entry point is the gateway's host). It must not use
    `route_domain_host`: with `SESSIONS_DOMAIN` set, that is a host of one session, and a tunnel
    route on it would no longer match the runner's requests;
  - `Host(<route_domain_host>) && PathPrefix('/t/')` to the runner-relay, **with** `terminal-auth` (the same
    middleware the hosted routes use, `authResponseHeadersRegex` unchanged), at an **explicit low priority above
    the catch-all `web` route's 1, for example 2**. Hosted per-session routes are
    `Host(<route_domain_host>) && PathPrefix('/t/<token>/<surface>')` with no explicit priority, so Traefik ranks
    them by rule length. A relay route that matched two hosts, or was longer, could outrank them and take every
    hosted terminal; `staging.yaml` documents this exact failure for the catch-all, which got `priority: 1` for
    it. With one host and priority 2, a hosted session still reaches its pod, and a hosted session whose route
    is not yet created falls to the runner-relay, which answers `404` for a token it does not know (§7.1);
- **no strip middleware.** The runner-relay strips the surface prefix itself (§7.2), because it needs the
  route token and the surface from the path;
- **a NetworkPolicy** for the pods' own ingress: the `aixle-app` namespace has `allow-ingress-from-same-namespace`
  (`podSelector: {}`) and NetworkPolicies add up, so **the platform's own pods in that namespace reach the
  runner-relay too, not only Traefik.** That is acceptable: agent session pods run in separate runtime
  namespaces, which reach only `web` and `mcp`. 16f adds an ingress rule for Traefik's namespace to `:8080`
  and one for the scrape to `:9090`. This must not be described as "only from Traefik". The relay adds no
  browser authentication (decision 2), so reachability from outside the namespace is controlled by
  Traefik and these policies, and the header cross-check of §7.1 is defence in depth;
- WebSocket timeouts on the entrypoint that do not cut an idle terminal. Hosted terminals already need this, so it
  should hold; 16f checks it.

### 2.4 Health and observability

- `/healthz`: the process serves. `/readyz` of the `full` role: the Redis subscription of §8.1 is live and the last
  reconcile pass (§8.3) is not older than three intervals. It does not depend on Rails being up:
  a Rails outage must not take down the terminals already open. The admin port serves only these two
  and `/metrics`, all `GET`: nothing on it changes state. A drain comes from SIGTERM (`server.Drain()`, then
  30 s); a manual drain is a restart (`kubectl rollout restart deployment/runner-relay`).
- **Metrics** (Prometheus): `runner_relay_machines_connected`, `runner_relay_streams_open{surface}`,
  `runner_relay_bytes_total{direction}`, `runner_relay_frames_total{type}`, `runner_relay_stream_resets_total{code}`,
  `runner_relay_tunnel_connects_total{result}` (ok, bad_ticket, replayed, version),
  `runner_relay_dial_seconds` (histogram of open to open_ok), `runner_relay_write_queue_bytes` (per-machine
  maximum), `runner_relay_signal_lag_seconds` and `runner_relay_reconcile_revocations_total` (a reconcile that
  closes something means a signal was lost), `runner_relay_rails_request_seconds{endpoint,status}`.
- **Logs:** JSON through `log/slog`. A machine is logged by environment id, a session by id, a
  route token by its first six characters, a ticket and a token never. A panic in a connection's
  goroutine is recovered, logged and closes that machine's connection, not the process.
- Sentry is not wired in 16c; the metrics above are what an alert reads. Adding the Sentry Go SDK
  later is additive.

## 3. The runner side

### 3.1 Authentication: a short-lived ticket, minted by the gateway

The runner holds an access token (`aracc_…`, 1 hour). The relay must accept the runner's
WebSocket without a long Rails request, and the throttles of PROTOCOL.md §2 (600 per token, 3000
per IP, in `Rack::Attack`) apply to requests that reach Rails, not to the relay.

| | **A. Ticket (Recommended)** | B. The relay validates the access token through Rails | C. The relay reads PostgreSQL |
| --- | --- | --- | --- |
| Flow | The runner `POST`s `/runner/v1/tunnel-ticket` to the gateway with its access token, as to any endpoint. The answer is a ticket: a JWT (HS256) with the claims `{e: environment id, r: runner id, s: current session id or null, jti, exp: now + 60 s}`. The runner opens `GET /runner/v1/tunnel` with `Authorization: Bearer artun_<JWT>` | The relay sends each token it sees to a short internal endpoint that runs the gateway's check order, and caches the answer 5 s | The relay checks the token digest in `runner_credentials` |
| Check order, refusals, `runner_revoked`, `runners_disabled`, the 5 s revocation window | Unchanged: the existing endpoint code runs it | Re-implemented behind a second endpoint | Re-implemented in Go |
| Throttling | **Stays in `Rack::Attack`**: the ticket request is a gateway request, counted per token and per IP. The relay's upgrade needs no Rails call to refuse a bad ticket (a signature check), so a flood of bad upgrades costs the relay CPU only | A new throttle for the internal endpoint, and a flood of bad tokens becomes load on Rails | A flood is database load |
| The relay's secrets | The ticket key only | The internal token | A database credential |
| Cost | One extra short request per connect; a signing key shared with Rails; a ticket is a bearer for 60 s (below) | An internal endpoint to keep identical to the gateway's | Violates the layering: the service would own the credential schema |

**Decision (recommended): A.** The access token never reaches the relay, and nothing the gateway
checks is copied.

- **Endpoint:** `POST /runner/v1/tunnel-ticket`, an additive protocol 1 endpoint (§7 of PROTOCOL.md:
  adding an endpoint is not a breaking change). Access token, the three headers, the standard check
  order and refusals. It answers `409 no_session` when the machine holds no session in v1 (§3.2), so
  an idle machine opens no connection. `200`: `{"ticket": "artun_…", "expires_at": "…Z"}`.
  Rails side: `Runners::TunnelTicket.issue(environment:)` and `RunnerGateway::V1::TunnelTicketsController`
  (a nested resource named for the record it creates, per `implementation-patterns.md`), schema in
  `runner/protocol/schemas/v1/` if it takes a body (it takes none).
- **Single use.** The relay records the ticket's `jti` with `SET relay:jti:<jti> 1 NX EX 90` in Redis
  and refuses a second use (`403 ticket_replayed`). A leaked ticket is thus useless after the runner
  used it, and within its 60 seconds only to a thief who is faster than the runner. If Redis is down
  `/readyz` fails and no connection is accepted.
- **Format.** `artun_` followed by a standard compact JWT, header `{"alg":"HS256","typ":"JWT"}`, signed
  under `RUNNERS_RELAY_TICKET_KEY`. Rails signs it with the `jwt` gem and the relay verifies it with
  `github.com/golang-jwt/jwt/v5`, so neither end has signing code of its own. The relay pins the
  algorithm to HS256 (`none` and every other `alg` are refused) and requires `exp`. The runner treats the
  ticket as opaque. The prefix stays for secret scanners.
- **The ticket goes in the `Authorization` header,** never in the URL, so no access log holds it.
- **Version header.** The upgrade carries `X-Aixle-Runner-Protocol: 1` and `X-Aixle-Runner-Version`;
  the relay checks the protocol and the WebSocket subprotocol `aixle-runner-relay.v1` and answers
  `400 unsupported_protocol` otherwise.
- **After the connection is up** the token's own expiry does not matter: the connection's validity
  is the machine's, kept by signals and the reconcile pass (§8), not by a clock. A machine revoked
  or unregistered loses its connection through `machine_revoked` (§8.1), at the latest on the next
  reconcile pass.
- **The upgrade's refusals** are the gateway's JSON shape (`PROTOCOL.md` §3) with two new codes:
  `401 invalid_ticket` (bad signature, expired, malformed), `403 ticket_replayed`. A runner treats
  both as "mint a new ticket and retry once", then backs off.

### 3.2 When the runner connects, and reconnect

- **v1 (this task's cut):** the host runner opens the tunnel when it starts a session container
  (`container.start` succeeded) and closes it when the container is gone. An idle machine holds no
  connection, so the relay's memory follows the number of running sessions. The protocol does not
  assume this: `hello` carries a nullable session id (§5), so the takeover (§10) can keep the
  connection open for an idle machine, and `aixle-runner` decides by a field of the check-in's
  `config`, `tunnel: {"mode": "session" | "always"}`, which the platform sets.
- **Reconnect.** On a lost connection, an `error` close or a missing pong the runner: resets all its
  open streams (closing the dialed TCP connections), asks for a new ticket and reconnects with
  `internal/backoff`'s jittered growth (1 s to 30 s, as the long-poll does). It does not retry
  `invalid_token` forever: the existing refusal table of `PROTOCOL.md` §3 applies to the ticket
  request. A `GOAWAY` (§5) from the relay is not an error: the runner reconnects at once, with
  jitter of up to 2 s, and the old connection drains.
- **Open streams do not survive a reconnect** (§5.6). The terminal is a `tmux attach` and a browser
  client reconnects by itself, so a new stream restores the view with no loss of the session.
- **The tunnel is not a liveness signal.** Losing it does not change the machine's state, the
  session, or the 15-minute grace of `DESIGN.md` §6.7; those are fed by polls and heartbeats only. A session
  with a down tunnel is a session without a terminal, not a failed one.

### 3.3 How the runner reaches the ports

`aixle-runner` gets a `Dialer` interface in the host runner (`runner/internal/tunnel`), one
implementation per way of reaching a session's ports, so `kubernetes` adds its own later:

- **`manual` and `coder`, bridge network.** Through the proxy sidecar (`DESIGN.md` §6.9.3), which is in the
  agent's network namespace. The sidecar gets a second Unix socket, **`dial.sock`**, in a directory of
  the host runner's state directory that is bind-mounted read-write into the sidecar and read by the
  host runner. For each stream the host runner connects to it, writes one line with the port, and the
  sidecar dials `127.0.0.1:<port>` and pipes the two. The sidecar answers the line first, `OK` or `ERR <reason>`, so
  that a port that does not answer is `RESET dial_failed` and not a stream that opens and breaks
  (`PROTOCOL.md` §8.12). The sidecar takes the allowed ports on its command
  line at start (from `container.start`'s payload) and refuses any other. This keeps rootless Docker
  working, where a container's IP is not reachable from the machine (`DESIGN.md` §6.9.5); the existing socket
  runs the other way (sidecar to host runner), so a second one is needed. It needs no credential in
  the sidecar.
- **`network: host`.** No sidecar: the host runner dials `127.0.0.1:<port>` itself.
- **`kubernetes`.** The controller dials the pod's IP, behind the required NetworkPolicy
  (`DESIGN.md` §6.9.5, `DESIGN.md` §6.9.7). Row 19.

**The ports.** A machine holds one session at a time (`runner_environments.current_session_id`), so
the tunnel is one session per machine at once, and there is no per-session registry to design.
`container.start`'s payload gains `tunnel`: `{"ports": {"tty": 7681, "view": 7682, "fs": 4040,
"upload": 4041, "ide": 8443}}`. The runner serves exactly these five and no others, for exactly the
session the payload names, and refuses an `open` for another session or port with `RESET refused`.

- **Bridge:** the image's own ports, as above.
- **`network: host`:** `Runners::Tunnel.ports(session)` assigns five consecutive ports from a range,
  `30000 + (session id mod 1000) × 8 + 0…4`, the same way `proxy_port` is derived (8b: the platform
  chooses and sends, so the sides cannot disagree). The environment variables the image reads
  (`TTYD_PORT`, `VIEW_PORT`, `WATCHER_PORT`, `UPLOAD_PORT`, `VSCODE_PORT`) are set from it in
  `container.start`'s `env`. The host runner probes that the five ports are free before it starts the
  container and answers the op with a clear error (`ports_in_use`) otherwise, so a collision with another
  process on the machine fails the session with a readable message (`DESIGN.md` §6.9.7: H2, rare, clear error).
  This refines `DESIGN.md` §6.9.5's sentence "the host runner assigns free ports": the platform assigns, the
  host runner verifies, as with `proxy_port`.

## 4. How the pieces connect

```
 Browser ── https ──▶ Traefik ──ForwardAuth──▶ Rails  GET /api/v1/internal/ws_auth   (unchanged)
                         │
                         └─ /t/<token>/<surface>/…  ─▶ relay :8080 ◀── Redis pub/sub  (§8)
                                                          ▲  │ short HTTP (§8.2)
                                                          │  └──▶ Rails
   Runner ── POST /runner/v1/tunnel-ticket ──▶ gateway     │
   Runner ── WSS /runner/v1/tunnel (ticket) ───────────────┘   one WebSocket per machine
        │ one stream per browser TCP connection
        └─▶ Dialer ─▶ sidecar dial.sock / 127.0.0.1 ─▶ ttyd 7681 · 7682 · watcher 4040 · 4041 · IDE 8443
```

**Why streams are raw TCP.** The relay terminates the browser's HTTP and WebSocket and speaks them
itself; the runner only opens a TCP connection to one of five ports and copies bytes. The runner
needs no HTTP or WebSocket parsing, and a new surface later is a port in a table. In the relay,
`net/http/httputil.ReverseProxy` runs over a `Transport` whose `DialContext` opens a stream, so
keep-alive, WebSocket upgrade, chunked bodies and the IDE's many parallel requests come from the
standard library.

## 5. The relay protocol (version 1)

One WebSocket per machine, binary messages, **one frame per message**. All integers are big-endian. This is our own protocol (option A of §5.7, recommended); §5.7 compares it with smux, yamux and SSH channels, and §5.8 fixes the encoding details the fixtures pin.

```
frame  = type (1 byte) | stream id (4 bytes) | payload
```

Stream id `0` is the connection. The relay assigns stream ids, from 1, upward, never reused on a
connection (the browser side is the only one that opens streams in v1, so there is no odd/even split;
a later runner-initiated stream, if one is ever needed, takes a high bit, which is reserved now).

| Type | Code | Direction | Payload | Meaning |
| --- | --- | --- | --- | --- |
| `HELLO` | 0x01 | both, once, relay first | JSON | Version and limits (below) |
| `OPEN` | 0x02 | relay → runner | JSON `{"session_id": 123, "port": 7681}` | Open a stream: dial `port` of the session |
| `OPEN_OK` | 0x03 | runner → relay | none | The dial succeeded; DATA may flow both ways |
| `DATA` | 0x04 | both | up to `max_frame` bytes | Stream bytes |
| `WINDOW` | 0x05 | both | u32 credit, bytes | The sender of this frame may receive that many more DATA bytes |
| `CLOSE` | 0x06 | both | none | Half-close: this side will send no more DATA |
| `RESET` | 0x07 | both | u8 code, optional UTF-8 text | Abort the stream in both directions at once |
| `PING` | 0x08 | both, stream 0 | 8 bytes | Heartbeat |
| `PONG` | 0x09 | both, stream 0 | the same 8 bytes | Heartbeat answer |
| `GOAWAY` | 0x0A | relay → runner, stream 0 | none | No new streams; reconnect (§5.4) |

**`HELLO`.** The relay sends `{"v": 1, "max_frame": 32768, "max_streams": 64, "window": 262144,
"ping_interval": 20, "session_id": 123 | null}` as the first message. The runner answers
`{"v": 1, "max_frame": …, "max_streams": …, "window": …, "runner_version": "…"}` with values at or
below the relay's; the connection uses the minimum of each. Anything else first, or a version the
runner does not speak, closes the WebSocket with code 1002. Unknown fields are ignored and unknown
frame types close with 1002, so a later version can add both.

### 5.1 Streams

- **Open.** The relay sends `OPEN`; the runner checks the session and port (§3.3), dials with a 10 s
  timeout, and answers `OPEN_OK` or `RESET` (`refused`, `dial_failed`, `timeout`). Data sent before
  `OPEN_OK` is not allowed: the relay waits for it. (The cost is one round trip on a new stream, and a
  stream of the same upstream connection is reused by HTTP keep-alive, so it is paid once per TCP
  connection, not per request.)
- **Half-close.** `CLOSE` ends one direction, like a TCP FIN. The other side may keep sending. A
  stream is finished when both sides sent `CLOSE`, or after any `RESET`. Frames of a finished stream id
  that arrive later (they were in flight) are dropped; a `DATA` after the peer's `CLOSE` on a live stream
  is a protocol error and resets the stream (`protocol`).
- **Reset codes** (the payload's first byte): `1 cancelled` (the browser went away), `2 refused`
  (not this session or not one of the five ports), `3 dial_failed`, `4 timeout`,
  `5 session_changed`, `6 revoked` (the machine, or the session, §8), `7 flow_violation`,
  `8 protocol`, `9 internal`, `10 shutdown`. The text is for logs only.

### 5.2 Flow control

Credit-based, per stream and per direction, as in HTTP/2 but with no connection-level window.

- Each side starts with `window` bytes of credit for the peer (the negotiated `window`, 256 KiB). A
  sender may have at most that many `DATA` bytes unacknowledged on a stream, and a receiver's buffer
  for the stream is therefore bounded by the same number. A receiver that gets more resets the
  stream with `flow_violation`.
- The receiver sends `WINDOW` with the bytes it has handed on to its local connection, once at least
  half the window is owed, so the typical interactive stream sends few of them.
- A sender with no credit waits, and backpressure reaches the TCP connection on its own side. One
  stalled stream (a browser that stopped reading a large IDE file) stalls only itself.
- **Bound for the connection:** `max_streams × window` of buffered data per direction, 16 MiB at the
  defaults. This is what one machine can cost the relay, and it is the number §14 sizes the pod by.
- **Fairness.** Each side writes with one goroutine per connection that takes ready frames from the
  streams in turn, one `DATA` frame each, after any control frame (`WINDOW`, `RESET`, `PING`, `PONG`,
  `CLOSE`, `OPEN`). A terminal's keystroke is not queued behind an IDE download. The frame is at most
  `max_frame` (32 KiB), so a control frame waits for at most one data frame.

### 5.3 Limits

| Limit | Default | When exceeded |
| --- | --- | --- |
| Frame payload | 32 KiB (`max_frame`; the hard ceiling for any negotiation is 64 KiB) | Close 1009 |
| Concurrent streams per machine | 64 | The relay does not send the `OPEN`: the browser request gets `503` with `Retry-After: 1` (a WebSocket upgrade, close 1013). A runner that receives an `OPEN` above its limit answers `RESET refused` |
| Stream window | 256 KiB | `RESET flow_violation` |
| Time to `OPEN_OK` | 10 s | `RESET timeout` |
| Connections per machine | 1 | A second one replaces the first: the old one is closed with 4000 `replaced` (the same rule as "one waiting poll per machine", `DESIGN.md` §6.1) |

There is **no per-IP limit** on new tunnel connections (Alex, 2026-11-19). After a relay restart, a customer with more than a few dozen machines behind one NAT address would be refused with `429`s on exactly the reconnect that matters. A bad ticket costs the relay one signature check, and minting tickets is already throttled by `Rack::Attack` at the gateway.

### 5.4 Heartbeat, `GOAWAY`, close

- The relay sends `PING` every `ping_interval` seconds (20 s); the runner answers `PONG`. Either side
  that has received no frame of any kind for three intervals (60 s) closes the connection. The runner
  also sends its own `PING` if it has heard nothing for one interval, so a half-open path is found from
  both ends. Application-level pings are used, not WebSocket control frames, because intermediaries
  answer the latter.
- `GOAWAY` tells the runner to finish its open streams (the relay accepts no new `OPEN` on this
  connection) and reconnect; the relay closes the connection when the last stream ends or after 30 s.
  The relay sends it on shutdown (SIGTERM) and on `replaced`.
- WebSocket close codes: 1000 normal, 1002 protocol, 1009 too large, 1013 try again, 4000 `replaced`,
  4001 `revoked` (the machine no longer holds a session, or is revoked), 4002 `ticket`.

### 5.5 What happens to open streams

| Event | Streams |
| --- | --- |
| The browser's connection ends | The relay sends `RESET cancelled` and frees the stream; the runner closes the dialed TCP connection at once. A graceful browser close first sends `CLOSE` |
| The dialed TCP connection ends (ttyd exits, the container stops) | The runner sends `CLOSE`, or `RESET internal` on an error; the relay closes or aborts the browser side |
| The runner stops the session container (`container.stop`) | The runner resets every stream with `session_changed` before it stops |
| The machine's connection is lost, or `GOAWAY` finishes | All streams are lost on both sides. The relay answers an HTTP request in flight with `502`; a WebSocket connection is closed. Nothing resumes |
| `revoked` or `session_changed` from a signal (§8) | The relay sends `RESET` with that code for each affected stream and closes the browser's side (HTTP: connection closed; WebSocket: connection closed). The relay does not send the close codes 1008 or 1012: `httputil.ReverseProxy` hijacks the upgraded connection, so the browser sees the connection end (1006), and the frontend does not tell close codes apart. The streams on the tunnel are reset with the right code |

### 5.6 Why no stream resumption

Resuming a stream after a reconnect needs both sides to retain unacknowledged bytes and agree on an
offset, which is the complexity `DESIGN.md` §6.9.7 rules out for a rare case with no data at risk: the terminal's
state is in tmux, the IDE's in the container, and an upload is retried by its client. The cost is a brief
blank terminal on a network blip, which the session page already recovers from by reconnecting ttyd.

### 5.7 Alternatives for the multiplexer (Alex's round of 2026-11-19, task #267)

The wire format ships in `aixle-runner` on customers' machines, so the choice of the multiplexer is made
before any code. §5 above is option A. This section compares it with the libraries and recommends one. **The
choice is Alex's, at Review Result.** §5.7.4 says what a different pick changes.

**How it was checked.** The sources were read, not recalled: `xtaci/smux` v1.5.60 (2026-11-12),
`hashicorp/yamux` master `98ba9c9` (2026-10-12; the last tag is v0.1.2, 2024-09), `golang.org/x/crypto/ssh`
(2026-11-09) and `coder/websocket` `12c866f`. File names below are in those trees. Nothing was run: the
numbers are the code's constants and defaults, not measurements.

#### 5.7.1 The options

- **A. Our own protocol,** as §5 specifies it, in `runner/protocol/tunnel`.
- **B. smux v2.** Header of 8 bytes (version, command, 16-bit length, stream id), commands `SYN`, `FIN`,
  `PSH`, `NOP`, and for v2 `UPD` (consumed bytes and window).
- **C. yamux.** Header of 12 bytes (version 0, type, flags, stream id, length); types data, window update,
  ping, go away; flags `SYN`, `ACK`, `FIN`, `RST`.
- **D. SSH channels,** `golang.org/x/crypto/ssh`, a `direct-tcpip`-style channel per stream.
- **E. Complete tunnel tools** (chisel, frp, Coder's tailnet). They are products with their own control plane,
  authentication and listeners. Chisel and frp expose TCP ports through their own server and client and have no
  embeddable stream API with our `OPEN` carrying a session id, our ticket or our `GOAWAY`/revocation semantics, and the
  browser side needs HTTP routing by route token (§7), not a forwarded port. Coder's tailnet is a WireGuard
  mesh with DERP relays and a coordinator: it solves "reach a workspace from anywhere", needs a client library
  and a coordination service on the platform, and puts a second network stack on the customer's machine for
  five known local ports. None of them fits the tunnel as a component. **Rejected; no table row.**
- **F. Others, one line each.** HTTP/2 or gRPC streams over the WebSocket (`x/net/http2`): the same
  per-stream windows, but HPACK, SETTINGS and header semantics that a raw-TCP stream does not need, and no
  reset-with-our-codes. QUIC (`quic-go`): streams, resets with codes and flow control built in, but it runs
  over UDP, and the runner's only outbound destination is the gateway's HTTPS host (§1, decision 4).
  `libp2p/go-yamux` is a fork of C with a different config surface. `hashicorp/go-plugin` and `net/rpc` are
  RPC frameworks, not multiplexers. **None is carried further.**

#### 5.7.2 Comparison against §5 and §6

| Need (where it comes from) | **A. Own** | **B. smux v2** | **C. yamux** | **D. SSH** |
| --- | --- | --- | --- | --- |
| Open with session and port; answer with a reason (§5.1) | `OPEN` JSON, `OPEN_OK` or `RESET` code | No payload on `SYN` (`frame.go`). A header and an answer would be the first bytes of every stream: a layer of ours, one round trip | `SYN` may carry data (`spec.md`), no reason on refusal. The answer is the same layer of ours | Native: the channel open carries data, a refusal carries a reason code and text (`channel.go`) |
| Reset with a code (§5.1, §5.5) | 10 codes | None. `Close()` sends `FIN` and discards (`stream.go`) | `RST` exists but is not public and carries no reason (`stream.go`: `RST` is sent on close timeout or backlog overflow) | None: `Close` only. A code would be a channel request of ours |
| Half-close (§5.1) | `CLOSE` | `CloseWrite()` (in v1.5.60) | `Close()` is a half-close; issue #133 (open since 2024): writes to a half-closed stream stall when the send window is exhausted | `CloseWrite()` |
| Per-stream window, bounded buffers (§5.2) | Negotiated, 256 KiB | Sender assumes 262144 whatever the peer set (`initialPeerWindow`, `frame.go`); the default `MaxStreamBuffer` is 65536, and the default version is 1 (`mux.go`), so v2 must be set on both ends | 256 KiB initial, `MaxStreamWindowSize` cannot go below it (`VerifyConfig`) | Constant 2 MiB (`channelWindowSize = 64 × 32 KiB`), not configurable |
| Bound per connection (§5.2) | `max_streams × window` = 16 MiB | One shared `MaxReceiveBuffer` (4 MiB default). When it is empty `recvLoop` waits (`session.go`), which stops every stream, so it must be at least `streams × window` to be safe, and then it bounds nothing | No connection bound | 64 × 2 MiB = 128 MiB per direction at 64 streams |
| Frame cap and fairness: a keystroke next to an IDE download (§5.2) | 32 KiB, control first, one `DATA` per stream in turn | Best match: `MaxFrameSize` up to 65535 (default 32 KiB), control frames before data, data round-robin across streams (`shaper.go`) | **No cap:** one frame carries up to the whole window, `min(window, len(b))` (`stream.go`), so a busy stream can hold the connection for 256 KiB. A wrapper that writes at most 32 KiB per call fixes it; the queue is one FIFO (`sendCh`), not a scheduler | 32 KiB packets, one writer under a lock: no control priority and no stream scheduling |
| Stream cap (§5.3) | In the protocol (`RESET refused`) | None. We count and refuse in our layer | `AcceptBacklog` bounds streams not yet accepted, not open ones. We count | None, but the open can be refused with a reason |
| Heartbeat, three silent intervals (§5.4) | `PING`/`PONG`, fake clock | `NOP` keep-alive with interval and timeout, real timers | Ping keep-alive (30 s default), real timers | `keepalive` request sent by our timer |
| `GOAWAY` drain (§5.4) | `GOAWAY` | None (`ErrGoAway` means stream ids ran out) | `GoAway` frame with an error code, no drain semantics (a new stream is refused) | None |
| Revoke every stream at once (§6) | Close the connection | `Session.Close()` | `Session.Close()` | Close the connection |
| `HELLO`, limits, versioning (§5, §5.8) | In the protocol | None: our own first stream, and a mismatch of the `smux` version byte kills the session | None: version byte is fixed at 0 | The SSH banner and algorithm negotiation, which is a second negotiation surface |
| Tests | In-memory message pair, fake clock | Byte stream (`net.Pipe`), real timers | Byte stream, real timers | Byte stream, real timers, keys in every test |
| Licence and dependencies in the customer's binary | None | MIT; requires `pion/transport/v5`; Go 1.24 | MPL-2.0 (file-level copyleft: a notice and the source of its files, unmodified is enough); no module requirements; Go 1.23 | BSD-3; the module graph holds `x/sys`, `x/net`, `x/term` |
| Maintenance | Ours | One maintainer, active (commits this month); issue #69 "Blocked streams under heavy load" open since 2020 | HashiCorp (IBM), v0.x, quiet; used in HashiCorp's Nomad, Consul and `go-plugin`; issues #133 and #43 open | Go team, active |

**Over the WebSocket.** B to D run over `websocket.NetConn(ctx, c, websocket.MessageBinary)`, which turns
messages into a byte stream. Each library frame is then framed twice: a WebSocket message header (2 to 8 bytes,
plus 4 of mask on the runner's side) around a library header (8 for B, 12 for C) and, for D, a packet with a
length, padding and a MAC inside TLS. `NetConn` turns the read limit off, so the library, not the WebSocket,
bounds a frame. A has one frame per message and a 5-byte header; the receiver reads one message and knows its
boundary. The cost of B and C here is small; D adds a second layer of encryption and a key exchange on every
connect, and keys to manage on customers' machines.

**What we still build on top of each library** (all the checks are §5's own):

| | A | B smux | C yamux | D SSH |
| --- | --- | --- | --- | --- |
| `HELLO` and limits negotiation | yes | yes | yes | yes (a first request) |
| Per-stream open header and its answer, with reasons | in the protocol | yes | yes | no |
| Reset with a code | in the protocol | yes: a trailer or a side channel, and the library's `Close` still runs its own state | yes, the same | yes |
| Stream cap | in the protocol | yes | yes | in the open handler |
| Fairness between keystrokes and bulk | in the protocol | no | write chunking, and no control priority | no |
| `GOAWAY` drain | in the protocol | yes | partly | yes |
| Heartbeat with a testable clock | in the protocol | wrapper over the library's timers | the same | the same |
| In-memory tests | in the protocol | `net.Pipe` plus a message adapter | the same | the same, plus keys |

The library gives a pair of windows and a writer. It leaves the protocol of §5 (open, answer, reset, caps,
drain, negotiation) to us, **on top of the library's own stream states.** Every extra layer has its own lifecycle:
a stream that the library thinks is open and our layer has already refused, a `Close` that is a half-close for
the library and a full close for us. Those pairs of states are where multiplexer bugs live, which was the
reason for one shared implementation in §2.1.

#### 5.7.3 Recommendation: A, our own protocol

1. **Fit.** A is the only option in which every row of §5.7.2 is native. B comes closest (the scheduler is what
   §5.2 asks for), but it has no reset, no open payload, no `GOAWAY`, no stream cap and no `HELLO`.
2. **The layer we would write is the protocol.** What B or C would save is the window accounting and the writer
   loop, a few hundred lines (an estimate, not a measurement). What they would add is the stream preamble,
   the reset trailer, the cap, `HELLO` and the adapters, plus the tests of the two state machines together.
3. **Tests.** A runs on a message connection pair with a fake clock, so the heartbeat, the open timeout and
   fairness are deterministic, and the fixtures of §12 are byte-exact. Libraries use real timers, and their
   frames are pinned by captures of a library version, not by a specification we own.
4. **The customer's binary.** No new licence (C is MPL-2.0), no new module (B pulls `pion/transport`, D pulls
   `x/` modules) and no change of the dependency rule of §2.1: standard library and the WebSocket library.
5. **Ownership of the wire** (§5.8): `v`, the WebSocket subprotocol and `features` are ours to evolve under
   `min_version`; with a library the wire is also its authors' version, and for B a mismatch of the version byte
   ends the session.

**The cost of A, stated.** We own the bugs. The mitigations are in §12: `go test -race`, byte-exact fixtures,
tests for the reset races, a fuzz test of the decoder, and one implementation shared by both ends.

**The runner-up is B (smux v2)**, if Alex prefers a library: its scheduler and frame cap match §5.2, it has
half-close, it is MIT, and the dependency on `pion/transport` is the only extra module. C is third: the missing
frame cap is fixable by chunking, but MPL-2.0 in the customer's binary, the stalled half-closed writes (#133)
and the FIFO writer are three reasons against. D is last: a second encryption layer, a fixed 2 MiB window, and
keys, for one benefit (a native open with a reason).

#### 5.7.4 What a different pick changes

The public API of the package (§13.1) does not expose frames, so the callers in 16c to 16e (the registry, the
`Transport`, the runner's tunnel manager and dialers) are the same for any pick. A different pick changes:

| Document part | Change |
| --- | --- |
| §2.1 | The dependency rule: add the library (and for C the MPL-2.0 notice with the runner's release files) |
| §5 | Frames `OPEN` to `GOAWAY` become the stream preamble and trailer of §5.7.2's "on top" column; `HELLO` becomes the first stream; the limits stay |
| §12, §13 16b | The codec tests become tests of the preamble and the adapter; the fixtures pin the preamble bytes and, for B or C, a captured sequence of the pinned library version |
| `go.mod` of `runner/` and `runner-relay/` | The library at an exact version, the same in both |
| §14 | The library's version becomes part of the wire: both ends move together under `min_version` |

Nothing else (tickets, authorization, routes, signals, the takeover) changes.

### 5.8 The wire as a contract: encoding the fixtures pin, evolution and upgrades

This is what makes §5 a specification a second implementation (or a later version of this one) can follow.
16b writes it into `PROTOCOL.md`.

- **Encoding.**
  - The frame is `type (1) | stream id (4, big-endian) | payload`, one per binary WebSocket message. A message
    shorter than 5 bytes, or a `HELLO`, `PING`, `PONG`, `GOAWAY` with a non-zero stream id, or a stream frame
    with stream id 0, is a protocol error (close 1002).
  - `OPEN` and `HELLO` payloads are JSON objects. The encoder writes the keys in the order of §5 and no
    whitespace, so a fixture is byte-exact. The decoder accepts any order and ignores unknown keys.
  - `WINDOW` is a `u32`; `PING` and `PONG` are 8 bytes, echoed; `RESET` is a code byte and then optional UTF-8 text
    of at most 256 bytes (longer is cut by the sender and ignored by the receiver).
- **Negotiation.** The connection uses the minimum of each number. A value that makes the connection unusable
  closes with 1002: `max_frame` under 1024 or over 65536, `window` under `max_frame`, `max_streams` of 0,
  `ping_interval` of 0.
- **Credit.** A `WINDOW` that would make a sender's credit larger than the negotiated `window` is a
  `flow_violation` of that stream. A `WINDOW` for a finished stream is dropped.
- **Stream ids.** The relay's ids rise by one from 1. A runner that receives an `OPEN` whose id is not above
  the last one closes with 1002. An `OPEN` for an id that is in use is the same.
- **Evolution inside version 1.** Unknown JSON fields are ignored. A new frame type is sent only when both
  `HELLO`s list its name in `features` (an array of strings, absent means none); an unknown type that arrives
  without that closes with 1002, as §5 says. Anything that changes the meaning of an existing frame or limit is
  version 2.
- **Upgrades.** The WebSocket subprotocol (`aixle-runner-relay.v1`), the `X-Aixle-Runner-Protocol` header and
  `HELLO.v` carry the version. The relay serves versions `[N-1, N]` and refuses a runner below `min_version`
  at check-in (`DESIGN.md` §14.4), so a protocol break is rolled out as a runner release first and a relay
  release second. A runner that is mid-session keeps its connection until it ends (the tunnel is not a liveness
  signal, §3.2), so the break never kills a session.

## 6. Cleanup, revocation and caps, in one place

1. **A browser disconnect** is `RESET cancelled` (§5.5). Nothing outlives the browser's TCP connection
   by more than one frame round trip.
2. **The machine's current session changes** (assigned, released, or replaced): the relay resets every
   stream of the old session with `session_changed`. A new session on the same connection gets new
   streams only (the runner checks the `session_id` in each `OPEN`).
3. **A viewer's authorization is checked when a browser connection opens, and not again while it stays
   open** (Alex, 2026-11-19: as hosted). `terminal-auth` (`ws_auth`) runs for each new HTTP request and
   WebSocket upgrade, so a viewer whose access was removed cannot open a new connection; a terminal that is
   **already open outlives the removal until it is closed**, as on a hosted container. The relay keeps no
   viewer table and has no per-viewer revocation. Making this stricter is a separate task for hosted and
   runner sessions together. What does end open connections is the session or the machine: item 4 and
   `session_ended` (§8.1).
4. **The machine is revoked, unregistered, or its runner deleted, or the company's `external_runners`
   flag is turned off:** the connection closes with 4001 and every browser connection of that session
   closes with it.
5. **Limits** are §5.3. One viewer cannot starve another: streams are shared per machine, and the
   64-stream cap is per machine, not per viewer (a single session has few viewers; if one proves to
   be a problem the cap would become per viewer, keyed on `X-User-Id` per browser connection).

## 7. The browser side

### 7.1 Routing to the relay, and finding the machine

Hosted sessions get per-session `IngressRoute`s from `KubernetesRuntime` (`create_ingressroute`:
five routes, `tty` 7681, `fs` 4040, `ide` 8443, `view` 7682, `upload` 4041, each behind `terminal-auth`
and, except `ide`, a `stripPrefix`). A runner session creates none of that: one static route in
`aixle-infra` (§2.3) sends every `/t/…` that no hosted route claimed to the relay, behind the same
`terminal-auth` middleware. **The platform does not create anything per runner session.**

Traefik runs `ws_auth` first. On success the request reaches the relay with `X-User-Id` and
`X-Session-Id` set by `WsAuthController`, only the `vscode-*` cookies kept, and the sandbox cookie set
on the response, exactly as for a hosted pod. `ws_auth` refuses, for a runner session and a hosted pod
alike, a request that came in on a host other than the session's own (`SESSIONS_DOMAIN`), and, while
sessions share a host, any request that carries `Service-Worker` (a browser's fetch of a service
worker's script): a worker registered from one would run for every other session and the app.
ForwardAuth passes every request header to `ws_auth`, so this holds behind every `terminal-auth`.
The relay adds no CORS headers of its own, so with `SESSIONS_DOMAIN` its route also needs a `headers`
middleware that allows the app's origin with credentials, before `terminal-auth`: the app's pages call
`fs` and `upload` from another origin. Hosted sessions get theirs from `KubernetesRuntime`.

In the relay:

1. Parse `/t/<route_token>/<surface>/<rest>`. A surface other than the five, or a malformed token, is
   `404` (`ws_auth` treats an unknown surface as owner-only `tty`, which is safe, but nothing is served).
2. **Find the session and its machine.** The registry (§7.3) maps the route token to
   `(session id, environment id, ports)` from the `machine_session` signal (§8.1); on a miss, one short
   call, `GET /api/v1/internal/runner_relay/holders/:route_token` (§8.2), asks Rails, which answers from
   `runner_environments.current_session_id` and the session's `route_token`. A token Rails does not know
   is `404`; a session not held by a machine, or a machine not connected (including a machine of a runner
   version with no tunnel), is `503` with `Retry-After: 2` (a runner session whose tunnel is briefly down is not gone).
3. **Cross-check.** `X-Session-Id` must equal the session id found by the token. A mismatch is `403`.
   The relay trusts the header only because Traefik wrote it after `ws_auth` and the NetworkPolicies of §2.3
   admit only Traefik and the platform's own pods, and checks it against the token as defence in depth.
4. Map the surface to the port from the registry's `ports` (the five of §3.3), open a stream, proxy.

The body of the edge's own refusals is `{ "code", "message" }`.

**Why a session maps to a machine only through the platform.** A runner is never believed about *which
session it holds*: its `HELLO` reply says nothing of it. If it were, a malicious machine of one company could claim another company's session and receive
that session's viewers' traffic. The mapping comes from Rails (the ticket's `s` claim at connect, then
`machine_session` signals, with the holders call as the fallback), and the runner **enforces the same**
in the other direction: it serves only the session its own `container.start` created.

### 7.2 Path and cookies

- `tty`, `view`, `fs` and `upload`: the relay strips `/t/<token>/<surface>` (as the hosted
  `stripPrefix` middlewares do); `ide` is **not** stripped, because OpenVSCode runs with
  `--server-base-path /t/<token>/ide`.
- Forwarded headers: the request as Traefik delivered it (the cookie list `ws_auth` set, the
  `X-Forwarded-*` Traefik adds). The relay removes hop-by-hop headers, `X-User-Id` and `X-Session-Id`.
- Upload (`upload`, 4041) and pasted images are owner-only by `ws_auth` (`OWNER_ONLY_SURFACES`), unchanged.

### 7.3 The registry

An in-memory map, behind an interface so the multi-replica option of §11 replaces the implementation and
not the callers:

```go
type Registry interface {
    Machine(environmentID int64) (*Machine, bool)
    BySession(sessionID int64) (*Machine, bool)
    ByRouteToken(token string) (SessionRoute, bool)
    // Add, Remove, SetSession(environmentID, sessionID, routeToken, ports)
}
```

Each `Machine` owns its multiplexer, its open browser connections per session (to close them on
`session_ended` and `machine_revoked`) and its connection's cancel function. There is no viewer table.

## 8. Signals: how the relay learns without long Rails requests

### 8.1 Pub/sub from Rails

Rails publishes JSON on one channel, `runner_relay`, through `ActionCable.server.pubsub.broadcast`, after
the transaction commits (`ActiveRecord.after_all_transactions_commit`), the way `Runners::Operations#wake`
does, and logs and swallows a failed publish (the reconcile pass of §8.3 is the safety net). The relay
subscribes to `<RUNNER_RELAY_REDIS_CHANNEL_PREFIX>:runner_relay`, the name Action Cable gives the channel (`ActionCable::SubscriptionAdapter::ChannelPrefix#channel_with_prefix`).

| `type` | Published when | Relay does |
| --- | --- | --- |
| `machine_session` `{environment_id, session_id \| null, route_token, ports}` | A session takes or leaves a machine (`Runners::Machines`, the `current_session_id` writes of `Runners::Revocation`) | Updates the registry; resets the streams of the previous session (`session_changed`) |
| `session_ended` `{session_id}` | A runner session leaves `ready` for any reason (a state-machine callback on `TerminalSession`) | Resets that session's streams (`revoked`), closes its browser connections |
| `machine_revoked` `{environment_id}` | Revoke, unregister, runner deleted (`Runners::Registration`, `Runners::Revocation`) | Closes the machine's connection (4001) |

Redis pub/sub is fire-and-forget. **A message can be lost** (a Redis restart, a relay's reconnect).
The design therefore treats a signal as a hint that makes the common case immediate, and the reconcile
pass as the guarantee.

| Signal channel options | Cost |
| --- | --- |
| **Pub/sub plus the reconcile pass (Recommended)** | Cheap; the same mechanism as `runner_env_<id>`; a lost message is repaired within the check interval (60 s) |
| Redis Streams with a consumer group | Durable and ordered, but per-pod consumer state and trimming to build, for events that the reconcile pass already makes safe |
| Rails polled by the relay every few seconds | No Redis dependency, but a steady request load that grows with machines, which is what the service exists to avoid |
| PostgreSQL `LISTEN/NOTIFY` from Go | Couples the service to the database and its connection limits |

### 8.2 The short calls to Rails

Authenticated with `Authorization: Bearer <RUNNER_RELAY_INTERNAL_TOKEN>`, compared in constant time, in
`Api::V1::Internal` (which skips the user-facing machinery, `internal/application_controller.rb`). Each
answers in milliseconds and holds no connection.

- `GET /api/v1/internal/runner_relay/holders/:route_token` (`Api::V1::Internal::RunnerRelay::HoldersController#show`):
  `{session_id, environment_id, state, ports}`; `404` when no runner session has the token.
- `POST /api/v1/internal/runner_relay/checks` (`...ChecksController#create`), body
  `{"machines": [{"environment_id": 7, "session_id": 123}]}`, answer `{"machines": [true]}`. A machine is
  valid when it is in service (`registered` for a `manual` machine, `idle` for a `coder` environment that holds the session; `RunnerEnvironment::IN_SERVICE_STATES`), its runner is not revoked, the company's `external_runners` flag is on and it
  still holds that session, and that session is `running` or `ready`. A route exists from the moment the machine
  holds the session, and `checks` confirms it until the session ends or starts finishing; a pass in the window
  before `ready` closes nothing. The edge still refuses streams until `ready` (§9). The body is validated with a JSON Schema,
  `runner-relay/schemas/checks.request.json` (checked through `Runners::ProtocolSchema`, as the runner gateway's
  bodies are): `machines` is an array of objects, `environment_id` an integer, `session_id` an integer, `null`
  or absent; anything else is `422`. Other keys are ignored, so a newer relay is not refused by an older platform.

**No change to `WsAuthController`.** The relay does not decide viewer authorization, so nothing is extracted
from it: `terminal-auth` stays the only authorization of a browser (decision 2).

### 8.3 The reconcile pass

Every `RUNNER_RELAY_CHECK_INTERVAL`, and after every Redis (re)subscription, the relay sends one `checks`
request with all its connected machines and the session each holds, and revokes what comes back `false`
exactly as a signal would. One request, batched, regardless of the number of machines. This bounds how long
a lost `machine_session`, `session_ended` or `machine_revoked` signal can go unnoticed: **60 s at the
longest**. It covers machine- and session-level changes only; a viewer's access is not part of it (§6, item 3).

A Rails outage makes a pass fail: the relay keeps what it has and retries with backoff. It never closes a
connection because Rails did not answer.

## 9. The live view of a runner session's terminal

Row 8c built no live-log chunks (`DESIGN.md` §6.5, `DESIGN.md` §6.9.4); a runner session's page shows no live terminal until the
tunnel. **Nothing new rides the tunnel for this**: the live view of a hosted session is its ttyd
WebSocket, reached at `websocket_url` (`/t/<token>/tty/ws` for the owner, `/view/ws` for everyone else,
from `TerminalSessionResource`), and that URL already exists for a runner session, because a route token is
generated for every `TerminalSession` (`before_create :generate_route_token`). Once the relay serves `/t/…`
the page, the read-only viewers, the IDE link (`ide_url`), the watcher (`watcher_url`) and the upload
(`upload_url`) work as on hosted. What 16g changes is only what hides them:

- `Runners::Selection.refusal`'s `:interactive` refusal and the new-session form's disabled runners ("can't
  run interactive sessions yet") go (**done in 16g**);
- the capability table's `interactive_terminal` becomes true on every type (`DESIGN.md` §4);
- the session page's runner-specific "no live terminal" state, if the page has one, goes. (16g looks for it;
  none was found, so nothing was removed.)

The exec-based snapshot (`Sessions::Snapshot::ExecSource`, `get_session_log`, `NoOutput`) is **not**
touched: it feeds the monitor and the MCP tool, not the browser.

The one new behaviour is **readiness**. Hosted sessions wait for their ports before `ready`
(`DockerRuntime#wait_for_ports`); a runner session is `ready` when its container runs (`DESIGN.md` §6.9.4), possibly before
ttyd listens. A dial that fails in that window is `RESET dial_failed` and the browser gets `502`; ttyd's
own client and the page's frame retry.

**Measured and decided in 16e (2026-11-21).** The window is visible. On a Linux machine with Docker 25
(a Coder workspace, 4 cores), with the stock `flow-kiro-cli` image started with `docker start`, five runs
(a script that polls each port from the host about every 0.3 s; it is attached to task #271) gave the time until each port accepted a
connection, in seconds after `docker start` was issued:

| Surface (port) | Runs | Time to first accept |
| --- | --- | --- |
| `upload` (4041), `fs` (4040) | 5 | 1.5 to 1.7 |
| `ide` (8443) | 5 | 2.6 to 3.1 |
| `tty` (7681), `view` (7682) | 5 | 3.5 to 3.7 |

The terminal, the surface a person opens first, is the last to listen, about 3.6 s after the start. The platform marks
a runner session `ready` when `container.start`'s result is posted, which is within the poll of the result, well under
that, so a page that opens on `ready` would meet a `502` from `tty` more often than not. **So `container.start` waits.**
After the container starts, and before it answers, the runner dials each of the five ports with the dial the tunnel's
streams use (the sidecar's `dial.sock`, or the machine's `127.0.0.1` with `network: host`) until all answer, for at most 30 s
(`DockerRuntime::PORT_READY_TIMEOUT`), and only then serves them. A session whose ports do not answer in time, or
whose container stops meanwhile, is `container_start_failed`, and the container, the sidecar and the relay are removed.
The wait costs a session about 3.5 s of start time, which is when its terminal could first be opened anyway. It runs
only when the tunnel is on for the machine and the payload names the ports; with the tunnel off nothing changes.

## 10. The takeover: the ops long-poll and the callback proxy

This task designs the end state. Moving the pieces is rows 24 to 26 of §15.

### 10.1 What the end state is

`/runner/v1/*` has only short requests, served by the web application. The relay holds every long
connection and is the only deployment with a long-lived-connection budget:

| Path | Today | End state |
| --- | --- | --- |
| `GET /runner/v1/ops` (long-poll, ≤25 s, one per machine) | A `runner-gateway` Puma thread, with Redis pub/sub | The relay holds the wait; Rails answers only short reads (§10.2) |
| `ANY /runner/v1/proxy/:route/*` (about one per running session, up to 15 minutes) | A gateway thread, `ActionController::Live` | The relay streams; Rails only authorizes (§10.3) |
| `/runner/v1/tunnel` | — | The relay |
| Everything else (`register`, `token`, `check-in`, `heartbeat`, `ops/:id/result`, releases, `tunnel-ticket`) | The gateway | The web app |

### 10.2 The ops long-poll

*Decided in row 24's design (task #331, Alex 2026-12-10): this is the way built first, and §10.2.1 explains why the wake frame is not a row. §10.2.2 to §10.2.6 are what changes in each part, liveness and what an outage sets off, the rollout, the sizing, and the Deployment of its own that serves it with the callback proxy.*

The wire does not change: the runner still sends `GET /runner/v1/ops?after=&wait=` and still gets the same
answers (`PROTOCOL.md` §5.4), so no runner release is needed and protocol 1 stands. The ingress sends that
one path to the relay. For each request the relay:

1. forwards it to Rails **with `wait=0`**, the client's headers and its address in `X-Forwarded-For`;
2. if Rails answers anything but `200 {"ops": []}` (ops, an `update`, a refusal, a `429`), answers the same;
3. otherwise reads the channel from the answer's `X-Aixle-Runner-Wake: runner_env_<id>` header (added by the platform to the
   `wait=0` answer that has no ops and no `update`, §10.2.2; the relay strips it) and makes sure it is subscribed to that
   channel (with the Action Cable prefix). **The subscription is kept per connected machine between polls**
   (dropped 60 s after the machine's last poll), so in steady state it is already live before the first read
   and no second read is needed to close the gap. Only a machine's first poll after it was away (no live
   subscription) subscribes **and then forwards once more**, so an op enqueued between the first read and the
   subscription is seen by the second. Then the relay waits up to `wait` seconds for a message;
4. on a message, or at the end of the wait, forwards with `wait=0` again, which is the "check after the wait"
   of `PROTOCOL.md` §3 for free, and answers what Rails answers.

**The count.** With the subscription kept, an idle cycle makes **two** short requests to Rails: the first read
and the read after the wait. A cycle that follows a gap makes three (a machine's first poll). Without the kept
subscription every cycle would make three (the first read, the read after subscribing, the read after the
wait). Rows 24 and §14 use the recommended two: 1,000 machines are about 80 requests a second to the web app
(about 120 a second if the subscription were not kept). The cost of keeping it is one Redis subscription per
connected machine (in Go a map of channels over one connection, not one socket each) and a 60 s tail after a
machine stops polling.

The `runner_env_<id>` message types (`op_enqueued`, `poll_waiting`) and the rule "a newer waiting poll ends the
older one" move to Go unchanged: the relay announces on subscription and a waiting poll that hears another's
announcement answers `{"ops": []}`. Both implementations speak the same channel, so the rollout can move
machines over with the ingress alone.

**Where the token check and the throttles end up.** Nowhere new: **every request the relay forwards is a real
short request to the web app,** so the token and the check order of §3 are the existing code, and
`Rack::Attack` counts it per bearer digest and per IP as it does today. Costs:

- two short requests per idle poll cycle instead of one held one (about 2 per machine per 25 s; 1,000 machines
  are about 80 requests a second to the web app, 120 if the subscription were not kept), against the 600 a minute
  limit of one token (about 5 a minute from a poll loop), far below it;
- `Rack::Attack`'s per-IP count must see the runner's IP, so the web app must trust the relay's
  `X-Forwarded-For` (the same `ActionDispatch::RemoteIp` trusted-proxy list that the ingress needs);
- the relay itself limits what it holds without asking Rails: one waiting poll per bearer digest. There is
  **no cap on waiting polls per client IP** (Alex, 2026-11-19): behind one NAT address every machine holds one
  waiting poll at all times, so a per-IP cap would refuse a customer with many machines as a matter of course.
  A request with a bad token never reaches a wait, since the first short read to Rails answers `401`.

#### 10.2.1 The way for row 24: the long-poll in the relay first, the wake frame later (task #331, decided here)

Alex asked (2026-11-19) that row 24 decide, before it is cut, whether commands go over the runner's persistent WebSocket instead, and said variant (a), a wake frame and one short read, was his preference to start with. This section records the comparison and the decision. The two ways are not alternatives in the way the question first suggests, and that decides it.

| | **Long-poll in the relay (§10.2)** | **(a) Wake frame, then one short read** | (b) The relay fetches the ops and pushes them |
| --- | --- | --- | --- |
| How | The runner's request stays as it is; the relay holds the wait and makes two `wait=0` reads | The relay sends a `WAKE` frame (stream 0, relay to runner); the runner reads once with `wait=0` | On a wake the relay reads the ops from Rails and sends them as frames |
| Runner change | **None.** Protocol `1` and every released runner work | A `HELLO` field, a fallback read on a timer, a poll-or-wake switch, `tunnel: always`: **a runner release**, then a long tail of old runners | The same, plus a second delivery path |
| Requests to the web app per idle machine | 2 per 25 s cycle (0.08 a second); 80 a second per 1,000 machines | 1 per 25 s (the fallback read, which is also the liveness read); 40 a second per 1,000 machines, plus 1 per op | One per op, plus the fallback |
| Connections the relay holds per idle machine | 1 HTTP request, about 20 to 30 KiB (estimate, §10.2.5) | 1 WebSocket, with its goroutines and buffers (similar or slightly more); plus the same long-poll connection for every runner that has not updated | 1 WebSocket |
| Token check, check order, `Rack::Attack` | In Rails, on every read | In Rails, on the read | A copy in Go, or the machine's token in the relay (§3.1 says it never sees it) |
| Idle machines | Nothing new | The tunnel is open at all times (`mode: always`): the relay's memory, its reconnect storms after a restart (one ticket request per machine) and its `holders`/reconcile logic (§8), all designed for a connection that exists while a session does, now cover every machine | As (a) |

**Decision (Alex, 2026-12-10): the long-poll held in the relay (§10.2) is built, and it stays until there is enough reason to remove it. (a) is not a row of the split: it is recorded in §16 as a possible later improvement, with what it would need and what it would save, and with no trigger and no date. (b) stays recorded and not recommended.** The reasons:

1. **The long-poll in the relay has to exist whatever else is chosen.** The rule of the earlier text of this section holds: every runner without the feature, and every runner whose network breaks WebSockets, keeps the long-poll, and both paths stay until the last old runner is gone. So (a) can only be added to the long-poll, never replace it. Choosing (a) first would still build the long-poll after it, and delay the one goal of row 24: that no web app thread waits on an idle machine.
2. **The long-poll in the relay needs no runner release.** The machines move by the ingress alone (§10.2.4). (a) cannot start to pay off until a runner release has gone out and customers have updated their machines, which is weeks of a mixed fleet, and every one of those weeks still has the long-poll in use by the rest.
3. **(a) saves requests, not connections.** An idle machine holds one connection in either way, so the relay's sizing is the same (§10.2.5). The difference is the web app's load: about 40 short requests a second per 1,000 machines, and that is the whole of (a)'s gain. Production use measures that load (task #337), and nothing in this design acts on the number.
4. **(a)'s costs fall on the parts the platform wants to keep small:** a runner release lane, a second state machine in the runner (poll or wake), `tunnel: always` for idle machines, and a relay that has to be up and connected for a command to be delivered promptly.
5. **Nothing the long-poll in the relay builds is thrown away by (a).** The `X-Aixle-Runner-Wake` header, the Redis subscription per machine and the replace rule are what a later `WAKE` frame sends from: the relay already knows the channel of a machine from its connection's ticket, and the runner's wake is the same "read now" as the end of a wait. The task that adds (a) writes the runner side and the `HELLO` field and leaves the Rails side as it is.

**What (a) would be, if it is ever built** (also in §16; no trigger, no date). The shape is the one the table gives, with these rules kept from the earlier text:

- `WAKE` is a new relay frame type. An unknown type closes the connection with 1002 (§5), so it is **negotiated**: the runner's `HELLO` reply lists `"wake"` in `features` (§5.8's mechanism, no new field and no new relay protocol version), and the relay sends `WAKE` only to a runner that did.
- The runner on that path keeps a `wait=0` read on a fixed interval of 25 s, which is the liveness signal (§10.2.3) and the lost-wake safety net; it falls back to the long-poll at once when the tunnel is lost.
- The platform sets `tunnel: {"mode": "always"}` for the runners that use it, and the relay's memory then follows connected machines, not running sessions.

The alternative, authenticating and counting in Go (a cached check, a second copy of `Rack::Attack`'s windows in Redis), is rejected for the takeover: it would duplicate the check order and the throttle, and the two would drift. It remains open if the request load is ever a problem (§16).

#### 10.2.2 What changes in each part

**The relay** (`runner-relay/`). One handler for `GET /runner/v1/ops` (the mux entry beside the tunnel's and the proxy's), a subscriber for the machines' channels, and metrics. New files in `internal/relay/`: `ops.go` (the handler), `opswait.go` (the subscriber and the table of waiting polls), with their tests; a method on `internal/rails.Gateway` for the short read, following `AuthorizeProxy` (`gateway.go`: the call's headers, the `Observe` hook, a 10 s client timeout). The handler is §10.2's four steps, with these decisions (the `stateless` role that serves it in production is §10.2.6):

- **The query.** The relay parses the query as Rails does (`OperationsController`, `ops.query.json`): only `after` and `wait` count, any other key is ignored, and a repeated key takes its last value. A value is read as `Integer(value, 10)` reads it (so `+25` and `2_5` are integers), `wait` over 25 is 25, and the default is 25. **Every request that Rails would hold, a valid `wait` above 0 by that reading, is held by the relay and forwarded with `wait=0`** (and the last `after`). A request with a bad value (`wait` or `after` that is not an integer of 0 or more, an `after` above 9223372036854775807, a key written as a list or a map such as `wait[]`) is forwarded to Rails **unchanged** and answered as Rails answers: a `wait=0` substituted for a bad `wait` would turn the platform's `400 invalid_request` into a `200`. A valid `wait=0` is forwarded unchanged too. Rails and the protocol do not change.
- **What is forwarded.** The runner's headers as they are (`Authorization`, `X-Aixle-Runner-Protocol`, `X-Aixle-Runner-Version`, the rest of a small allow-list as `authorizationHeaders` in `gateway.go`), and `X-Forwarded-For` as §10.3 builds it: the request's own with the address it came from added.
- **The first answer decides.** The relay waits only when Rails answered `200` and the answer carries `X-Aixle-Runner-Wake`. Every other answer, `200` with ops, `200` with an `update`, `401`, `403`, `400`, `429`, is passed on at once, status, body and the headers of §10.3's list. The platform sets the wake header on **exactly** the answer that has no ops and no `update`, so the relay never has to read a body to decide. A body the relay cannot read is never needed; it passes the answer on unread.
- **An answer from Rails that is not a clean one** (the gateway does not answer, a timeout, a `5xx`) is `502 upstream_unavailable` with `X-Aixle-Runner-Refusal`, as §10.3 does. The runner's loop backs off on it (`runner/internal/machine/loop.go` retries every error that `protocol.Classify` does not call a bug), and 24c's test proves a `502` and a `503` are not classed as a bug.
- **One waiting poll per bearer.** The table of waiting polls is keyed by the SHA-256 of the bearer (never logged, never the token). A new waiting poll **replaces** an older one of the same digest, which answers `{"ops": []}` at once with the headers of a normal answer and does a final read (below). It does not refuse the new one: a runner that retried after a lost connection must get its wait back. `Queue.poll`'s rule that a newer poll of the *environment* ends the older one is kept as it is by the Redis announcement, which the relay publishes after subscribing (as `Queue.announce` does) and which also ends a poll that is held by the gateway, so that both paths agree during the rollout.
- **The subscription per machine.** `opswait.go` owns one `redis.PubSub`, and subscribes and unsubscribes channels on it by name. The channel is `Channel`'s prefix rule applied to the wake header's value (`<prefix>:runner_env_<id>`). A machine's subscription is created by its first wait and dropped 60 s after its last poll ended (a timer per entry, reset by each poll). Messages are dispatched by channel to the machine's waiter. `op_enqueued` ends the wait. `poll_waiting` ends it unless its `poll_id` is the relay's own; anything else that is not a JSON object is ignored, since the final read makes a mistake cost one read, as `Queue.decode` says. A machine whose subscription was not live at its first read subscribes, waits for the confirmation (at most 2 s, as `SUBSCRIBE_TIMEOUT`), and **reads once more** before it waits, which is the one gap-closing read of §10.2 step 3.
- **A broken Redis.** When the subscriber reconnects or fails to receive, the relay ends every wait at once, so each machine makes its final read (an op that was enqueued while the subscription was down is delivered within a read, not at the end of a wait), and waits again on the next poll. Subscribing that fails answers the poll after a 1 s pause by a final read, which is a short poll against Rails, and `/readyz` already fails when the signal subscription is down (§2.4).
- **The end of a wait.** On a message, at the end of `wait`, on a replacement and on drain, the relay makes the final `wait=0` read and answers what Rails answers. If the runner's connection is gone (the request's context is cancelled) the relay makes **no** final read: that read would be recorded as the machine's sign of life (§10.2.3) for a machine that is not there.
- **No cap on waiting polls, for now** (Alex, 2026-12-10). The relay holds every poll it is given; the pod is sized by measurement (§10.2.5) and scaled by `runner_relay_ops_waiting`. There is no per-IP cap either (§10.2, Alex, 2026-11-19).
- **Drain.** On `Drain` (§5.4) the relay ends every wait with its final read, answers new ops requests `503`, and `/readyz` fails; the 30 s of the drain are enough, since a wait ends at once.
- **No `WriteTimeout`.** `http.Server` in `cmd/aixle-runner-relay/main.go` has only `ReadHeaderTimeout`; the handler keeps it so, and the proxy's per-write deadline model (§10.3) is not used here: an answer is a few hundred bytes.
- **Metrics** (names proposed): `runner_relay_ops_requests_total{result}` with `passed` (answered at the first read), `woken`, `timed_out`, `replaced`, `drained`, `gone` (the client left), `unavailable`; `runner_relay_ops_waiting` (gauge, the metric the relay is scaled by); `runner_relay_ops_subscriptions` (gauge); `runner_relay_ops_wait_seconds` (histogram); `runner_relay_ops_wake_lag_seconds`, the time from the message's arrival to the answer; and the existing `runner_relay_rails_request_seconds` with a new endpoint label `ops`. A request is logged with the machine's environment id, the result and the duration, never the query or a token.

**The web app** (`app/controllers/runner_gateway/v1/operations_controller.rb`, `Runners::Infrastructure::Operations::Queue`):

- **`X-Aixle-Runner-Wake: runner_env_<id>`** is set on the `200` answer of a request whose `wait` is `0`, when `ops` is empty and no `update` is offered. `Queue.channel_for` gives the name, so there is one copy of it. It is not part of the protocol a runner needs: a runner ignores it, and `PROTOCOL.md` §5.4 says so in one line. The wait branch of `OperationsController#index` is untouched in row 24 (the gateway still answers `wait>0` until the ingress has moved), and `Queue.poll`'s `wait=0` branch (`deliver!`, neither waiting nor announcing) is what the relay's reads use.
- **`X-Forwarded-For`.** The relay's forward carries the runner's address in `X-Forwarded-For`, and `Rack::Attack` must count it (`req.ip` in `config/initializers/rack_attack.rb`: `runner-gateway/ip`, 3,000 a minute; the per-credential 600 a minute is by bearer and needs nothing). `req.ip` is `ActionDispatch::RemoteIp`'s answer, which skips the proxies it trusts, by default the private ranges (loopback, `10/8`, `172.16/12`, `192.168/16`, the IPv6 equivalents). Row 25 relies on this for proxy authorizations already. 24a **verifies** it with a request test (a forwarded address from a trusted peer is the counted IP, from an untrusted peer it is not) and, if the cluster's pod range is not in the default list, adds `config.action_dispatch.trusted_proxies` from a setting (`RUNNERS_TRUSTED_PROXIES`, a comma-separated list of CIDRs, default the Rails defaults) in `config/settings.yml`. Trusting a range that the internet can reach would let any client choose the IP the throttle counts, so the setting names the in-cluster ranges only, and the same list is what the ingress needs (§10.2). Built in 24a: `Rack::Attack`'s `req.ip` is Rack's own, which has its own trusted list, so `config/initializers/runner_trusted_proxies.rb` adds the ranges to Rack's and to Rails' alike.
- **PROTOCOL.md §5.4** says who holds the wait: "the platform", with the gateway's held request and the relay's two reads as the same behaviour for a runner. Its fixtures do not change: the runner's wire does not.

**The runner.** **No change, and no runner release,** for the chosen way. A runner at any released version works on either path. (The staging check uses the current release.) Row 24's pieces do not touch `runner/`.

**`aixle-infra`.** Its own task, done by Alex and the board manager as for row 25, not an agent's task (row 24b). What it adds is in §10.2.6: the scalable Deployment `runner-relay-stateless`, its Service, the ingress routes for `/runner/v1/ops` and `/runner/v1/proxy/` to that Service, the disruption budget and the alerts. The ops route is `Host(<the gateway's hosts>) && Path('/runner/v1/ops')`, on `TRAEFIK_ENTRYPOINT`, with no `terminal-auth` middleware (the runner's bearer is checked in Rails), at an **explicit priority above the gateway's `/runner/v1` route** (above 100 on staging, as the tunnel's route is, §2.3), and the same hosts as the gateway's route. Both Deployments take `RUNNER_RELAY_GATEWAY_URL` pointing at what serves the short reads (the gateway Service until row 26, then the web Service); the entrypoint timeouts must not cut a 25 s request (the default `idleTimeout` is longer; row 24b checks). The routes are added and removed without a deploy of Rails or of a runner. The proxy's route needs no new matching rule: it is the route to `runner-relay` that row 25 added, pointed at the other Service. A weighted split (Traefik's weighted service, a share of requests to the relay and the rest to the gateway) is allowed for the first production days: a machine's polls then alternate between the two, and the Redis announcement of the replace rule above is what makes that safe.

#### 10.2.3 Liveness and offline detection

A runner's liveness is the sign of life the gateway records on every authenticated request (`RunnerGateway::V1::ApplicationController#record_heartbeat`, written at most once per `Liveness::RECORD_EVERY`), and a machine is online while that is within `RunnerEnvironment::ONLINE_WINDOW` (90 s). Nothing about this changes, because every read the relay makes is a real request to Rails with the runner's own bearer:

- An idle machine's polls make a read at the start and at the end of each cycle of up to 25 s, so a sign of life reaches Rails at least every 25 s plus the relay's reads' latency, well inside 90 s. On the held path it is the same (the request's start, then its end).
- **A machine that goes away while its poll waits** makes no read: the relay sees the connection close and ends the wait with no final read (§10.2.2). It goes offline 90 s after its last read, as it does today. A held connection is **not** a liveness signal, and no code in the relay writes one.
- **The ops service is down or unreachable:** no machine's reads reach Rails, and every machine goes offline after 90 s, which is true for the machine's own view: it cannot reach the platform. A runner retries with backoff (1 s growing to 30 s). The recovery is a first poll per machine, spread by the runner's backoff jitter. **Since row 24 this service is on the path of every command, so what follows from its loss is written here and is why ops get a Deployment of their own with at least two replicas (§10.2.6).**
- **Rails is down:** the relay answers `502 upstream_unavailable` without a wait. The runner backs off.
- **Redis is down:** waits end at once and become short polls (§10.2.2), so delivery continues at about the runner's backoff speed and liveness is unaffected. The reconcile pass already needs Rails, not Redis (§14). The validation on staging confirmed it: each pod noticed the broken subscription on its own, and the waits open at the break ended at once.
- The tunnel is still not a liveness signal (§3.2) and no change is made to it.

**What an outage of the ops path sets off, in order** (the times are the constants of the platform, not measurements):

| After | What happens | Where it is set |
| --- | --- | --- |
| 0 | Nothing reaches a machine: no command (`container.start`, `status`, a session's ops) is delivered, and no read records a sign of life | §10.2 |
| 90 s | Every machine is **offline** (`RunnerEnvironment::ONLINE_WINDOW`); a launch on a runner finds no online machine and fails | `DESIGN.md` §6.7; `Runners::Selection` |
| about 2.5 min | The reconciler of row 28 retires every **idle warm `coder` environment**, **its workspace included**: an idle environment that no session holds and nobody hears within `ONLINE_WINDOW` is retired (`Adapter#retire_unheard!`). The next launch is a cold start (minutes), not a warm one (seconds) | `runner-coder.md` §18; `DESIGN.md` §15 row 28 |
| 15 min | `Runners::ContactLoss` fails every **running runner session** whose machine has not been heard (*"Runner environment lost contact for 15 minutes."*) | `Runners::ContactLoss::GRACE`; `DESIGN.md` §6.7 |

A short outage costs nothing lasting: the third row starts after 2.5 minutes. A loss of **one pod** of two costs nothing at all if the survivor carries the load (§10.2.6). A rolling update must not look like an outage either, so the update keeps one ready pod at every moment (§10.2.6). Alerts on the ops path therefore page at the first minute, long before the second row.

#### 10.2.4 The rollout

1. **Both paths exist until the last old process is gone.** The gateway keeps `OperationsController`, its wait and its announcement through rows 24 and 25. The relay and the gateway speak the same Redis channel and the same messages, so a runner can be answered by either, and the replace rule holds across them.
2. **Machines move by the ingress alone.** The route of §10.2.2 (to the scalable Deployment of §10.2.6) is added on staging first, and removing it is the way back. No runner is touched and no machine is registered again. A wake message sent while a machine is held by the gateway is heard by the gateway's poll, and while held by the relay by the relay's: both subscribe.
3. **Production** takes the route after staging has run for a period Alex chooses and the failure checks of §10.2.3 have passed on staging (row 24c). The measurements and the alert thresholds are taken from production use afterwards, in task #337, and production starts on staging's provisional thresholds. The weighted split is optional for the first days.
4. **A runner release is not needed**, and so no runner lane is involved. (Variant (a) later would need a `runner-v*` release, a minor version, and the platform's pin and `recommended_version` as for any runner change: the lane of `DESIGN.md` §14.2.)
5. **The end of the web app's wait** is not in row 26 (§10.4.2, decision 1, task #356): the held branch stays as the way back and for the setups with no relay in front (Compose, an installation with no `stateless` route), because a `wait` treated as `0` would make a runner without the relay poll in a tight loop. It is recorded in §16. The publisher side (`Queue.wake`) stays in any case: the relay listens to it. `PROTOCOL.md` §5.4 keeps its words, and its "Waiting" bullet says the platform holds the request.

#### 10.2.5 Sizing

Production figures are not used here; the sizing is a method and an estimate that task #337 checks from production use. The staging validation (row 24c) does not.

- **What one waiting poll holds in the relay:** a connection (one file descriptor), the `net/http` server's read and write buffers (4 KiB each), a goroutine, a timer, an entry in the waiting table and in the subscription table (a few hundred bytes), and a share of one Redis connection. The estimate is 20 to 30 KiB, so 1,000 machines are about 30 MiB and 10,000 about 300 MiB. task #337 measures the real number in production as the pod's memory over `runner_relay_ops_waiting`.
- **Limits:** the pod's memory limit is what the tunnel and the proxy need (§14; "16 MiB per machine at full windows" is the tunnel's worst case, not the poll's) plus the estimate above times the waiting polls the pod must carry; `GOMEMLIMIT` at 90% of it; the file descriptor limit at least twice that number. There is no cap in the relay: the number comes from the production measurement in task #337 (pod memory over `runner_relay_ops_waiting`) and the pod count follows `runner_relay_ops_waiting`. **Each `stateless` pod is sized to carry the whole fleet's waiting polls and proxy streams alone,** because the loss of one of two pods doubles the other's load (§10.2.6). **The proxy's streams** add to that: a forward holds two connections (the runner's and the upstream's), two goroutines and the copy buffers, about one such stream per running runner session and not per machine, an estimate of 100 KiB each that task #337 measures in production as pod memory over `runner_relay_proxy_in_flight` while sessions run. The proxy has no cap of its own (it has none today); the file descriptor limit counts both its connections, and an alert on `runner_relay_proxy_in_flight` is the bound until the measurement says otherwise. A call can last 15 minutes, so the streams in flight are those of the sessions running, not a rate.
- **Redis:** one connection for the machines' subscriptions, with a channel for each connected machine, and one `PUBLISH` per waiting poll for the announcement: 0.04 a second per machine.
- **The web app:** two short reads per machine per cycle (§10.2); §10.4.5 records the web Puma's thread use in row 26 (the threads are not sized there); task #337 records the rate in production.
- **Redis with more than one `stateless` pod:** a machine's polls reach pods in turn, so each pod holds a subscription for each machine it served in the last 60 s: up to (pods × machines) channel subscriptions, and each `op_enqueued` is delivered to every pod subscribed to that channel. With two pods this doubles the subscriptions, not the connections (one `PubSub` connection per pod). Row 24c records `runner_relay_ops_subscriptions` per pod.

**Row 24c: results of the validation (staging, 2026-12-11).** QA ran two rounds on `runner-relay-stateless` (two replicas) with real machines running `aixle-runner` 0.6.1 in a test project; the board manager made the relay's dependencies unreachable. Everything created was removed and staging ended as it started: two ready pods and the routes in place. Redis and Rails were made unreachable for the relay's pods only, never for the platform.

| Check | Result | How it was done |
| --- | --- | --- |
| A machine that stops goes offline within 90 s (§10.2.3) | Pass | A machine was killed hard; the platform showed it offline about 90 s after its last sign of life. |
| One `stateless` pod lost | Pass | The pod's waiting poll was ended in about 12 s and the machine's next poll waited normally on the other pod. All session callbacks during the loss answered `200`; no machine went offline. |
| Rolling update of `runner-relay-stateless` | Pass | One pod stayed ready at every moment; the polls on the ended pods were drained in under 17 s and made again. All session callbacks answered `200`; no machine went offline. |
| Redis unreachable for the relay | Pass | The network path from the relay to Redis was blocked. Polls became short ones (about 2 s each), a session started during the outage received its command in a few seconds and finished, machines stayed online, and waits of 25 s came back after the path was restored. The waits in progress at the moment of the break ended at once (§10.2.3). |
| Rails unreachable for the relay | Pass | The `stateless` pods' gateway address was set to a closed port for about 2.5 minutes (a rolling update), then set back. Ops and proxy answered `502 upstream_unavailable` at once, with no wait (`runner_relay_ops_waiting` stayed 0). The machines stayed online and backed off with growing, jittered delays (about 0.5 s up to about 55 s). After the address was restored, polls waited 25 s again and the proxy answered as before. |
| Proxy: a short callback during an update, and a callback started after a pod is lost | Pass | Every callback in those windows answered `200` and reached the surviving pod. |
| Proxy: a long stream on the ended pod is cut, the count of `{result="cut"}`, the agent's retry | **Not run** | No endpoint behind the proxy on staging holds an answer open, and a slow endpoint or a held connection was not built for one check. `{result="cut"}` stayed 0 through the other checks. Production covers it: the count is watched after the production route, in the task that takes the measurements below. |
| Request rate to the web app per 1,000 machines | Not recorded | Only a partial read was taken (about 0.13 requests a second across both pods, with the machines still starting), too few machines and no quiet window to scale from. |
| Memory per waiting poll (pod memory over `runner_relay_ops_waiting`) | Not recorded | Staging had 3 waiting polls fleet-wide. The pods' working sets were 3.6 to 6.0 MiB with about 1 MiB of noise, so the per-poll figure cannot be told from the noise. The estimate of 20 to 30 KiB stands. |
| `runner_relay_ops_subscriptions` per pod | Recorded | 1 to 4 per pod for 3 machines, in 5 snapshots, in line with the up-to-(pods × machines) bound above. |

**The measurements and the alert thresholds come from production use.** Staging has too few machines for the rate and the memory per waiting poll, so a separate task records them after the production route. Production starts on staging's provisional alert values until that task's numbers replace them. No bug was found, and none was filed.

#### 10.2.6 The scalable Deployment, and the `stateless` role (Alex, 2026-12-10)

After row 24 the relay is on the path of every command, and the chain of §10.2.3 starts at its loss. The proxy of §10.3 is on the same path for the agents' callbacks: while it stays on the tunnel's single replica, an outage of that replica breaks the callbacks of every running runner session. The line between what runs where is **what can run on many replicas and what cannot**, not "ops and the rest":

- **Can run on many replicas (no machine-to-pod state):** the ops long-poll `/runner/v1/ops` and the callback proxy `/runner/v1/proxy/`. Both need the same configuration: the gateway URL and the runner's own bearer, which they pass on. Ops also need Redis (the wake and the announcement). Neither needs the internal token or the ticket key.
- **Cannot, until row 27 (§11):** the tunnel, the `/t/` edge, the reconcile pass and the signal subscription. A machine's connection lives in one pod, and these need the ticket key and the internal token.

**Two Deployments of one image (Alex, 2026-12-10).** The tunnel's Deployment `runner-relay` stays **one replica** and keeps the tunnel and the `/t/` edge. The second, **`runner-relay-stateless`**, serves ops and the proxy with **at least two replicas**. A rolling update and the loss of one pod must not leave ops or the proxy unserved.

**The names.** The role is `RUNNER_RELAY_ROLE=stateless`; the Deployment, its Service and the alerts use the same word, `runner-relay-stateless`. The default role stays **`full`**: everything in one process, which Compose, self-hosted installs and the ingress route's way back need (and what the relay runs today). **No third role is added for the tunnel's pod:** it keeps running `full`, and the ingress, not the process, decides that it is reached for the tunnel and `/t/` only. That keeps the way back (move a route to `runner-relay`) a route change, and avoids a role that would only turn things off. When row 27 lets the tunnel run on many replicas, the two Deployments can become one again (§16).

| | `RUNNER_RELAY_ROLE=full` (default) | `RUNNER_RELAY_ROLE=stateless` |
| --- | --- | --- |
| Routes in the mux | tunnel, `/t/` edge, callback proxy, `/runner/v1/ops` (so a port-forward serves the staging check, and a route can be moved back to it) | `/runner/v1/ops` and `/runner/v1/proxy/` only; every other path is `404` |
| `RunSignals`, `RunReconciler` | run | **not started** (`signalsExpected` and `reconcileExpected` stay false, so `Ready` ignores them already) |
| Tunnel `Drain` (GOAWAY) | yes | nothing to send; `Drain` still ends the ops waits (§10.2.2) and fails `/readyz` |
| Required configuration | as §2.2 | `RUNNER_RELAY_REDIS_URL`, `RUNNER_RELAY_REDIS_CHANNEL_PREFIX`, `RUNNER_RELAY_GATEWAY_URL`. **Not required, and not given to the pod:** `RUNNER_RELAY_TICKET_KEY`, `RUNNER_RELAY_INTERNAL_TOKEN`, `RUNNER_RELAY_RAILS_URL` |
| `/readyz` | Redis, signals, reconcile (§2.4) | Only that no drain is under way. **Neither Redis nor Rails is checked** (decided in row 24a). Redis is one for every pod, so a check of it would take all of them out of the Service at the moment a Redis outage needs them: the waits become short polls and the proxy does not use Redis. A Rails outage is answered with `502` to the runner, which backs off. The subscriber's state is the gauge `runner_relay_ops_subscriber_up`, which an alert reads |

Where it goes: `internal/config` (`Role`, and the required-variable check per role, with a table test in `config_test.go`), `cmd/aixle-runner-relay/main.go` (start the background loops only for `full`), `internal/relay/server.go` (`Handler` registers by role; `Ready` returns at once for `stateless`, once no drain is under way). Unknown role value: the process refuses to start with the other configuration errors. **The proxy handler (`proxy.go`) must not touch the tunnel's registry or the machines' state:** it uses the gateway and the upstream only, which 24a pins with a test that builds a `stateless` server with no ticket key, registry entries or Rails client and runs a proxied request through it.

**The per-bearer replace rule across pods.** The table of waiting polls is per pod, so the local replace (§10.2.2) covers two polls of one machine that reach the same pod. Two that reach different pods are covered by the Redis announcement, which already crosses pods: the new poll subscribes, **publishes `poll_waiting` with its own `poll_id`**, and the older poll on any pod, which is subscribed to the same channel, hears an id that is not its own and answers `{"ops": []}` after its final read. This is what `Queue.poll` and the relay's own announcement filter do, and the same message already ends a gateway-held poll during the rollout, so nothing new is added for pods. Two requirements follow, both tested in row 24a: the `poll_id` is random per poll (never per pod or per machine), or a pod would take its sibling's announcement for its own; and a poll announces only after its subscription is confirmed, or the older poll could miss the message. A lost announcement costs two waiting polls for one machine until the older one's `wait` ends (25 s at most): both answer correctly, and a command is taken by whichever reads first because `deliver!` is atomic in Rails. The proxy has no such rule: each request is independent.

**What a rolling update or a lost pod does to a long proxy stream.** An MCP call through the proxy can run 15 minutes (§10.3), and no pod can keep it alive across its own end. Today's single relay cuts it in the same way: on SIGTERM `main.go` drains the tunnel connections (`drainTime`, 30 s) and then calls `Shutdown` with 5 s, so a proxy stream that is still open is closed at the end of that window, and a lost pod resets it at once. The difference is the size of the break:

| | Today (one `full` relay) | `runner-relay-stateless`, two or more replicas |
| --- | --- | --- |
| A rolling update | Every proxy stream open at that moment is cut, and a callback made while the one pod is not ready fails (`maxUnavailable: 0` means the new pod is ready before the old ends, so new requests are served) | Streams on the pod being ended are cut, those on the others are not; each pod's end is followed by the next, so a long call that started before the update is cut once, as today. New requests go to a ready pod throughout |
| A lost pod | Every proxy stream and every callback fails until the replacement is ready (a minute or more) | Streams on that pod are cut; callbacks go to the other pods at once |
| What the agent sees | A broken stream, or `502` | The same, for fewer streams and a shorter time |

So the proxy is **no worse than today and better in the lost-pod case**, and a long call is still lost in a rolling update. The design does not try to prevent that. It makes the cut as late as the grace period allows: in the `stateless` role the shutdown ends the ops waits at once, stops accepting, then waits **up to `terminationGracePeriodSeconds` minus the `preStop` and the final 5 s** (the same 30 s `drainTime` as today) for proxy requests to finish before `Shutdown` closes them. That lets short and medium callbacks, which are most of them, finish instead of being cut at 5 s as today. `runner_relay_proxy_requests_total` gains a `result="cut"` for a request ended by the shutdown, so task #337 can count what an update costs. The agents' MCP clients retry a failed call; that is outside this design and a measured question for task #337 (what share of calls an update cuts).

**What `aixle-infra` adds** (row 24b; staging first):

- **A Deployment `runner-relay-stateless`** with `RUNNER_RELAY_ROLE=stateless`, **at least two replicas** (a fixed count, no autoscaler in this row), `RollingUpdate` with `maxSurge: 1` and `maxUnavailable: 0`, `terminationGracePeriodSeconds: 45` (the 30 s drain plus the `preStop` and the 5 s shutdown; ops waits end at once), a `preStop` sleep of 5 s so the Service's endpoints drop the pod before it stops taking requests, a readiness probe on `/readyz` and a liveness probe on `/healthz` (`:9090`), and **topology spread or pod anti-affinity** across nodes so two pods do not share one. Requests and limits are sized by §10.2.5 for the **whole** fleet's waiting polls and proxy streams on one pod.
- **A Service `runner-relay-stateless`** (`:8080`, and the scrape of `:9090`).
- **Two routes to that Service:** `/runner/v1/ops` (§10.2.2) and `/runner/v1/proxy/` (§10.3, which today goes to `runner-relay`). The tunnel's routes stay on `runner-relay`. The proxy's route moves in the same row as ops, after the staging check of 24a's port-forward: it is a route change with no runner change, and removing it puts the proxy back on the `full` relay.
- **A PodDisruptionBudget** `minAvailable: 1` (a node drain keeps one pod; raise it with the replica count).
- **A NetworkPolicy rule** for Traefik's namespace to `:8080` and the scrape to `:9090`, and the pods' calls to the gateway, the upstreams of the proxy's routes (as the relay's rule of row 25 allows today) and Redis.
- **Alerts** (proposed): ready pods below 2 (warning) and equal to 0 (page), at once and not after the 90 s; for ops, `runner_relay_ops_requests_total{result="unavailable"}` above 0 for a few minutes, `runner_relay_ops_waiting` above a threshold taken from task #337's measurement (the relay has no cap), the `5xx` share of `runner_relay_rails_request_seconds{endpoint="ops"}` and `runner_relay_ops_subscriber_up` at 0 for a few minutes (which is also what a Redis outage looks like); for the proxy, `runner_relay_proxy_requests_total{result="unavailable"}` above a few percent of the rate, `runner_relay_proxy_in_flight` above a threshold taken from task #337's measurement (the proxy has no cap of its own), and a rise in `{result="cut"}` outside a rollout; and a fall in the share of machines online, if the platform exposes one.

**Why a rolling update and a lost pod leave ops and the proxy served.** An update starts a new pod and waits for its readiness before it ends an old one (`maxUnavailable: 0`); with two replicas one is always ready. When an old pod is ended, `preStop` lets the Service drop it, then SIGTERM ends its ops waits at once (each makes its final read and answers) and the runners poll again, to the other pod. A pod that is lost without a drain resets its connections: the runner sees a transport error, backs off 1 s with jitter (§10.2.2) and polls again; the Service no longer lists the pod once its readiness fails; the 90 s window is far longer than that. The survivor carries every machine until the replacement is ready, so the caps and limits are per pod for the whole fleet. The reconnect of every machine to the survivor is spread by the runners' jitter, and a machine's first poll on a pod makes three short requests instead of two (§10.2), a brief rise the validation measures.


### 10.3 The callback proxy

*Built in row 25.* `RunnerGateway::V1::ProxiesController` did three things in one thread: it authenticated and
checked the route and the session key (`Runners::Interface.proxy_holder`), it forwarded the request, and it
streamed the answer. The first is short and stays in Rails; the other two are the relay's.

1. **The authorization.** The relay sends the gateway `POST /runner/v1/proxy-authorizations`
   (`RUNNER_RELAY_GATEWAY_URL`, the in-cluster address, since it carries the runner's own bearer and not the
   internal token). It is a gateway endpoint, so the standard check order, the flag and `Rack::Attack` apply, and
   it counts as the request it replaces. It takes no body. It carries:
   - the runner's headers as the request had them: `Authorization`, `X-Aixle-Runner-Protocol`,
     `X-Aixle-Runner-Version`, and the headers the route's key is read from (`X-Session-Id`, `X-Session-Key`,
     `X-Agent-Key`, `X-Git-Key`, `X-Azure-Git-Key`, `X-Cloud-Key`);
   - in the query, `route`, `method` and `path`, the path below the route as it was sent (percent-encoded);
   - `X-Forwarded-For`: the request's own, with the address it came from added, so that `Rack::Attack` counts the
     authorization per runner IP.

   `ProxyAuthorizable` holds the checks both controllers make: `Runners::Interface.proxy_route` and the route's
   `allows?`, then `proxy_holder` with `proxy_key_header`. (This section named `Runners::Proxy.holder` before
   the layering of `runner-layers.md`; the code's names win.)
2. **The answer.** A refusal is the existing one (`404 route_not_allowed`, `403 session_not_on_environment`, the
   common ones of PROTOCOL.md §3), with `X-Aixle-Runner-Refusal`. Otherwise `200` with `Cache-Control: no-store` and
   `{"upstream": "<the route's hosted address, with the path below a prefix route>", "headers":
   {"X-Aixle-Runner-Environment": "<environment id>"}}`, with no query: the relay adds the request's own.
   The relay passes any answer but `200` on exactly as Rails gave it (status, `Content-Type`,
   `X-Aixle-Runner-Refusal`, `Cache-Control`, `Retry-After`, `WWW-Authenticate`, body), a `429` included. A gateway
   that does not answer, or answers what the relay cannot read, is `502 upstream_unavailable` with the refusal
   header.
3. **The forward.** The relay serves `ANY /runner/v1/proxy/:route/*` (ahead of its router, which would redirect a
   path with `..` or `//`: the path is the agent's, and the gateway decides). It forwards the request, body
   streamed, to the address, and streams the answer back, flushing each chunk. No thread or database connection of
   Rails is held while it streams. On the wire it keeps what the controller did:
   - the methods `GET`, `HEAD`, `POST` and `DELETE` (the gateway refuses the others);
   - the hop-by-hop headers and the ones `Connection` names, the bearer and the `X-Aixle-Runner-*` headers dropped
     from the request, and the hop-by-hop headers and `Content-Length` from the answer;
   - the agent's `Accept-Encoding`, or `identity`, and no decompression;
   - 5 s to open the connection, and 900 s without data (`DefaultProxyReadIdle`), counted in both directions.
     Before the answer has started the cut is `502 upstream_unavailable`; after it, the stream ends;
   - full duplex (`ResponseController.EnableFullDuplex`), so an upstream that answers before it has read the whole
     request does not have the forward cut when the relay writes the answer's header;
   - a write deadline of 60 s on each write of the answer to the runner (`DefaultProxyWriteTimeout`): a runner that
     stops reading ends the request, and does not hold the relay's goroutine, the upstream connection and the
     upstream's thread until TCP gives up;
   - the 2 MiB cap of PROTOCOL.md §2: the `413` (plain text, not the JSON shape, no refusal header) is answered
     before the gateway is asked when the request declares a longer body, and when a body of unknown length passes
     the cap while it streams. The ingress or the relay caps the body, so the web app does not.

   `runner_relay_proxy_requests_total{result}` (`forwarded`, `refused`, `too_large`, `unavailable`) and
   `runner_relay_proxy_in_flight` count them, and each request is logged with its route, method, status and
   duration, never its path or query.

**What does not move:** the upstream endpoints themselves. An MCP call that runs 15 minutes still holds a
thread in the process that serves `/action_mcp`; the takeover moves the *proxy's* wait out of the gateway and
leaves the upstream's cost where hosted agents already put it (the MCP process, `config/puma_mcp.rb`). The
relay's forward to `mcp` targets that process's address as the gateway's does today.

**The rollout.** `ProxiesController` keeps its own forward, in row 26 too (§10.4.2): it is the way back if the ingress route of
`/runner/v1/proxy/` is moved back to the gateway. The route is an `aixle-infra` change made outside the row, with
the relay's `RUNNER_RELAY_GATEWAY_URL`. A runner does not change.

### 10.4 Removing the `runner-gateway` deployment

*Designed in row 26's task (#356, "Runners 26"). Alex's decisions (2026-12-16): cut it now, without waiting for a production measurement; the web app's threads are not sized in this row, since runners are few and a load problem is handled when it shows.*

After rows 24 and 25 the gateway serves only short requests, so it is the web app's own Puma under another name: the same image, the same code and settings, the same `Rack::Attack` rules (`config/routes.rb` is the only difference in what a request meets). The row removes the process, not the endpoints.

#### 10.4.1 What the code shows

- **The gateway differs from the web process in four things only:** the routes it draws (`AIXLE_PROCESS_MODE=runner_gateway`), the Action Cable mount it leaves out (`config/application.rb`), Puma's `http_content_length_limit` of 2 MiB (`config/puma_runner_gateway.rb`) and its own thread budget and port. The controllers are `ActionController::API` with no session and no CSRF; middleware, `Rack::Attack`, Sentry, `config.hosts`, `force_ssl` and the trusted proxies come from the shared configuration.
- **There is no Rails test of the `413`.** `runner/protocol/fixtures/README.md` says no test sends a body through Puma. So the task's "the test of the `413` moves" has nothing to move: the check becomes a staging check of the Traefik middleware (26b), and the README row names Traefik instead of Puma.
- **Two `RUNNER_GATEWAY_*` families exist, and none is in `config/settings.yml`.** `RUNNER_GATEWAY_PORT/_MAX_THREADS/_MIN_THREADS/_PIDFILE` are read raw by `config/puma_runner_gateway.rb` (and `RUNNER_GATEWAY_PORT` by Compose, `.env.example`, `bin/runner-local` and `bin/runner-relay`). They are listed in `docs/reference/configuration.md`, its portal copy and `READ_OUTSIDE_SETTINGS` in `test/config/configuration_reference_test.rb`. `RUNNER_RELAY_GATEWAY_URL` is the relay's variable and stays (below).
- **Without the relay in front, a runner that sends `wait=25` to the web app is held by `Queue.poll` as today, and the same app answers the proxy through `ProxiesController#forward`.** Compose (`bin/runner-local` registers the runner against the gateway's port) and any installation whose ingress has no route to the relay's `stateless` role depend on that. If the web app treated `wait` as `0`, the runner (`runner/internal/machine/loop.go`) would repeat its poll at once with no pause, because an empty `200` is a normal answer to it, and would hammer the platform.

#### 10.4.2 Decisions

1. **The ops wait stays in the web app in this row** (the question of the task's item 3). §10.2.4 (5) planned to treat `wait` as `0` in row 26; it does not, for the last bullet above, and because the held branch is the way back of §10.4.3: with the ingress route of `/runner/v1/ops` moved to the web Service, runners keep working, though each held poll takes a web thread. Taking the wait out is recorded in §16, to be done when no supported setup reaches the web app without the relay (Compose would put the relay on the runner's URL first). Row 26 does not touch `Queue.poll`, `OperationsController`'s `reauthenticate`, `Queue.announce` or `PROTOCOL.md` §5.4.
2. **`ActionController::Live` and the forward stay in `ProxiesController`**, for the same reason: it is the proxy's way back (§10.3's rollout) and the only proxy in Compose. `ProxiesController`'s thread note changes to the web app's. Removing it goes with decision 1.
3. **The web app draws `/runner/v1/*` in every process.** `config/routes.rb` draws `runner_gateway` first in the default branch, beside `mcp`, `client_api` and `web`. `/up` is defined once above. The web routes hold no catch-all that could shadow `/runner/v1` (checked), and the first-drawn rule keeps it so. The `AIXLE_PROCESS_MODE` branch stays until the gateway process is gone (26e), so the gateway keeps working as it does through 26a to 26d.
4. **The 2 MiB cap is a Traefik `buffering` middleware** with `maxRequestBodyBytes: 2097152` and a small `memRequestBodyBytes`, **no response buffering** (`maxResponseBodyBytes` unset, so a streamed proxy answer through the web app is not held), on the route that sends `/runner/v1` to the web Service. It is not on the ops, proxy and tunnel routes: those go to the relay, which has its own limits (`PROTOCOL.md` §2). The web app gets no body limit of its own: Puma's `http_content_length_limit` would apply to every upload, which this row does not own. 26e rewrites `PROTOCOL.md` §2 to say that the ingress (or the relay) answers the `413`.
5. **The relay's `RUNNER_RELAY_GATEWAY_URL` points at the web Service**, in both relay Deployments, before the route moves (26b). The variable keeps its name: it is the address of the endpoint that answers the relay's short reads and authorizations, and a rename would touch the relay, both charts and Compose for nothing. Compose points it at the web port, as `RUNNER_RELAY_RAILS_URL` already is.
6. **The thread budget is not changed.** The web app takes the gateway's short requests (§10.2: about two per machine per 25 s, plus results, heartbeats and proxy authorizations) on `RAILS_MAX_THREADS`. Alex's decision stands; §10.2.5's task #337 records the rate. The row adds a line to the staging check that records the web Puma's queue and thread use while the machines run, so a later task has a number to start from.

#### 10.4.3 The order of the change, and the way back

Each step deploys on its own and leaves the system working. The gateway workload stays, idle, from 26b until 26d, so the way back until then is an `aixle-infra` change with no deploy of the app and no runner touched. In `aixle-infra` the gateway is not a release of its own: it is the `runner-gateway` workload in the `aixle-app` chart's values, turned on per environment, plus its entry in the deploy role's `deploymentNames` (`platform-arc-companions`) and `doc/helm/runner-gateway.md`.

| Step | Who | What | Way back |
| --- | --- | --- | --- |
| **26a** | agent | The web app draws `/runner/v1/*` (decision 3). Nothing else. The gateway still serves every request, because the ingress is unchanged | A revert of the pull request |
| **26b** | Alex and the board manager, staging | `RUNNER_RELAY_GATEWAY_URL` of both relay Deployments to the web Service; the `buffering` middleware; the route of `/runner/v1` on the gateway's hosts to the web Service (same explicit priority as the gateway's route has, below the ops, proxy and tunnel routes) | Put the route and the URL back |
| **26c** | Alex and the board manager, production | The same as 26b, once 26b's checks passed | The same |
| **26d** | Alex and the board manager | As soon as 26c's production checks pass, with no period between: remove the `runner-gateway` workload from the `aixle-app` chart's values (its Deployment, Service, NetworkPolicy and alerts go with it), its entry in the deploy role's `deploymentNames` (`platform-arc-companions`) and `doc/helm/runner-gateway.md`, and **the deploy pipeline's restart of the gateway**, which lives outside this repository. The pipeline step goes first, or in the same change: a restart of a missing Deployment fails the pipeline | Turn the workload on again in the values and move the route back; the image still has the Puma file until 26e |
| **26e** | agent | The code of §10.4.4. Deployed only after 26d, because the new image no longer holds `config/puma_runner_gateway.rb`, and a gateway pod that restarted on it would not start | A revert, with the chart reinstalled |

**Whether a way back stays until the web path has run on production (the task's item 1):** yes, from 26b to 26d, for no extra work: the workload is idle, and what 26d removes is the part that cannot be put back by a route. **The period between 26c and 26d is zero (Alex, 2026-12-16):** 26d follows as soon as 26c's production checks pass (§15, 42).

#### 10.4.4 What changes in each part

**The web app (26a).** `config/routes.rb` draws `runner_gateway` in the default branch, and its header comment says the gateway's mode is the one left until 26e. `test/integration/process_mode_routes_test.rb`: the "outside the gateway, `/runner/v1/*` is not routed" test becomes "the web process routes `/runner/v1/*` and MCP"; every endpoint of `GATEWAY_ENDPOINTS` routes by default, and `POST /runner/v1/register` with no credential answers `401`, not `404`. `test/integration/runner_protocol_conformance_test.rb` runs every fixture in both modes, so the end state is covered before 26e removes the other. A request test asserts that an unauthenticated request with a body over 2 MiB is refused by the bearer check before the body is parsed (the risk below); if it is not, the controllers authenticate first by `before_action` and the test only records it. No setting, no change in `config/application.rb`.

**The web app (26e).** The inverse of the table above, as one pull request:

- `config/routes.rb` loses the `AIXLE_PROCESS_MODE` branch and its comment; `config/application.rb` loses the Action Cable exclusion; `config/routes/runner_gateway.rb`'s header no longer says "only by the gateway's Puma".
- Delete `config/puma_runner_gateway.rb` and the `runner_gateway` line of `Procfile.dev`. `test/config/thread_budget_test.rb` drops it from `PUMA_FILES`.
- `RUNNER_GATEWAY_*` and `AIXLE_PROCESS_MODE` leave `docs/reference/configuration.md`, its copy `app/frontend/pages/Docs/data/pages/config-schema.md` (the test keeps them identical) and `READ_OUTSIDE_SETTINGS` in `test/config/configuration_reference_test.rb`; `.env.example` loses `RUNNER_GATEWAY_PORT`.
- Compose: the gateway port line and `RUNNER_GATEWAY_PORT` of the `web` service go, `CONTAINER_ASSET_HOST`'s comment no longer names the gateway, and the relay's `RUNNER_RELAY_GATEWAY_URL` is `http://127.0.0.1:${PORT:-4000}`. `bin/runner-relay` and `bin/runner-local` use `PORT`. `docs/project/worktree-stack.md` and the passing mentions in `docs/architecture/` lose the port.
- Tests: `test/support/process_mode_helper.rb` goes and with it `include ProcessModeHelper::RunnerGateway` in the ten `runner_gateway_*` and conformance tests and the `with_process_mode` blocks in `test/integration/rack_attack_test.rb`: they run on the default routes. `test/integration/process_mode_routes_test.rb` goes, its routing assertions kept in a short `runner_routes_test.rb` if 26a's version is not enough. The tests keep their file names (they name the controllers' namespace, which stays: `RunnerGateway::V1` is a code name, not a process, and renaming it is not part of this row).
- Comments that say "its own Puma" (`app/controllers/runner_gateway/v1/application_controller.rb`, `proxies_controller.rb`, `operations_controller.rb`) are corrected. `ProxiesController`'s thread note says the web app's.
- Documents: `runner/protocol/PROTOCOL.md` §2 (the `413` is answered by the ingress or the relay, in front of the application), the `413` row of `runner/protocol/fixtures/README.md`, `app/frontend/pages/Docs/data/pages/api-guide.md` (line about "the runner gateway's own port") and `runners.md` (self-hosted: the machine must reach `/runner/v1` on the platform's host), and `docs/user-guide/runners.md` if it names the port.
- `CHANGELOG.md` (operators): the gateway process and `RUNNER_GATEWAY_*` are gone; `/runner/v1` is served by the web process; an installation that routed it to the gateway's port routes it to the web port, and should cap request bodies at 2 MiB in its proxy.

**The runner.** No change, no runner release: the URL, the paths and the answers are the same.

**`aixle-infra`** (26b to 26d; Alex and the board manager, not an agent's task): the Traefik middleware and routes, the relay's URL, the chart's removal, its doc and the pipeline step, as the table says. The route's hosts are the gateway's, so `config.hosts` (`Settings.app.allowed_hosts`) must list them for the web app: the gateway process read the same list, so this is a check, not a change.

#### 10.4.5 Staging checks

26a (after deploy, from inside the cluster to the web Service): `GET /runner/v1/machine-install.sh` and `GET /runner/v1/releases/<pinned>/checksums` answer `200`, `POST /runner/v1/register` with a bad bearer answers `401 invalid_token` with the JSON refusal, and every `/runner/v1/*` answer is the same as the gateway's for the same request.

26b, with a real machine of the QA project (a registered `manual` machine on the current runner release):

| Check | Expected |
| --- | --- |
| Register, token refresh, check-in, heartbeat, result, release download, install script through the new route | Answered by the web pods (their logs show the requests, the gateway's do not) |
| A body of 2 MiB plus one byte, Content-Length and chunked, to `POST /runner/v1/heartbeat` | `413` from Traefik; the web pods log nothing |
| A result of about 1 MiB of output | Accepted (under the cap) |
| Ops and the proxy | Still through the `stateless` relay pods, and their short reads and authorizations now appear in the web pods' logs; no `GET /runner/v1/ops` with `wait>0` reaches the web app |
| A session on the machine, including an interactive one | Runs as before; the tunnel is unaffected |
| The way back | Moving the route back to the gateway returns the requests to its logs, with the machine staying online |
| The web Puma's thread use and queue while the machines run | Recorded for the later task; no alert level is set here |

26c repeats the table's first, second and last-but-one rows on production with one machine.

#### 10.4.6 Edge cases and risks of the row

- **The web app is now on the path of every runner request.** A web deploy restarts pods that answer them: a runner retries with backoff (it does today on a gateway restart), the relay answers `502 upstream_unavailable` while Rails does not answer and the machine stays online within 90 s (§10.2.3), as it did for the gateway. A web-wide slowness (a long UI request, a full thread pool) now delays heartbeats, which the 90 s window and the relay's reads tolerate to a point. This is the load risk Alex chose to take; the thread-use line of §10.4.5 is its first number.
- **Body size before 26b.** Between 26a and 26b a host whose ingress sends every path to the web app would serve `/runner/v1/*` with no body cap. The runner endpoints answer an unauthenticated request before they read a body, and 26a's request test pins that; the route to the gateway's hosts is still the gateway's until 26b. If the test shows a controller that reads the body first, 26a fixes that, or 26b's middleware is applied to the web hosts before 26a deploys.
- **A self-hosted installation** that points its ingress at the gateway's port stops working at 26e. It is the operator note in `CHANGELOG.md`, and the reason 26e comes after the hosted gateway is gone and a release can carry the note.
- **A gateway pod restarted on the 26e image** does not start (no Puma file). 26e is deployed only after 26d, which says so in the table.
- **`ActionController::Live` under the web stack.** It stays, and the existing streamed-answer test in `runner_gateway_proxy_test.rb` runs in the default routes in 26a. The web stack adds no buffering middleware that the gateway's lacked (same app); Traefik's response buffering stays off (decision 4).

After this row the gateway process is gone, but the Rails app still holds a long request for a runner when no relay is on the path (the held ops wait and the proxy's forward). With the relay on the path, which is every production route, it holds none.

## 11. Multi-replica options (recorded, not built)

One replica is a decision (3). A machine's connection lives in one pod, and a browser's request can reach
any, so more than one replica needs a way to find the pod. The `Registry` interface (§7.3) is the seam.

| | **A. Redis registry and pod-to-pod forwarding** | B. Sticky routing by machine | C. Streams through Redis |
| --- | --- | --- | --- |
| How | On connect a pod writes `relay:machine:<env id> → pod address` with a 45 s TTL, refreshed every 15 s, deleted by compare-and-delete. A pod that gets a request for a machine it does not hold forwards it to the owner's pod over an internal listener | Make the browser and the runner land on the same pod by hashing the same key | Frames travel as Redis messages between pods |
| Cost | One more hop for the request that lands elsewhere (pod-to-pod, inside the cluster); a stale entry after a pod dies (a TTL's worth of `503`); an internal listener to protect | The runner and the browser share no key at the ingress (a machine id against a route token), so it needs the ingress to hash a path segment or a pod-addressed route, which Traefik does not do natively | Every byte of every terminal through Redis; latency and Redis load that grow with traffic |
| Signals | Already broadcast to all pods; each applies only what it holds | — | — |

**Recommended when the time comes: A.** Signals need nothing (every pod subscribes). The reconcile pass is
per pod. `GOAWAY` and `replaced` already make a pod rotation routine. What 16 builds toward it: the
registry interface, `X-Forwarded-*` handling that does not assume a single hop, and metrics per pod. A
rolling deploy of the single replica (§2.3) briefly has two pods and the registry in each is empty of the other's
machines: the `503 Retry-After` of §7.1 covers it, and the runner reconnects within seconds.

## 12. Testing approach

Follows `docs/testing.md` and each area's existing conventions.

- **`runner/protocol/tunnel` (Go),** the tests of task 16b (`go test -race`, as the Go CI job already runs):
  - **Codec:** table tests of every frame type's encoding and decoding, and the refusals of §5.8 (a short message,
    a stream id of 0 on a stream frame, a non-zero id on a connection frame, an unknown type, a `HELLO` with an
    out-of-range limit). A `FuzzDecode` seeded from the fixtures; the CI job runs its seed corpus, as `go test` does.
  - **The multiplexer between two in-memory connections** (a message pair with a fake clock, no network):
    open and data in both directions; half-close in both orders; a reset while data is in flight (both sides, and a
    `DATA` for a stream that was just reset is dropped); flow control (a sender blocks at zero credit, a
    `WINDOW` releases it, a frame over the credit resets with `flow_violation`, a `WINDOW` over the window
    resets the same); fairness (a stream with a full window of `DATA` does not delay a `PING` by more than one
    frame, nor the first byte of another stream by more than one frame per busy stream); the stream cap
    (`RESET refused` at the 65th, and the slot is free again after a reset); the open timeout; the heartbeat
    (a `PING` every interval, a close after three silent intervals, with the fake clock), `GOAWAY` (no new
    `Open`, open streams finish, the connection closes after the last stream or 30 s); a close of the
    connection resets every stream with the same error on both sides; the `HELLO` negotiation (the minimum, an
    unknown field ignored, an unknown type closes with 1002).
  - **Leaks:** every test ends with both sessions closed and checks that no goroutine of the package is left.
- **Fixtures.** `runner/protocol/fixtures/v1/tunnel/` holds frame sequences in a text format of their own
  (`*.frames`, §13.1), **not** `*.json`: the HTTP harnesses glob `*/*.json` (`runner/internal/protocol/conformance_test.go`)
  and `**/*.json` (`test/integration/runner_protocol_conformance_test.rb`), and would read a tunnel file as an HTTP
  scenario. One file for each frame type (a byte-exact hex) and one per scenario above. The package's tests read them and
  fail if a frame type or a scenario has no file. The Rails tests read none of them: the one Rails-side contract is the
  ticket (`tunnel-ticket`'s fixtures, in the existing `ops`/`register` JSON format, task 16c).
- **`runner-relay/` (Go):** the ticket verifier (valid, expired, replayed, wrong key, wrong version), the edge handler
  with a fake machine (routing by token and surface, the header cross-check, the path strip, `ide` unstripped,
  `503` for a disconnected machine, `404` for a stranger), signal handling (`machine_session`, `session_ended`,
  `machine_revoked`, a lost signal repaired by the reconcile pass against a fake Rails), and a Redis test
  instance for the subscriber, as `docker/otlp-ingest` tests its own HTTP surface.
- **Rails:** `Runners::TunnelTicket` and the endpoint (every refusal of the check order, the ticket's claims, the
  per-token throttle counting it); the publishers (a signal after commit, none on rollback, a failed publish
  swallowed); `Api::V1::Internal::RunnerRelay::*` (the internal token, tenant isolation: another company's
  session token answers `404`); 
- **End to end,** against the `local` adapter in Compose with the dev Traefik: a runner session's terminal
  opens, takes keystrokes and shows output; a second viewer gets the read-only terminal and not the owner-only
  surfaces; the IDE loads; an upload works; killing the relay and restarting it brings the terminal back
  with no session failure; ending the session or revoking the machine closes the stream within a pass. Playwright
  (`test/playwright`) for the page.
- **Staging validation** is a phase 4 check in the style of `DESIGN.md` §12.4, a QA task (row 16g), run on a real machine.

## 13. The cut

Each row merges on its own behind the flags, `develop` releasable after each. Row 16 of `DESIGN.md` §15 becomes 16a (this
design) and 16b to 16g. The takeover rows 24 to 26 follow in the same table.

| Task | Content | Depends on |
| --- | --- | --- |
| **16b** | **The tunnel package** (§13.1). `runner/protocol/tunnel`: codec, multiplexer, flow control, fairness, limits and heartbeat over an abstract connection, our own protocol of §5 and §5.8 (§5.7), with the in-memory test harness and the fixtures `fixtures/v1/tunnel/`. `PROTOCOL.md` gets a new section for the relay frames and removes the tunnel from "Not in protocol 1 yet". Go CI job unchanged (it already covers `runner/`). No service, no Rails | — |
| **16c** | **The service skeleton and the runner's connection.** `runner-relay/` module, config, `/healthz` `/readyz` `/metrics`, the Dockerfile, a Go CI job (`runner-relay (Go)`, in the required `Checks`), the `images.yml` entry (a patch for Alex); the `Settings.runners.relay` keys; `Runners::TunnelTicket` and `POST /runner/v1/tunnel-ticket` with `PROTOCOL.md` §5.11 and fixtures; the ticket verifier and `jti` replay guard; `GET /runner/v1/tunnel` upgrade, `HELLO`, heartbeat, `replaced`, `GOAWAY`; the runner's `tunnel` manager (ticket, connect, reconnect with backoff); Compose and `Procfile.dev`. A machine connects while it holds a session; no browser path yet | 16b |
| **16d** | **The platform's half.** `Runners::Tunnel.ports(session)` and `tunnel` in `container.start`'s payload (with the schema and the fixture change) and the `network: host` port variables; the `runner_relay` publishers (`machine_session`, `session_ended`, `machine_revoked`); the internal `holders` and `checks` endpoints and the relay's internal token. The relay does not consume them yet | 16c |
| **16e** | **The browser path.** The relay's edge handler (routing by token and surface, the stream `Transport`, path rules, header cross-check), signal subscription, the reconcile pass, revocation; the runner's `Dialer`s (the sidecar's `dial.sock` and the `network: host` dial) and the port check at start (`ports_in_use`); the readiness measurement of §9. End to end on the `local` adapter in Compose. `external_runners` stays on the test company only | 16d |
| **16f** | **`aixle-infra`.** The Deployment, Service, Secret and ConfigMap, the two ingress routes of §2.3 (on `TRAEFIK_ENTRYPOINT`; `/t/` on `route_domain_host`, the tunnel on the gateway's hosts; explicit priorities), the NetworkPolicy ingress rules, the scrape and the alerts. A separate repository's task, which can start once 16c's image exists. Requirements from 16e: the relay's edge listener trusts `X-Session-Id` as proof that `ws_auth` ran, so it must be reachable only through the ingress and `terminal-auth` (for example by a NetworkPolicy), and the admin port is never published; `RUNNER_RELAY_RAILS_URL` and `RUNNER_RELAY_INTERNAL_TOKEN` are required; `RUNNER_RELAY_TICKET_KEY` has the same value as the platform's `RUNNERS_RELAY_TICKET_KEY` | 16c |
| **16g** | **Parity and the first customers.** Lift `interactive_terminal` (`Runners::Selection`, the capability table, the form's disabled runners and the builder); the session page; the user guide text; the staging validation of the interactive path on a real machine (QA); then `external_runners` can go to the first named companies (`DESIGN.md` §12.2, phase 4). `PROTOCOL.md` is checked against what was built | 16e, 16f |
| **24a** | **Built (task #332).** **One implementation task, one pull request** (§10.2.2, §10.2.6). **The web app:** `X-Aixle-Runner-Wake` on the `200` answer of a `wait=0` request with no ops and no `update` (`OperationsController`, `Queue.channel_for`); the check that `Rack::Attack` counts the forwarded address and, if needed, `RUNNERS_TRUSTED_PROXIES`; the `PROTOCOL.md` §5.4 line. **The relay's subscriber** (`opswait.go`): the channel table over one `redis.PubSub`, the 60 s keep, the confirmation, the wake of every waiter on a reconnect, the announcement with a random `poll_id` and the own-announcement filter. **The relay's ops handler** (`ops.go`; the `rails.Gateway` read): the query rules, the first read, the wait, the replace rule, the final read, the drain, the metrics. **The `stateless` role** (`RUNNER_RELAY_ROLE`, §10.2.6: config, `main.go`, `Handler` serving ops and the proxy, `Ready`, the 30 s wait for proxy requests at shutdown, `proxy_requests_total{result="cut"}`). Served at `/runner/v1/ops` by the relay, which the ingress does not route to yet. Tests: request tests of the header (present, and absent with ops, with an `update`, with a refusal, with `wait>0`) and of the counted IP; against a Redis test instance (as `subscriber_test.go`): subscribe, message, keep and drop with a fake clock, a reconnect, a `poll_waiting` of another poll and of its own, **two pods' handlers on one Redis ending each other's poll**; a fake Rails and Redis for each step of §10.2 (an answer passed on, a wake, a timeout, a replace, a bad `wait` forwarded unchanged and an extra key or a repeated `wait` held as Rails would hold it, a client that leaves makes no final read, `502`/`503`, a drain); the role's table test (routes, required variables, `Ready`); a `go test -race` leak check as in §12; the role's shutdown test (a short proxy request finishes, a long one is cut and counted); a runner-side test that `502` and `503` are retried and not classed as a bug. Staging check: a port-forward to the relay (`full` role and `stateless` role) with a real machine's token: a 25 s empty wait, an op enqueued ending it at once, a second poll replacing the first, on one pod and across two | 16g |
| **24b** | **`aixle-infra`** (§10.2.6). **Not an agent's task:** Alex and the board manager do it, as for row 25. The `runner-relay-stateless` Deployment (at least two replicas), its Service, the ingress routes for `/runner/v1/ops` **and `/runner/v1/proxy/`** on staging, the disruption budget, the NetworkPolicy rules, the sizing, the gateway URL, the timeouts check and the alerts. Staging check: a real machine's ops arrive through the ops pods and its `/runner/v1/ops` is no longer seen in the gateway's logs and its callbacks (the proxy) go through the `stateless` pods; removing a route puts that path back (ops on the gateway, the proxy on `runner-relay`) | 24a |
| **24c** | **Validated on staging on 2026-12-11:** the failure checks and the proxy's short callbacks passed; the long-stream cut and the agent's retry were not run; the rate and the memory per waiting poll move to production use (§10.2.5). **Validation** (QA, in the style of 16g): on staging, the failure checks of §10.2.3 (a machine that stops goes offline in 90 s, a `stateless` pod lost with ops still served, a rolling update of that Deployment with no machine offline, Redis down, Rails down), **and the proxy across a lost pod and a rolling update** (a short callback during the update succeeds; a long stream on the ended pod is cut and the count of `{result="cut"}` is recorded; a callback started after the pod is lost reaches the other pod; the agent's retry works), the request rate per 1,000 machines, and the memory per waiting poll (pod memory over `runner_relay_ops_waiting`), recorded here. Then the production route, with the optional weighted split. | 24b |
| **25** | **Built.** **The callback proxy moves into the relay** (§10.3): `POST /runner/v1/proxy-authorizations`, the relay's streaming forward, `RUNNER_RELAY_GATEWAY_URL`; `ProxiesController` keeps its forward as the way back and for setups with no relay in front (§10.4.2). The ingress route is `aixle-infra`'s | 24 |
| **26a** | **Built.** **The web app draws `/runner/v1/*`** (§10.4.4): `config/routes.rb`, the route and conformance tests in both modes, the request test of an unauthenticated large body. No ingress change, the gateway still serves; staging check of §10.4.5 from inside the cluster. One agent pull request | 25 |
| **26b** | **Built.** **`aixle-infra`, staging** (§10.4.3): the relays' `RUNNER_RELAY_GATEWAY_URL` to the web Service, the Traefik `buffering` middleware (2 MiB, request only), the `/runner/v1` route to the web Service. **Not an agent's task:** Alex and the board manager. The staging checks of §10.4.5 | 26a |
| **26c** | **Built.** **`aixle-infra`, production:** the same as 26b, after its checks. Not an agent's task | 26b |
| **26d** | **Built.** **`aixle-infra`, the removal:** the `runner-gateway` workload of the `aixle-app` chart's values, its entry in the deploy role's `deploymentNames` (`platform-arc-companions`), `doc/helm/runner-gateway.md` and the deploy pipeline's restart of the gateway (the restart first, or in the same change). It follows 26c as soon as 26c's production checks pass, with no period between (Alex, 2026-12-16). Not an agent's task | 26c |
| **26e** | **Built.** **The code of the gateway goes** (§10.4.4): the Puma file, the Procfile entry, the Compose port and variables, the process-mode code and helper, the `RUNNER_GATEWAY_*` documentation, the `413` wording, the operator note. The ops wait and `ActionController::Live` stay. One agent pull request, deployed only after 26d | 26d |
| 27 (deferred) | **More than one relay replica** (§11): the Redis registry and forwarding. Cut when a deployment needs it | 16g |

16f runs in parallel with 16d and 16e. 24 to 26 are not part of the phase 4 release. The web app's ops wait is not removed by row 26 (§10.4.2).

### 13.1 Task 16b in detail

The public API does not expose frames, so 16c to 16e are the same under any multiplexer (§5.7.4). Names are
proposals for the developer to keep or refine; the behaviour is the contract.

**Files** in `runner/protocol/tunnel/` (package `tunnel`; nothing from `runner/internal/`, and imports of the standard
library and the WebSocket library only; the WebSocket library appears in `wsconn.go` alone):

| File | Content |
| --- | --- |
| `frame.go` | `Type`, `Frame`, `Encode`, `Decode`, the JSON payload structs (`Hello`, `Open`) with their fixed key order, `ResetCode` and its names |
| `conn.go` | `type Conn interface { ReadMessage(ctx) ([]byte, error); WriteMessage(ctx, []byte) error; Close(code int, reason string) error }`, the close codes of §5.4 |
| `wsconn.go` | The adapter from `*websocket.Conn` to `Conn` (`coder/websocket`, binary messages; a close code maps to `CloseError`) |
| `clock.go` | `Clock` (`Now`, `NewTicker`, `NewTimer`), the real one, and the fake one for tests |
| `session.go` | `Session`: `NewRelay(conn, Config)` and `NewRunner(conn, Config)` (`Config` holds the limits offered, the clock and the logger), `Handshake`, `Open(ctx, sessionID, port) (*Stream, error)`, `Accept(ctx) (*Incoming, error)`, `GoAway()`, `Close()`, `Done()`, `Err()` |
| `stream.go` | `Stream` implements `net.Conn` (`Read`, `Write`, `CloseWrite`, `Close`, deadlines), plus `Reset(code, text)` and `Err()`; `Incoming` has `SessionID`, `Port`, `Accept() (*Stream, error)` and `Reject(code, text)` |
| `writer.go` | The one writer goroutine: a control queue (FIFO) and a ring of streams that have credit and data, one `DATA` frame per turn |
| `window.go` | Credit accounting of one direction (the send side blocks, the receive side owes `WINDOW`) |
| `errors.go` | `ResetError{Code, Text}`, `ErrSessionClosed`, `ErrStreamLimit`, `ErrGoAway` |
| `*_test.go`, `testdata/` | §12; an in-memory `Conn` pair and the fixture reader |

**Behaviour that is a decision, not a detail:**

- **One writer goroutine and one reader goroutine per session;** a stream's `Write` hands its bytes to its own
  queue and blocks until the writer takes them or the stream ends. The writer takes control frames first, then
  one `DATA` frame (at most `max_frame`) of the next stream in the ring, so a control frame waits for one
  data frame at most (§5.2).
- **`Stream.Close` is a full close,** as `net.Conn`'s is: it sends `CLOSE` and, if the peer has not sent
  `CLOSE`, `RESET cancelled`, which is §5.5's browser disconnect. `CloseWrite` is the half-close. A `Read` that meets the
  peer's `CLOSE` returns `io.EOF` after the buffered data; a `RESET` returns `*ResetError`.
- **The receive buffer** is a bounded queue of `window` bytes; `Read` takes from it and, when half the window is owed,
  queues `WINDOW`. A frame that does not fit resets the stream with `flow_violation` and the bytes are dropped.
- **`Open` waits for `OPEN_OK`** up to 10 s (the `ctx` or the timer, whichever is first, then `RESET timeout`), and
  returns `ErrStreamLimit` without sending when the negotiated cap is reached (§5.3), `ErrGoAway` after a `GoAway`.
- **The runner side applies the cap too:** an `OPEN` above `max_streams` is answered `RESET refused` and never
  reaches `Accept`.
- **A protocol error** (a malformed frame, an unknown type, a frame that breaks §5.8) closes the connection with 1002
  through `Conn.Close` and resets every stream with `protocol`; `Session.Err()` returns the cause. A frame for a stream that
  has finished is not an error: it is dropped (§5.1). A local `Close` resets every stream with `shutdown`; a lost
  connection resets them with the read error.
- **No logging of payloads;** `Config.Logger` (`*slog.Logger`, may be nil) receives frame types and ids at debug level.

**Fixture format** (`fixtures/v1/tunnel/*.frames`, documented in `fixtures/README.md`): plain text, one directive per
line, `#` starts a comment.

```
# a stream opens, carries "hi" and closes in both directions
> 01 00000000 7b2276223a312c...      # the relay writes a message (hex, spaces ignored)
< 01 00000000 7b2276223a312c...      # the runner writes a message
@do open session=123 port=7681       # the harness calls the named action on the side that has it
@advance 20s                         # the fake clock moves
```

A `>` or `<` line is one WebSocket message, written as hex. The test runs each file twice, with the package as the
relay and as the runner, and drives the other end from the file: the lines of the other end are written, and each
line of the end under test must be what it writes next. The `@do` verbs are a closed list in the test
(`open`, `accept`, `reject`, `write`, `read`, `closewrite`, `close`, `reset`, `goaway`), each documented in the README.
The sum of all the files' frame types must equal the ten of §5; the test fails otherwise.

**`PROTOCOL.md`:** a new `## 8. The relay tunnel`, written before "Not in protocol 1 yet", which becomes §9 (every
reference to the old §8 is updated in the same change: the two inside `PROTOCOL.md`, the comments in
`app/services/runners/revocation.rb`, `app/services/runners/registration.rb` and
`app/controllers/runner_gateway/v1/registrations_controller.rb`, and `DESIGN.md`, in its `DELETE registration` note) and loses its tunnel line. It holds the frames table, §5.8's encoding, the
limits, the heartbeat, the stream rules and the close codes, as the package implements them and nothing it does not. 16c adds
the ticket and the upgrade to it; the `tunnel-ticket` endpoint is its own `§5.11`.

## 14. Edge cases and risks

Harm levels are those of `DESIGN.md` §6.9.7 (H1 security or data loss, H2 a session that fails or hangs, H3 degraded with a workaround, H4 cosmetic).

| Case | Harm (`DESIGN.md` §6.9.7) | Decision |
| --- | --- | --- |
| The relay restarts or is deployed: every tunnel drops | H3, often | Runners reconnect in seconds with jitter; a terminal reconnects through ttyd; the session is not affected (§3.2). `GOAWAY` and the rolling update make a planned restart a drain |
| A ticket is stolen in its 60 s | H1, rare | Single use (`jti`), header-only transport, 60 s; stealing needs the runner's TLS session or its token request |
| A browser, or any pod in the `aixle-app` namespace, reaches the runner-relay directly, skipping Traefik | H1 | The namespace's `allow-ingress-from-same-namespace` lets the platform's own pods in; agent session pods run in other namespaces and reach only `web` and `mcp`. The header cross-check (§7.1) is defence in depth. Same position as a hosted pod |
| A malicious machine claims another company's session | H1 | The session-to-machine mapping comes from Rails only (§7.1); the runner enforces the session it created |
| A viewer's access is removed while a terminal is open | H3 | The open terminal stays until it is closed, as on hosted (§6, item 3). Not re-checked; a separate task for hosted and runners together |
| A signal is lost | H2, rare | The same pass (§8.3), and a re-sync after every resubscription |
| Redis is down | H2 | `/readyz` fails for new connections; open streams continue; the reconcile pass cannot run until Redis answers, but it needs Rails, not Redis, so it still runs |
| Rails is down | H3 | Open streams continue; new tunnel tickets cannot be minted and a reconnect fails until Rails returns |
| ttyd not listening yet | H4 | `502` and the client retries; §9 measures it |
| `network: host` ports taken | H2, rare | The runner probes and fails `container.start` with `ports_in_use` |
| A rootless Docker's socket permissions for `dial.sock` | H2, sometimes | 16e verifies on the staging machine's configuration; the existing socket works with the same ownership approach in the other direction |
| Memory: 16 MiB per machine at full windows | H2, rare | Sized in 16f from the metric `runner_relay_write_queue_bytes`; the caps are configuration. A session uses a few hundred KiB in practice |
| A large IDE download stalls a terminal | H4 | Per-stream windows and the writer's fairness (§5.2) |
| A bug in our multiplexer ships in customers' runners, and a fix needs a runner release | H2, rare | Own implementation is the cost of option A (§5.7.3). `go test -race`, byte-exact fixtures, the fuzz test, one implementation for both ends; `min_version` and self-update (`DESIGN.md` §14.4) roll a fix out |
| The tunnel fixtures are read as HTTP scenarios by the existing harnesses | H4 | They use `*.frames`, not `*.json` (§12, §13.1) |
| Two runner versions in the field speak different versions of the wire | H3 | `v`, the subprotocol and `features` (§5.8); the relay serves `[N-1, N]` |
| The time skew between Rails and the relay, over 60 s | H2, rare | The ticket's `exp` is checked with 5 s tolerance; `runner_relay_tunnel_connects_total{result="bad_ticket"}` shows it |
| Hosted routes for a session not yet created fall to the relay | H4 | `404` for an unknown token (§7.1), which a hosted pod's route replaces as soon as it exists |
| The takeover's two short requests per poll cycle (three after a gap) | H3 | Within the limits (§10.2); task #337 records the rate in production. The wake frame (§10.2.1 (a), §16) is the way to halve them if it is ever wanted |
| **The ops or proxy path is down** (the `stateless` Deployment, Redis, or a route) and is on the path of every command and every callback | H2 | In order: after 90 s every machine is offline and launches on runners fail; after about 2.5 min the reconciler of row 28 retires every idle warm `coder` environment, its workspace included; after 15 min `Runners::ContactLoss` fails the running runner sessions (§10.2.3). Hence a Deployment of its own, serving ops and the proxy, with at least two replicas, a disruption budget, one pod able to carry the fleet, and a page at the first minute (§10.2.6). The tunnel's relay stays one replica until row 27 and is on neither path (its outage breaks the terminals and the browser path only) |
| One `stateless` pod is lost, or a rolling update runs | H4 | The other pod serves; waits on the lost pod end with a transport error and the runners poll again within their backoff (§10.2.6). The survivor must hold the whole fleet (limits per pod) |
| A long proxy stream (an MCP call of up to 15 minutes) is open when its pod is ended or lost | H3 | It is cut, as it is today on the single relay; the shutdown waits up to 30 s for short ones, so an update cuts fewer, and a lost pod cuts only its own share (§10.2.6). `{result="cut"}` counts it and task #337 records the share |
| Two polls of one machine on two pods | H4 | The Redis announcement ends the older one; a lost announcement costs at most one `wait` of 25 s with two waiting polls, and `deliver!` hands each op to one reader (§10.2.6) |
| A `stateless` pod runs the tunnel's reconcile pass or signals by mistake, or the proxy handler needs tunnel state | H3 | The `stateless` role does not start them and the pod has no internal token or ticket key (§10.2.6); a config test pins the required variables per role, and a test runs a proxied request on a server with none of them |
| A wake is lost, or Redis reconnects | H3 | A wait ends within 25 s with a final read at the latest; a reconnect ends every wait at once (§10.2.2) |
| A forwarded `X-Forwarded-For` is trusted from a range the internet can reach, so a client picks its throttled IP | H1 | 24a's test, and the setting names in-cluster ranges only (§10.2.2) |
| A final read for a machine that has gone records a sign of life | H3 | No final read after the connection closed (§10.2.2, §10.2.3) |
| A bad `wait` replaced by `wait=0` hides a `400`, or a query Rails would hold (an extra key, a repeated `wait`) is answered short | H4 | The relay parses the query as Rails does: it holds what Rails would hold and forwards a bad value unchanged (§10.2.2) |

## 15. Decisions and assumptions

| # | Decision | Source |
| --- | --- | --- |
| 1 to 4 | The four decisions of §1 | Alex, 2026-11-15 (the task) |
| 5 | The task's hold was lifted and the task was started on 2026-11-19, after #255 to #261 merged. The design is under review in PR #796; it is approved by the merge | Alex, 2026-11-19 (task comment) |
| 6 | `runner-relay/` is a top-level module, not part of `runner/`; the protocol package is public in `runner/protocol/tunnel` | §2.1; `runner/` is extracted (`DESIGN.md` §14.1) and must not carry platform code |
| 7 | A runner connects while it holds a session in v1; the protocol allows a permanent connection | §3.2; the takeover's ops do not need the tunnel (§10.2) |
| 8 | The tunnel is authenticated by a gateway-minted ticket | §3.1; keeps the check order and `Rack::Attack` where they are |
| 9 | Streams are raw TCP; the relay speaks HTTP and WebSocket | §4; the runner stays small and needs no change for a new surface |
| 10 | The platform assigns the per-session ports, the runner verifies them | §3.3, following 8b's `proxy_port`; refines `DESIGN.md` §6.9.5 |
| 11 | A viewer's authorization is checked when a browser connection opens (`terminal-auth`), not again while it stays open; an open terminal outlives a removed access, as on hosted. Machine- and session-level revocation is kept | Alex, 2026-11-19 (review of PR #796, Q3); §6 |
| 12 | The reconcile pass is the guarantee; pub/sub is the fast path | §8.1 |
| 13 | The takeover keeps the token check and the throttles in Rails by forwarding short requests | §10.2 |
| 14 | `runner-relay.md` specifies the wire; `PROTOCOL.md` is written task by task as each piece is built | `PROTOCOL.md`'s own rule (it describes only what the gateway implements); this design PR changes no file but the design documents |
| 15 | The live view needs no new transport | §9; `websocket_url` already exists for every session with a route token |
| 16 | The service is named `runner-relay` everywhere; it lives in a separate Go module outside `runner/`, and the protocol package `runner/protocol/tunnel` is shared with `aixle-runner` (option A) | Alex, 2026-11-19 (review of PR #796, Q2; §2.1) |
| 17 | The runner authenticates to the relay with a gateway-minted ticket (option A) | Alex, 2026-11-19 (Q1; §3.1) |
| 18 | The ops takeover forwards short `wait=0` reads to Rails; the count is two requests per idle cycle with the subscription kept between polls (three after a gap). Commands over the persistent WebSocket: decided in row 24's design, see 28 | Alex, 2026-11-19 (Q4; §10.2, §10.2.1) |
| 19 | The cut of §13 is accepted for now and is adjusted as the tasks are cut | Alex, 2026-11-19 (Q5; §13) |
| 20 | The `/t/` route has an explicit low priority (2, above the catch-all's 1) and the one host the hosted routes use (`route_domain_host`); the tunnel route has an explicit priority above 100 | Alex, 2026-11-19 (Q6; §2.3) |
| 21 | Both routes use `TRAEFIK_ENTRYPOINT` (`websecure` by default, `intwebsecure` on staging), never a hard-coded `websecure` | Alex, 2026-11-19 (Q7; §2.3) |
| 22 | The NetworkPolicy adds Traefik's namespace; the platform's own pods in the namespace reach the relay too, which is accepted | Alex, 2026-11-19 (Q8; §2.3) |
| 23 | No per-IP limit on tunnel connections: a bad ticket costs one signature check, and minting tickets is throttled by `Rack::Attack` | Alex, 2026-11-19 (Q9; §5.3) |
| 24 | The `aixle-infra` facts (priorities, single host, `TRAEFIK_ENTRYPOINT`, same-namespace policy) are taken as stated in the review comments; §2.3 is fixed now | Alex, 2026-11-19 (round instructions) |
| 25 | The tunnel route matches the gateway's hosts, not `route_domain_host`, with an explicit priority above 100; no cap on waiting polls per client IP | Alex, 2026-11-19 (design review, round 2; §2.3, §10.2) |
| 25 | `PROTOCOL.md` stays unedited by this design (accepted); each building task writes its section | Alex, 2026-11-19 (round instructions); §1 |
| 26 | **Recommended, for Alex's choice:** the multiplexer is our own protocol (option A); smux v2 is the runner-up. The public API of the package hides the choice from 16c to 16e | Task #267, comment of 2026-11-19; §5.7 |
| 27 | The wire's evolution rules (`features`, the minimum of each limit, floors for the limits, ids that only rise) and the `*.frames` fixture format are the design's, written to remove choices from 16b | §5.8, §13.1; the HTTP harnesses glob `*.json` |
| 28 | **The ops long-poll is held in the relay and stays until there is enough reason to remove it. The wake frame (a) is not a row of the split: it is recorded in §16 as a possible later improvement, with no trigger and no date; (b) stays recorded and not recommended.** The long-poll must exist as the fallback in any case, needs no runner release, and (a) would save about 40 short requests a second per 1,000 machines at the price of a runner release, `tunnel: always` and a longer mixed-fleet period | Alex, 2026-12-10 (design round 1 of task #331, which replaced the 2026-11-19 preference for (a)); §10.2.1 |
| 29 | Rails marks the one answer the relay waits on, `200` with no ops and no `update`, with `X-Aixle-Runner-Wake` on a `wait=0` request; the relay decides from the header, never from a body | §10.2.2 |
| 30 | One waiting poll per bearer digest **replaces** the older one; the Redis announcement stays so the gateway's and the relay's polls agree during the rollout | §10.2.2; `Queue.poll` |
| 31 | No final read for a connection that has gone; a held connection is not a sign of life | §10.2.3; `record_heartbeat` |
| 32 | Machines move by the ingress alone; no runner release. The web app's wait is not removed in row 26 (see 43) | §10.2.4 |
| 33 | Row 24 is cut into three: **24a** one implementation pull request (web app header and trusted `X-Forwarded-For`, the relay's subscriber and ops handler, the `stateless` role), **24b** `aixle-infra` (not an agent's task; the ops and proxy routes), **24c** validation on staging (the proxy included), then the production route | Alex, 2026-12-10; §13 |
| 34 | Two relay Deployments (confirmed, Alex 2026-12-10, round 3): `runner-relay` (the tunnel, `/t/`, reconcile and signals) stays **one replica** until row 27; **`runner-relay-stateless`** serves `/runner/v1/ops` **and the callback proxy `/runner/v1/proxy/`**, at least two replicas. The boundary is what can run on many replicas (no machine-to-pod state), not "ops and the rest". Reason: the chain of §10.2.3, and an outage of the single replica would break the agents' callbacks in every running runner session | Alex, 2026-12-10; §10.2.3, §10.2.6 |
| 35 | The role is named by that boundary: **`RUNNER_RELAY_ROLE=stateless`** (many replicas: ops and proxy; no reconcile pass, no signal subscription, no ticket key, internal token or Rails URL) and **`full`** (default: everything in one process, for Compose, self-hosted installs and the routes' way back). No third role for the tunnel's pod, which keeps running `full`. The names and what the role turns off are the design's choice, within what Alex decided on 2026-12-10 | This design; §10.2.6 |
| 36 | The per-bearer replace rule across `stateless` pods is the Redis announcement as it is (random `poll_id` per poll, announce after the subscription is confirmed); no pod-to-pod channel and no registry | §10.2.6; `Queue.poll` |
| 37 | The ops route and the proxy route go to the `runner-relay-stateless` Service; the `full` role also serves both, for the staging check and as the routes' way back. In a rolling update or a lost pod a long proxy stream is cut as it is today on the single relay, for fewer streams; the `stateless` shutdown waits up to 30 s for proxy requests and `proxy_requests_total` gains `result="cut"` | Alex, 2026-12-10 (the proxy joins ops); §10.2.6 |
| 38 | Row 24c checks the proxy across a lost pod and a rolling update; the proxy has no cap of its own (it has none today) and is watched by `proxy_in_flight` | §10.2.5, §10.2.6 |
| 39 | The relay parses the ops query as Rails does: other keys are ignored, a repeated key takes its last value, every request Rails would hold is held and forwarded with `wait=0`, a bad value is forwarded unchanged | Alex, 2026-12-10 (PR #1084, triage questions; §10.2.2) |
| 40 | No cap on waiting ops polls for now: `RUNNER_RELAY_OPS_MAX_WAITING` and the `capped` result are removed; `runner_relay_ops_waiting` is the metric the relay is scaled by | Alex, 2026-12-10 (PR #1084; §2.2, §10.2.2, §10.2.5, §10.2.6) |
| 41 | `RUNNER_RELAY_REDIS_CHANNEL_PREFIX` is required in both roles | Alex, 2026-12-10 (PR #1084; §2.2) |
| 42 | Row 26 is cut into 26a (web routes, agent), 26b and 26c (`aixle-infra`, staging then production), 26d (removal of the `runner-gateway` workload, its deploy-role entry and its doc, and the pipeline's restart) and 26e (the code); the gateway workload stays idle from 26b to 26d as the way back. **The period between 26c and 26d is zero:** 26d follows as soon as 26c's production checks pass | Task #356 (Alex, 2026-12-16: cut it now, no wait for a production measurement; no period between 26c and 26d) |
| 43 | The web app's ops wait, `ActionController::Live` and the proxy forward stay in row 26: a `wait` treated as `0` makes a runner without the relay poll in a tight loop (`runner/internal/machine/loop.go`), and Compose and installations with no `stateless` route depend on them; they are the way back | Found in the code (`Queue.poll`, `ProxiesController`, `bin/runner-local`); overrides §10.2.4 (5); §10.4.2 |
| 44 | The 2 MiB cap is a Traefik `buffering` middleware on the route to the web Service, request side only; there is no Rails test of the `413` today, so none moves: the check is on staging | Task #356 (Alex); `runner/protocol/fixtures/README.md`; §10.4.2 |
| 45 | `RUNNER_RELAY_GATEWAY_URL` keeps its name and points at the web Service | §10.4.2 |
| 46 | The web app's threads are not sized in this row; the staging check records their use | Alex, 2026-12-16 (task #356) |

## 16. Deferred, and what to check

- **More than one replica** (§11, row 27).
- **Switching to a multiplexer library later** (§5.7): possible behind the package's API without touching 16c to 16e; not planned. QUIC and HTTP/2 were not carried further (§5.7.1).
- **Measuring** the terminal's latency next to a busy IDE stream on a real machine: 16e's end-to-end check, not 16b's tests (16b proves the frame order, not the milliseconds).
- **Sentry in the relay**, a per-viewer stream cap, per-viewer re-authorization of open terminals (a separate task for hosted and runners together), WebSocket compression on the stream: not needed for phase 4.
- **`kubernetes` and `coder` specifics** beyond the `Dialer` seam (§3.3): rows 17 and 19.
- **The wake frame over the tunnel** (§10.2.1 (a)), **a possible later improvement, with no trigger and no date.** *What it would need:* a `wake` feature in the `HELLO` reply and a `WAKE` frame (§5.8, no new relay protocol version); in the runner a poll-or-wake switch with a `wait=0` fallback read every 25 s (also the liveness read) and a fall back to the long-poll when the tunnel is lost; `tunnel: {"mode": "always"}` for idle machines, so the relay's memory follows connected machines; a runner release (a minor version, the lane of `DESIGN.md` §14.2), and the long-poll kept for every old runner. The Rails side of row 24 is reused as it is. *What it would save:* about 40 short requests a second per 1,000 machines (half of the 80), at the cost above. Not planned. (b), the relay pushing the ops itself, stays not recommended.
- **The cached-check variant** (authenticating and counting in Go): rejected for the takeover (§10.2.1), and it would need the `Rack::Attack` windows in Go. It is not on a path to anything.
- **More than one replica of the tunnel's relay** is row 27 (§11). Ops and the proxy already have two or more (§10.2.6).
- **Autoscaling `runner-relay-stateless`**: a fixed count in row 24b; revisit with the measurements of task #337.
- **One Deployment again.** Once row 27 lets the tunnel run on many replicas, `runner-relay` and `runner-relay-stateless` can become one Deployment and the `stateless` role can go. Not planned, no date.
- **A cap on proxy streams, and keeping a long proxy stream across an update:** not built; revisit with the measurement of `{result="cut"}` in task #337 and memory per stream.
- **Taking the wait out of the web app** (§10.2.4 (5), §10.4.2): `wait` treated as `0`, `Queue.poll`'s waiting branch and `OperationsController`'s `reauthenticate` removed, and `ActionController::Live` out of `ProxiesController`. *What it needs first:* every supported setup reaches `/runner/v1/ops` and the proxy through the relay (Compose would put the relay on the runner's URL), and a staging check that a runner pointed at the web app is not left polling in a tight loop. No date.
- **Renaming `RUNNER_RELAY_GATEWAY_URL` and the `RunnerGateway::V1` namespace:** not worth the churn (§10.4.2); revisit only with a larger change to either.
- **Sizing the web app's threads for runner traffic** (Alex, 2026-12-16): handled when a load problem shows; §10.4.5 records the first numbers.
- **Readiness of the ports before `ready`** (§9): measured in 16e.
