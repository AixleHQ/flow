# Aixle runner protocol, version 1

The wire contract between `aixle-runner` and the platform's runner gateway. This document
describes protocol `1` as the gateway implements it today, and nothing it does not implement
yet. Later endpoints and ops each add their own section here, with their fixtures, in the task
that builds them (§9). §8 is the exception to "the gateway": it is the relay tunnel, served by the
platform's `runner-relay` service, not by the gateway. Its frame protocol is as the Go package
`runner/protocol/tunnel` implements it for both of its ends.

- **This document is the source of truth for the wire.** The design and its rationale are in
  `docs/design/agent-runtimes/DESIGN.md` §6 and §9. Where the two say the same thing, this
  document wins.
- **The conformance fixtures** in [`fixtures/v1/`](fixtures/v1/) pin this behaviour, in the
  format [`fixtures/README.md`](fixtures/README.md) describes. The gateway's Rails tests run every
  one of them (`test/integration/runner_protocol_conformance_test.rb`), so a change to a status,
  an error code or a response shape fails CI. The README lists the few clauses that are verified
  outside the fixtures, such as the `413` and the `429`.
- **The request schemas** in [`schemas/v1/`](schemas/v1/) are the JSON Schemas (draft 2020-12)
  of the bodies and parameters the endpoints take (§5). The gateway checks every request against
  its schema, and a request that fails it gets the endpoint's own refusal. A new endpoint that
  takes a body or parameters adds its schema there. The one exception is the callback proxy
  (§5.8): it forwards the agent's request unchanged, so its body is not the gateway's to check.
- **Self-contained.** Nothing here needs the Rails code. The protocol lives with the runner,
  under `runner/`, and the runner's code is written against this directory, never against
  the gateway's code (DESIGN.md §14.1).

## 1. Transport

- **HTTPS**, to the platform's host on port 443. Every path is under `/runner/v1/`.
- **JSON bodies** in UTF-8, sent with `Content-Type: application/json`. Keys are `snake_case`.
  The callback proxy (§5.8) carries the agent's own requests and answers, whatever they are.
- **Timestamps** are ISO 8601 strings in UTC with a `Z` offset, to the second:
  `2026-10-31T14:00:00Z`.
- **No cookie session and no CSRF token.** The gateway sets no cookie.
- A path the gateway does not serve answers `404`.
- **A connection that stops answering is dropped, not reused.** A network that drops packets
  leaves the runner's open connection without a close. The runner pings an HTTP/2 connection
  that has been silent for 15 s and closes it when the ping is not answered within 10 s, and
  closes its idle connections after a request got no answer, so the retry dials a new one. After
  the network is back, the next poll, heartbeat or token request reaches the gateway within about
  a minute.

Every request carries these three headers, except a request to the release endpoints (§5.6,
§5.7), which takes none of them:

| Header | Value | Refused with |
| --- | --- | --- |
| `Authorization` | `Bearer <token>`, the token kind the endpoint takes (§4) | `401 invalid_token` |
| `X-Aixle-Runner-Protocol` | A protocol version the platform supports: `1`, exactly | `400 unsupported_protocol` |
| `X-Aixle-Runner-Version` | The runner's own version, a strict [Semantic Versioning 2.0](https://semver.org) version (`1.4.0`, `1.5.0-rc.1+build.7`; no `v` prefix) | `400 invalid_runner_version` |

**The protocol versions the gateway accepts** are the platform's pins,
`protocol_supported` in the `runners.release` block of the platform's `config/settings.yml`
(DESIGN.md §14.2), which lists `1` today. After the first protocol bump it lists the current and the previous version (§7).

**The version grammar is strict SemVer 2.0.** `MAJOR.MINOR.PATCH`, each a number without leading
zeros, then an optional `-PRERELEASE` of dot-separated identifiers (`0-9A-Za-z-`, none empty, a
numeric one without leading zeros), then an optional `+BUILD` of dot-separated identifiers. So
`1.4`, `v1.4.0`, `01.2.3`, `1.2.3-01`, `1.2.3-..`, `1.2.3-` and `1.2.3+` are refused. Versions are
ordered by SemVer precedence, with `+BUILD` ignored: `1.5.0-rc.1` is below `1.5.0`, and the
platform's minimum and recommended versions compare that way (§5.1, §5.4).

## 2. Limits

- **Body size: 2 MiB.** A request body over 2 MiB, chunked bodies included, is answered `413` by
  the platform's ingress before the application reads it. On the callback proxy (§5.8) the
  runner relay answers it, as the relay streams those bodies. That `413` does not have the JSON
  refusal shape.
- **Rate limits**, each counted over a fixed 60-second window:

  | Limit | Counted per | Applies to |
  | --- | --- | --- |
  | 600 requests a minute | bearer token | every `/runner/v1/*` request |
  | 3000 requests a minute | client IP | every `/runner/v1/*` request |
  | 30 requests a minute | client IP | `POST /runner/v1/register` |

  A request over a limit is answered `429` with a plain-text body, not the JSON refusal shape,
  and no `Retry-After` header. The release endpoints carry no token, so only the per-IP limit
  counts them. A runner at rest makes one request every 25 s (the long-poll), so
  it stays far below these limits. The callback proxy's requests (§5.8) count against the same
  limits as the machine's own.
- **Caching.** Every response that carries a token (`register` and `token`), every `GET ops`
  response, every `check-in` response and every answer of the release endpoints has
  `Cache-Control: no-store`.
- **Uploads are not requests to the gateway.** Output and files over the 1 MiB output cap go to a
  signed URL of the platform's storage that an op's payload names (§6.5), and are not subject to
  the 2 MiB body cap, the rate limits or the token of this section.

## 3. Refusals

A refusal is a JSON object of two strings:

```json
{ "code": "invalid_token", "message": "The token is unknown, used, revoked or expired." }
```

`code` is the machine-readable code and the contract. `message` is for people and may change.

The code's key follows the request's `X-Aixle-Runner-Version`: `code` for 0.8.0 or above, and
`error` for a version below it (a pre-release of 0.8.0 included) and for a missing or invalid
one, as on the release endpoints. A refusal never carries both: runners up to 0.7.2 read a code
only from an object of exactly `error` and `message`. A runner reads `code`, then `error`, and
ignores the fields it does not know. `error` goes away once `min_version` is 0.8.0 or above.

These are the only refusals without this shape (an answer the callback proxy forwards, §5.8, is
the platform endpoint's own, not a refusal):

- `413`, for a body over the cap (§2);
- `429`, for a request over a rate limit (§2);
- a `404` for a path the gateway does not serve;
- a `400` for a `POST /register`, `POST /check-in` or `POST /ops/:id/result` body that is not valid JSON. Its body
  is an HTML page or `{"status": 400, "error": "Bad Request"}`, depending on `Accept`. That
  `error` is not a code of the table below. The body is parsed after steps 1 to 4 of the check
  order, so a malformed body with a bad header, token, runner or flag gets that refusal
  instead.

| `code` | Status | Endpoints | Meaning |
| --- | --- | --- | --- |
| `unsupported_protocol` | 400 | all | `X-Aixle-Runner-Protocol` is missing or not `1`. The message names the version the gateway speaks. |
| `invalid_runner_version` | 400 | all | `X-Aixle-Runner-Version` is missing or not a semantic version. |
| `invalid_request` | 400 | `GET ops`, releases | `after` or `wait` is malformed or out of range (§5.4), or a release's version or platform is malformed (§5.6, §5.7). |
| `runner_version_unsupported` | 400 | `register`, `check-in` | `X-Aixle-Runner-Version` is below the platform's minimum. The message names the minimum (§5.1, §5.9). |
| `invalid_token` | 401 | all | The token is unknown, of the wrong kind for the endpoint, revoked, expired, already used (a registration token), or of an unregistered machine. |
| `runner_revoked` | 401 | all | The token is valid, but its runner is revoked or deleted. |
| `credential_reuse_detected` | 401 | `token` | A spent refresh token was presented again, and it was not a retry after a lost response. Its whole family is now revoked (§4). |
| `runners_disabled` | 403 | all | External runners are turned off for the runner's company. The credentials stay valid. |
| `not_found` | 404 | `ops/:id/result`, releases, `tunnel-ticket` | The op does not exist, or belongs to another machine; or the platform pins no such release (§5.6, §5.7); or the platform does not offer the interactive tunnel (§5.11). |
| `no_session` | 409 | `tunnel-ticket` | The machine holds no session, so it opens no tunnel (§5.11). |
| `invalid_ticket` | 401 | the tunnel upgrade (§8.11) | The ticket is missing, malformed, forged or expired. The relay serves it, not the gateway. |
| `ticket_replayed` | 403 | the tunnel upgrade (§8.11) | The ticket was used already. |
| `unavailable` | 503 | the tunnel upgrade (§8.11) | The relay cannot take connections now: it is restarting, or its Redis is down. |
| `route_not_allowed` | 404 | `proxy` | The route, its method or the path below it is not on the proxy's allow-list (§5.8). |
| `session_not_on_environment` | 403 | `proxy` | The request carries no key of the session that holds this machine now: the key is missing or wrong, it is another session's, or the machine holds no session (§5.8). |
| `upstream_unavailable` | 502 | `proxy` | The platform's endpoint for the route did not answer (§5.8). |
| `invalid_registration` | 422 | `register` | The body is invalid: a blank or missing `name`, `facts` that is not an object (`null` included), or a field over 255 characters. An `X-Aixle-Runner-Version` over 255 characters is refused this way too, since it is recorded with the machine, and before the `min_version` check, so the answer does not depend on the pins. |
| `invalid_result` | 422 | `ops/:id/result` | The result body is invalid (§5.5). |
| `invalid_check_in` | 422 | `check-in` | The body is invalid: `os` or `arch` is not a string of at most 255 characters, or `facts` is not an object (`null` included). An `X-Aixle-Runner-Version` over 255 characters is refused this way too (§5.9). |

**Check order.** Every request is checked in this order, and the first failure answers:

1. `X-Aixle-Runner-Protocol`, then `X-Aixle-Runner-Version`. They are checked before the token, so
   a bad header is reported even with a bad token.
2. The token: known, of the endpoint's kind, unrevoked, unexpired, not of an unregistered
   machine and, for a registration token, unused. Anything else is `invalid_token`, before the
   runner or the flag is looked at, so a dead token learns nothing about either. The one
   exception is a spent refresh token: it passes this step, even past its own expiry, so that
   `POST /token` can tell a retry after a lost response from a reuse, and answer
   `credential_reuse_detected` for a reuse (§4).
3. The runner's status: revoked or deleted is `runner_revoked`. The gateway caches this check for
   up to 5 seconds, so a revocation reaches it within 5 seconds.
4. The `external_runners` flag for the runner's company: off is `runners_disabled`.
5. The endpoint's own parameters and body.

Revoking a runner also revokes every token it has, so after a revocation its tokens are usually
refused at step 2 with `invalid_token`. `runner_revoked` is what a runner sees inside the window
before that, or when `register` or `token` race a revocation.

**After the long-poll's wait.** A `GET ops` that waited (`wait` above 0) runs steps 2 to 4 again
before it answers. A token revoked, a machine unregistered or the flag turned off during the wait
then gets the refusal, not the ops (§5.4).

### What a runner does on each refusal

| Refusal | The runner |
| --- | --- |
| `401 invalid_token` from an endpoint that takes the access token | Refreshes once (`POST /token`) and retries with the new access token. If the refresh is refused with `401`, the credentials are dead: it stops and asks for re-registration. |
| `401 invalid_token` from `POST /token` | Stops and asks for re-registration. The machine's credentials are gone (unregistered, revoked or unused for 30 days). |
| `401 invalid_token` from `POST /register` | Reports that the registration token is unknown, used or expired, and asks the operator for a new one. It does not retry. |
| `401 credential_reuse_detected` | Deletes its stored credentials and stops: someone else held its refresh token. Re-registration is required. |
| `401 runner_revoked` | Stops. The runner was revoked or deleted; the machine can only join again by registering with a new token of a live runner. |
| `403 runners_disabled` | Keeps its credentials, backs off and retries. Once the company's runners are enabled again, the same tokens work. |
| `429` | Backs off and retries. The windows are 60 seconds long. |
| `413` | Does not resend the same body. |
| `400 unsupported_protocol`, `400 invalid_runner_version`, `400 runner_version_unsupported` | Stops and reports that `aixle-runner` must be updated, with the gateway's message. Retrying cannot succeed. A refused `register` leaves the registration token usable. A refused `check-in` stops the host runner before it takes an op. |
| `400 invalid_request`, `422 invalid_result`, `422 invalid_check_in` | A bug in the runner: it reports it and does not resend the same request. |
| `400` without the JSON refusal shape | A bug in the runner, which sent a body that is not valid JSON: it reports it and does not resend the same body. |
| `422 invalid_registration` | Reports the problem with its configuration. The registration token is not spent, so `configure` can be run again with the same token once the input is fixed. |
| `404 not_found` from a result | Drops that result: the op is not this machine's. |
| `409 no_session` from `tunnel-ticket` | Opens no tunnel, and asks again when the machine holds a session (§5.11). |
| `404 not_found` from `tunnel-ticket` | The platform stopped offering the tunnel: backs off and retries. |
| `401 invalid_ticket`, `403 ticket_replayed` from the tunnel upgrade | Mints a new ticket and retries once, then backs off (§8.11). |
| `503 unavailable` from the tunnel upgrade | Backs off and retries (§8.11). |
| A refusal of the proxy route (§5.8) | Passes it on to the agent as it is, with its `X-Aixle-Runner-Refusal` header, after the one refresh and retry of an `invalid_token`. The agent's own client decides what to do. |

"Backs off" means retrying with increasing delays, with jitter, so that a fleet of machines does
not retry in step.

**A network error on `POST /token`.** When the connection fails before the runner has the
response (a timeout, a reset, a dropped connection), the runner does not know whether the
gateway spent its refresh token. It backs off and retries with the same refresh token. The
gateway answers such a retry like a rotation, within the limits of §4.

## 4. Tokens

Tokens are opaque strings with a prefix by kind, so a leaked one is recognisable. A runner must
not parse anything after the prefix. The gateway stores only a digest of each token: a token is
returned once, by the response that issues it.

| Kind | Prefix | Issued by | Lifetime | Sent to |
| --- | --- | --- | --- | --- |
| Registration | `arreg_` | The platform, for a `manual` runner ("Add machine") | Single use, valid for 1 hour | `POST /register` |
| Access | `aracc_` | `register` and `token` | 1 hour | `DELETE /registration`, `POST /check-in`, `POST /heartbeat`, `GET /ops`, `POST /ops/:id/result`, the proxy route |
| Refresh | `arref_` | `register` and `token` | 30 days, and spent by its one use | `POST /token` |

The rules:

- **A registration token registers one machine.** It is spent only by a registration that
  succeeds, so a refused `register` (bad headers, `422`, flag off) leaves it usable. A second use,
  or a use after 1 hour, is `invalid_token`.
- **An access token is valid for 1 hour.** `access_token_expires_at` says when. A runner
  refreshes before that time, or on an `invalid_token` from an access endpoint.
- **A refresh token rotates on every use.** `POST /token` spends it and returns a new access and
  refresh pair of the same family. The runner stores the new pair before it uses it, and from
  then on presents only the new refresh token. The previous access token stays valid until its
  own expiry.
- **A refresh token not used for 30 days expires.** `refresh_token_expires_at` says when. Using it
  after that is `invalid_token`.
- **Reusing a refresh token revokes its family.** A spent refresh token presented again means two
  holders have it: the gateway answers `credential_reuse_detected` and revokes every token of the
  family, the newest pair included. This holds even after the spent token's own 30-day expiry.
- **Except a retry after a lost response.** A spent refresh token presented again is a retry,
  not a reuse, when both of these hold:
  - it was spent less than 60 seconds ago;
  - the pair its spend issued is unused: the gateway has accepted neither its access token nor
    its refresh token.

  The gateway then revokes that unused pair and answers `200` with a fresh pair of the same
  family, exactly as a rotation does. The 60 seconds count from the first spend, so a retry does
  not extend them, and a second retry within them revokes the first retry's pair. Anything else
  is reuse: a spent token presented 60 seconds or more after its spend, after the pair it issued
  was used, or two or more rotations old.
- **The retry's limit.** A runner retries a failed refresh about 1, 3, 7, 15 and 31 seconds after
  the first failure, so a dropped connection of up to about 30 seconds is covered. If the
  connection drops right after the gateway commits the rotation and stays down longer, the
  retry comes after the 60 seconds and is reuse: the machine must be registered again.
- **Unregistering revokes every token of the machine** (`DELETE /registration`), and revoking or
  deleting the runner revokes every token of every one of its machines.

A runner keeps its tokens in a file only its own user can read, and never logs them.

## 5. Endpoints

| Endpoint | Token | Answer |
| --- | --- | --- |
| `POST /runner/v1/register` | registration | `201` with the environment and a token pair |
| `DELETE /runner/v1/registration` | access | `204` |
| `POST /runner/v1/token` | refresh | `200` with a token pair |
| `POST /runner/v1/check-in` | access | `200` with the environment, the config and, maybe, `update` |
| `POST /runner/v1/heartbeat` | access | `204` |
| `POST /runner/v1/tunnel-ticket` | access | `200` with a ticket for the tunnel, or `409 no_session` |
| `GET /runner/v1/ops` | access | `200` with up to 20 ops |
| `POST /runner/v1/ops/:id/result` | access | `200` with the op's state |
| `GET /runner/v1/releases/:version/:os-:arch` | none | `302` to the binary, with its pinned SHA-256 |
| `GET /runner/v1/releases/:version/checksums` | none | `200` with the pinned SHA-256 of each binary |
| `ANY /runner/v1/proxy/:route/*` | access | The platform endpoint's own answer (§5.8) |

Each endpoint that takes a token can also answer the refusals of §3 for every endpoint
(`unsupported_protocol`, `invalid_runner_version`, `invalid_token`, `runner_revoked`,
`runners_disabled`, `413`, `429`). The release endpoints check no header, token, runner or flag,
and can answer only their own refusals and `429`. The refusals listed below are the endpoint's
own.

### 5.1 `POST /runner/v1/register`

`aixle-runner configure` on a machine: spends the registration token and creates the machine,
which the platform calls an environment.

**A token bound to an environment.** The token of a `manual` runner is bound to nothing: the
machine that spends it creates its environment, `registered`. A token the platform minted for an
environment it created itself (a machine it built for one session) is bound to that row, and
`register` fills the row instead of creating one. The request, the answer and the fixtures are the
same: the runner cannot tell the two apart and does not change. The row must be one of the token's
own runner and still be coming up (`provisioning` or `booting`); a row that is another runner's,
`gone`, `failed`, being torn down or already registered answers `invalid_token`, as a used or revoked
token does, and the token is spent only by a registration that passes. `environment.state` in the
answer is `registered` for the first and `booting` for the second, and a runner does not parse it.

| Field | Type | Rule |
| --- | --- | --- |
| `name` | string | Required. Leading and trailing spaces are dropped, and it must not be blank then. At most 255 characters. |
| `os` | string | Optional, a string, at most 255 characters, e.g. `linux`. Any other value, `null` included, is refused with `invalid_registration`. |
| `arch` | string | Optional, a string, at most 255 characters, e.g. `amd64`. Any other value, `null` included, is refused with `invalid_registration`. |
| `facts` | object | Optional, default `{}` when the key is absent. What the machine reports about itself, e.g. `{"docker": "27.1.0"}`. Omit it or send an object: `null` is refused with `invalid_registration`. |
| `auto_update` | boolean | Optional, default `true`. `false` is `aixle-runner configure --no-auto-update`: the platform never offers the machine an update (§5.4). `null` is refused with `invalid_registration`. |

The `X-Aixle-Runner-Version` and `X-Aixle-Runner-Protocol` of the request are recorded as the
machine's runner and protocol versions.

**The minimum version.** A runner whose `X-Aixle-Runner-Version` is below the platform's
`min_version` (`runners.release` in `config/settings.yml`) is refused with
`400 runner_version_unsupported`, and the message names the minimum, e.g. `aixle-runner 1.1.9 is no longer supported (minimum 1.2.0).
Update aixle-runner.` The check comes after the token, the runner and the flag (§3, step 5), so a
dead token learns nothing about the minimum, and it does not spend the registration token. The
platform pins no minimum yet. A machine that registered before the minimum was raised is not
refused by the other endpoints: a session is never killed because a newer runner came out
(DESIGN.md §14.4), and its long-poll is offered the update instead (§5.4).

`201 Created`, with `Cache-Control: no-store`:

```json
{
  "environment": { "id": 42, "key": "aixle-r7-1f2e3d4c", "display_name": "build-01", "state": "registered" },
  "access_token": "aracc_…",
  "access_token_expires_at": "2026-10-31T15:00:00Z",
  "refresh_token": "arref_…",
  "refresh_token_expires_at": "2026-11-30T14:00:00Z"
}
```

`environment.id` is an integer and `environment.key` an opaque string; a runner does not parse
either.

Its own refusals: `422 invalid_registration` for an `X-Aixle-Runner-Version` over 255
characters, then `400 runner_version_unsupported`, then
`422 invalid_registration` for the body. None of them spends the token. An overlength version is
refused the same way whatever `min_version` is. Two machines that race on one token create one environment; the other gets
`invalid_token`.

Schema: [`schemas/v1/register.request.json`](schemas/v1/register.request.json). Fields it does not
know are ignored: `aixle-runner` 0.2.0 still sends `"ephemeral": false`, and registers.
`name` blank once trimmed and a value over 255 characters are checked when
the machine is recorded, with the same refusal.

Fixtures: `register/` (`below_min_version`, `no_auto_update` among them), `headers/`.

### 5.2 `DELETE /runner/v1/registration`

`aixle-runner unregister`: the machine leaves its runner. No body. `204 No Content` with an empty
body. The machine's environment is marked gone and every token of the machine is revoked, so its
next request is `invalid_token`. A session that runs on the machine is not waited for (§9): the
platform enqueues none of its ops from then on.

Fixtures: `unregister/`.

### 5.3 `POST /runner/v1/token`

The refresh token, sent as the bearer, is exchanged for a new pair (§4). No body. `200 OK`, with
`Cache-Control: no-store`:

```json
{
  "access_token": "aracc_…",
  "access_token_expires_at": "2026-10-31T15:00:00Z",
  "refresh_token": "arref_…",
  "refresh_token_expires_at": "2026-11-30T14:00:00Z"
}
```

Its own refusal: `401 credential_reuse_detected`, for a spent refresh token presented again. A
spent refresh token presented again within 60 seconds of its spend, while the pair the spend
issued is unused, is a retry after a lost response instead: it answers `200` with a fresh pair,
and the unused pair is revoked (§4).

Fixtures: `token/`.

### 5.4 `GET /runner/v1/ops?after=<sequence>&wait=<seconds>`

The long-poll a runner takes its machine's ops from.

| Parameter | Default | Rule |
| --- | --- | --- |
| `after` | `0` | A non-negative integer, at most `9223372036854775807` (2^63 − 1). The highest `sequence` the runner has taken. |
| `wait` | `25` | A non-negative integer, in seconds. A value above 25 is treated as 25. `0` answers at once. |

Anything else is `400 invalid_request`. Schema:
[`schemas/v1/ops.query.json`](schemas/v1/ops.query.json); a parameter written as a base-10
integer is read as that integer before it is checked.

`200 OK`, with `Cache-Control: no-store`:

```json
{
  "ops": [
    { "id": 1031, "sequence": 7, "op": "exec", "session_id": 123, "deadline_at": "2026-10-31T14:05:00Z", "payload": { } },
    { "id": 1032, "sequence": 8, "op": "env.reset", "deadline_at": "2026-10-31T14:15:00Z", "payload": { } }
  ]
}
```

- **What is returned.** The machine's own ops with a `sequence` above `after` and no result yet,
  oldest first, at most 20. A full batch means more may be waiting: the runner polls again at once
  with the new `after`.
- **Waiting.** With nothing to return, the platform holds the request for up to `wait` seconds and
  answers as soon as an op is enqueued. When the wait ends with nothing, the answer is
  `{"ops": []}`, and the runner polls again. The gateway or the runner relay may hold it, and a
  runner cannot tell which: the relay makes short reads (`wait=0`) on the runner's own token, so
  every check of §3 and every limit of §2 applies to each of them. An `X-Aixle-Runner-Wake` header
  on an answer is the relay's and is stripped there; a runner ignores it.
- **One waiting poll per machine.** Only one poll of a machine waits at a time. A newer poll with
  `wait` above 0 ends the machine's older waiting poll, which answers `{"ops": []}` at once, and
  the newer one waits. A poll with `wait=0` ends no other poll. Two polls that start together may
  both answer `{"ops": []}`. No op is lost: an op stays deliverable until `after` acknowledges it.
  A runner that sends one poll at a time never sees this.
- **Acknowledging.** `after` is the acknowledgement: an op at or below it is not returned again.
  An op above it is returned by every poll until it is acknowledged or has a result. So a runner
  sets `after` to the highest `sequence` it has recorded, and must expect to receive an op it has
  already seen; it recognises one by its `id`.
- **`delivered`.** The gateway marks the ops it returns `delivered`. That does not prove the runner
  received them: a response lost on the network, or a poll refused by the check after its wait,
  leaves them `delivered` too. They are still returned until acknowledged.
- **The check after the wait.** A poll that waited checks the token, the runner and the flag
  again before it answers (§3). If one fails, it answers the refusal without the ops, and those
  ops stay deliverable.
- **`update`.** An answer without ops may carry the update the platform recommends for the
  machine:

  ```json
  {
    "ops": [],
    "update": {
      "version": "1.5.0",
      "sha256": "4f2b…"
    }
  }
  ```

  `version` is the platform's `recommended_version`, and `sha256` the pinned digest of its binary
  for the machine's registered `os` and `arch`, in lowercase hex. It names no URL: the runner asks
  its own platform for the release (§5.6, §5.7). It is there only when all of these hold, read
  once the wait is over: the machine holds no session, the request's `X-Aixle-Runner-Version` is below `recommended_version`, the
  binary for the machine's `os` and `arch` is pinned, and neither the runner (`config.auto_update:
  false`) nor the machine (`auto_update: false` at register) opted out. An answer with ops never
  carries it. The answer of `check-in` carries the same field under the same rule (§5.9). A runner
  that does not update itself ignores it (§7).

  **What a runner does with it** (DESIGN.md §14.4). Only while it holds no session container,
  only towards a version above its own, and never on a machine configured with
  `--no-auto-update`: it reads the release's checksums (§5.7) and asks the release URL where the
  binary is (§5.6), both on the platform URL it was configured with; refuses the update unless
  the `sha256` of all three agrees; downloads the binary into the directory of its own binary,
  checks its SHA-256 against the pinned one, and only then renames it over its own binary and
  exits, so that its supervisor starts the new one. A binary whose digest does not match is
  deleted and the running one is kept; the runner tries that version again an hour later at the
  earliest.

Fixtures: `ops/` (`update_offered` for `update`; all with `wait=0`; the waiting itself, and a newer poll ending an older one, are
tested by the gateway's own tests).

### 5.5 `POST /runner/v1/ops/:id/result`

The runner's outcome of one op, `:id` being the op's `id`.

| Field | Type | Rule |
| --- | --- | --- |
| `status` | string | Required: `ok`, `error` or `expired`. |
| `exit_code` | integer | Optional. |
| `stdout` | string | Optional. |
| `stderr` | string | Optional. |
| `data` | object | Optional. What the op returns beyond its output. |
| `error` | object | Optional. Exactly `{"class": <string>, "message": <string>}`, no other keys. |

A `null` field counts as absent, and other fields are ignored. A field of the wrong type, or an
`error` of any other shape, is `422 invalid_result`.

| `status` | Means | The op's `state` |
| --- | --- | --- |
| `ok` | The op ran and succeeded. | `completed` |
| `error` | The op ran, or tried to, and failed. | `failed` |
| `expired` | The runner received the op after its `deadline_at` and did not run it (§6). | `expired` |

`200 OK`:

```json
{ "id": 1031, "state": "completed" }
```

**The first result wins.** A result for an op that already has one answers `200` with the state
the first result set, and changes nothing. So a runner that is not sure its result arrived sends
it again.

Its own refusals: `404 not_found`, for an op of another machine or no op at all, and
`422 invalid_result`.

Schema: [`schemas/v1/op_result.request.json`](schemas/v1/op_result.request.json). JSON Schema
counts `1.0` as an integer, so an `exit_code` of `1.0` is accepted, and stored as `1`.

Fixtures: `ops/`.

### 5.6 `GET /runner/v1/releases/:version/:os-:arch`

The platform's own URL of a runner binary, and the only one an installer or a runner knows
(DESIGN.md §14.3): `:version` a SemVer version such as `0.1.0`, and `:os-:arch` one of
`linux-amd64` and `linux-arm64`. No token and no header: an operator downloads the binary before
the machine has either.

`302 Found`, with `Cache-Control: no-store`:

| Header | Value |
| --- | --- |
| `Location` | Where the binary is: the `runner-v<version>` GitHub Release's asset `aixle-runner-<os>-<arch>`, or a mirror the platform's pins name |
| `X-Aixle-Runner-Sha256` | The binary's SHA-256, lowercase hex, from the platform's pins |

The digest comes from the platform's pins (`runners.release` in `config/settings.yml`), not from
the host the binary is on, so a binary changed there fails verification. A client checks the SHA-256 of what
it downloaded against it before it runs the binary.

Its own refusals: `400 invalid_request`, for a version that is not a SemVer version or a platform
not of the form `<os>-<arch>` (schema: [`schemas/v1/releases.params.json`](schemas/v1/releases.params.json)),
and `404 not_found`, for a version or platform the platform does not pin. Nothing unpinned is
served. The refusals have `Cache-Control: no-store` too, so none outlives the deploy that pins
the version.

Fixtures: `releases/`.

### 5.7 `GET /runner/v1/releases/:version/checksums`

The pinned digests of a release, the same that §5.6 sends, for every binary of the version. No
token and no header. `200 OK`, with `Cache-Control: no-store`:

```json
{
  "version": "1.5.0",
  "binaries": {
    "linux-amd64": { "sha256": "4f2b…" },
    "linux-arm64": { "sha256": "9c1d…" }
  }
}
```

The digests are those of the release's own `checksums.txt`, as copied into the platform's pins.
Its own refusals, with `Cache-Control: no-store` as well: `400 invalid_request`, for a
malformed version, and `404 not_found`, for a version the platform does not pin. Schema:
[`schemas/v1/releases.params.json`](schemas/v1/releases.params.json).

Fixtures: `releases/`.
### 5.8 `ANY /runner/v1/proxy/:route/*`: the callback proxy

An agent calls the platform back: its MCP server, `finish_session` included, the agent credential
write-back and refresh, git and cloud credentials, and stored files. On hosted it calls the
platform's internal address, which a customer's network cannot reach. On a runner it calls a
proxy on `127.0.0.1` next to it, which relays to the host runner, which calls this route with the
machine's access token. The gateway forwards the request to the internal endpoint.

**The local proxy.** The platform gives a runner session its callback addresses as
`http://127.0.0.1:<port>/<route>`, and the agent calls `http://127.0.0.1:<port>/<route>/<path>`:

- **The sidecar**, by default. `container.start` (§6.2) starts a second container per session,
  the proxy sidecar, before the agent's: `aixle-runner --mode proxy` from the agent image, with
  the host runner's own binary bind-mounted read-only as its entrypoint. It owns the session's
  network namespace, which the agent container joins, and listens on `127.0.0.1:<proxy_port>`,
  the **proxy port** that `container.start`'s payload names. The platform configures it, `7690`
  by default, outside the agent image's own ports (7681, 7682, 4040, 4041, 8443, 8888); the host
  runner has no port setting of its own, so the two sides cannot disagree. It holds no credential. It relays every request, as it came, to the host runner over a
  Unix socket in a directory of the host runner's state directory that is bind-mounted, read-only,
  into the sidecar only, and streams the answer back.
- **The host runner's own listener**, with `network: host`. The agent shares the machine's
  network namespace, so there is no sidecar: the host runner listens on `127.0.0.1:<proxy_port>`
  of the machine, the session's own port, which `container.start`'s payload names (the platform
  gives a session `20000 + session id mod 10000` by default, both numbers configurable). Every process
  on the machine can then reach it, with the agent's own keys and no more.

On that socket, and on that listener, the host runner serves the proxy route only, for the
session's requests: never ops, results, `token` or another endpoint. A request for any other path
is answered `404 not_proxied` by the host runner itself, and so is a path that could lead out of
the proxy route once normalized: an empty, `.` or `..` segment after percent-decoding, or a
segment with an encoded `/` or a `\` (`/runner/v1/proxy/../ops`, `/mcp/%2e%2e/ops`, `//ops`).
One trailing slash is not an empty segment: `/mcp/` passes, as it does on hosted.
The host runner adds the machine's credential, so it does not rely on the gateway's router, or on
a proxy in front of it, to refuse such a path.

**The relay.** For `/<route>/<path>?<query>` the host runner sends
`<method> /runner/v1/proxy/<route>/<path>?<query>` to the gateway, with the agent's body and
headers unchanged, except that:

- `Authorization` is the machine's access token (the agent's own `Authorization` is not
  forwarded: the platform's endpoints take their keys in headers of their own);
- `X-Aixle-Runner-Protocol` and `X-Aixle-Runner-Version` are the host runner's, and any other
  `X-Aixle-Runner-*` header of the agent's is dropped;
- the hop-by-hop headers (`Connection`, `Keep-Alive`, `Transfer-Encoding`, `Upgrade`, …), and the
  headers that `Connection` names, are not forwarded.

A body over the 2 MiB cap (§2) is answered `413 body_too_large` by the host runner, and a body
that does not arrive within 30 s `408 body_timeout`, by the sidecar and by the host runner. The
answer has no total time limit, so that an MCP stream stays open as long as it sends data, but
the gateway cuts an answer that sends no data for 900 s: before the answer has started it is
`502 upstream_unavailable`, after it the stream ends. Without that limit a silent upstream would
hold a gateway thread for good, even after the runner has gone. A tool that runs longer is
asynchronous (`read_tool_result`). When the
gateway answers `401 invalid_token`, the host runner refreshes once and sends the request again,
as for every endpoint (§3). When it cannot reach the gateway at all, it answers
`502 relay_failed`. Refusals of the host runner have the JSON refusal shape, always with `code`,
and carry `X-Aixle-Runner-Refusal`.

**The gateway's checks**, in this order, after the common ones of §3:

1. **The route.** Only these routes, methods and paths pass; anything else is
   `404 route_not_allowed`, a path below the route that doesn't percent-decode strictly
   included: a raw octet outside ASCII, a `%` not followed by two hex digits, or decoded
   octets that aren't UTF-8. The host runner's relay refuses the malformed `%` too; the
   other two rules are the gateway's alone.

   | `:route` | Methods | Path below the route | The platform's endpoint | Session key |
   | --- | --- | --- | --- | --- |
   | `mcp` | `GET`, `POST`, `DELETE` | none | the session's MCP server | `X-Session-Key` |
   | `agent-credentials` | `POST` | none | the agent credential write-back | `X-Session-Id` and `X-Agent-Key` |
   | `agent-credentials-refresh` | `POST` | none | the agent credential refresh | `X-Session-Id` and `X-Agent-Key` |
   | `git-credentials` | `POST` | none | git credentials for GitHub, GitLab and Bitbucket | `X-Session-Id` and `X-Git-Key` |
   | `azure-git-credentials` | `POST` | none | git credentials for Azure DevOps | `X-Session-Id` and `X-Azure-Git-Key` |
   | `cloud-credentials` | `POST` | none | cloud credentials | `X-Session-Id` and `X-Cloud-Key` |
   | `assets` | `GET`, `HEAD` | `store/…`, with no empty, `.` or `..` segment, and none with a `/` or `\` once decoded | stored files | none |
   | `otel` | `POST` | `v1/…`, with the same segment rules | the OTLP collector (`otlp-ingest`): usage and telemetry exports | none; `UsageStatisticsService` finds the session by the token in the batch's resource attributes and drops the batch unless its `terminal_session_key` matches (`UsageStatistics::SessionKey`) |
2. **The session.** The request must carry the route's key of the session that holds this
   machine now; anything else is `403 session_not_on_environment`. So a session key copied out of
   a machine is useless anywhere but through that machine's credential, and only while its
   session runs there. Stored files carry no key, on the internal address either, so `assets`
   and `otel` need only a session on the machine.
3. **No body schema.** The body is the agent's, forwarded unchanged, so the gateway does not check
   it, and `schemas/v1/` has no schema for this route.

**The forward.** The gateway sends the request to the platform's endpoint over HTTP inside the
platform, unchanged, with `X-Aixle-Runner-Environment: <environment id>` added and the gateway's
own headers left out, and streams the answer back as it arrives: MCP's streamable HTTP can hold a
response open for as long as a tool runs. The answer is the endpoint's own, status, headers and
body, whatever they are; the gateway adds nothing to it, and drops only the hop-by-hop headers
and the ones the endpoint's `Connection` header names, as it does for the request. An endpoint
that does not answer is `502 upstream_unavailable`.

**Telling the two apart.** Every refusal of the gateway on this route, the common ones of §3
included, carries `X-Aixle-Runner-Refusal: <code>`. An answer without it is the endpoint's, and
the runner passes it on as it is: a `401` of the MCP server is the MCP server's. A redirect is
an answer like any other: the runner passes the `3xx` on and never follows it, so neither its
access token nor the agent's session-key headers go anywhere but this route.

Fixtures: `proxy/`. The streamed answer, the forwarded headers and the key of each credential
route are tested by the gateway's own tests (fixtures README).

### 5.9 `POST /runner/v1/check-in`

The host runner of a `manual` machine reports itself after **every start**, authenticated with
the environment's access token: no token is exchanged. The machine is already registered; the
check-in refreshes what the platform records about it.

| Field | Type | Rule |
| --- | --- | --- |
| `os` | string | Optional, at most 255 characters, e.g. `linux`. Absent leaves the recorded value as it is; any other value, `null` included, is refused with `invalid_check_in`. |
| `arch` | string | Optional, at most 255 characters, e.g. `amd64`. As `os`. |
| `facts` | object | Optional. What the machine reports about itself, e.g. `{"docker": "27.2.0"}`. It replaces the recorded facts. `null` is refused with `invalid_check_in`. |

A machine installed for host sessions (`--host-sessions`) also reports `facts.host`, an object: `ok`
(boolean), `agent_user`, `agent_uid`, `tools` (the path of each program found) and `problems` (the
failed checks, as text). A failed check is also in `facts.preflight_error`. One of the checks is that
`/workspace` is absent or was made by the install: the install records that in the runner's state
directory, which only root writes, and puts no file into `/workspace`, which the agent owns.

A `facts.preflight_error` (a string) says the machine can no longer run sessions, for example that
the Docker daemon is not reachable. The platform moves the machine to `failed` with that text in its
reason; the machine stays `failed` until it is revoked, and its credentials are refused from then on
(`invalid_token`, as for a revoked machine), so a later check-in does not return it.

The first check-in of an environment the platform built for a session (`booting`, §5.1) with no
`preflight_error` is what makes it ready for that session. An environment with a `preflight_error`
fails as above, and the platform deletes the machine. Nothing in the request or the answer
changes for the runner.

Other fields are ignored. The `X-Aixle-Runner-Version` and `X-Aixle-Runner-Protocol` of the request
are recorded as the machine's runner and protocol versions, **over** the ones it registered with.
So a machine that updated itself (§5.4) shows its new version once it restarted and checked in,
and the platform's "update available" reads the version from there.

**The checks** come after the common ones of §3 (step 5): an `X-Aixle-Runner-Version` over 255
characters is `422 invalid_check_in`, whatever the pins say, then a version below the platform's
`min_version` is `400 runner_version_unsupported`, with the upgrade message as for `register`
(§5.1), then the body is checked. A refused check-in records nothing. The refusal at check-in is
the one place a machine below the minimum meets it after it registered: it comes when the runner
starts, never in the middle of a session (DESIGN.md §14.4).

**Known limitation: no drain-safe mode for `min_version`.** A host that restarts while a session
container is still running, after the platform raised `min_version`, stops at its check-in (the
refusal above) before it takes an op, so the platform can no longer issue ops for that session
until the runner is updated and starts again. The session container itself keeps running, and the
session continues once the updated runner resumes. `min_version` is raised deliberately and only
for a protocol break; the runbook for raising it (`docs/operations/releasing.md`) says to update
the machines first.

`200 OK`, with `Cache-Control: no-store`:

```json
{
  "environment": { "id": 42, "key": "aixle-r7-1f2e3d4c", "display_name": "build-01", "state": "registered" },
  "config": { "upload_max_bytes": 33554432 },
  "update": { "version": "1.5.0", "sha256": "4f2b…" }
}
```

- `environment` is as `register` answers it (§5.1).
- `config` is what the platform tells the runner about its limits. `upload_max_bytes` is the
  largest object the platform takes for an op's output or file (§6.5). It is for the runner's log:
  each upload slot of an op carries its own `max_bytes`, which is what binds. A runner ignores a
  `config` key it does not know.
- `config.tunnel` is there only when the platform offers the interactive tunnel (§5.11, §8). It is an
  object: `mode` says when the runner connects, and `path` is the path of the WebSocket on the gateway's
  host. `"mode": "session"` is the only mode of protocol 1: the runner connects while its machine
  holds a session and closes the connection when the session is gone (§8.11). A runner that does not
  know the mode, or finds no `tunnel`, opens no tunnel. A `path` that does not start with
  `/runner/v1/` is ignored in favour of `/runner/v1/tunnel`. The runner reads it at its check-in, so a
  platform that turns the tunnel on reaches a machine when the runner next starts.
- `update` is there under the rule of the `GET ops` answer without ops (§5.4), read after the
  report is recorded: the machine holds no session, the request's version is below
  `recommended_version`, the binary for the machine's `os` and `arch` is pinned, and neither the
  runner nor the machine opted out. A runner that holds a session when it restarts, and checks in
  with it, gets none. What the runner does with it is §5.4's.

**What the runner does.** It checks in once the callback proxies of the sessions already running
on the machine are served again, and before it takes its first op. A check-in that fails in a way
it can wait out (a network error, `429`, a `5xx`, `403 runners_disabled`) is retried with backoff,
five attempts at most; then the runner logs it and starts its ops loop without a check-in (the
next start tries again), so a failing check-in route does not stop a machine that can work. A `422 invalid_check_in` is a bug in the runner: it is logged, and the
runner goes on without a check-in. The refusals that end its work (§3) end it here too.

Its own refusals: `422 invalid_check_in`, and `400 runner_version_unsupported`.

Schema: [`schemas/v1/check_in.request.json`](schemas/v1/check_in.request.json).

Fixtures: `check_in/` (`tunnel_config.json` for `config.tunnel`).

### 5.10 `POST /runner/v1/heartbeat`

The host runner of a `manual` machine saying it is alive while **no poll is outstanding**. It runs one
op at a time and does not poll while it runs one, so without a heartbeat the platform would hear
nothing from it for as long as the op takes (an image pull of several minutes, say), and would
count the machine offline. Authenticated with the environment's access token.

The request has no body, and the gateway does not read one. A body may carry something in a later
release; a runner sends none in protocol 1.

`204 No Content`, with no body. Every authenticated request of a machine records that the
platform heard from it, at most once every 15 seconds (`GET ops` and its answer, `POST ops/:id/result`,
`POST check-in`, `POST token` and the proxy among them); the heartbeat is the one that does nothing
else.

**What the runner does.** While it runs an op, and while it posts the op's result, it sends a
heartbeat **at least every 25 seconds** (`aixle-runner` sends one every 20), so that the gap
between two requests of the machine stays under the 25 seconds of a poll. It sends none while a
poll is outstanding, which is the heartbeat then. A heartbeat that fails is not retried: the next
comes in its turn, and a refusal that ends the runner's work (§3) reaches it through the requests
it makes anyway. The platform counts a machine as heard for 90 seconds after its last request.

Its own refusals: none. It answers the common refusals of §3.

Fixtures: `heartbeat/`.

### 5.11 `POST /runner/v1/tunnel-ticket`

The host runner of a machine asking for the ticket it opens the interactive tunnel with (§8). The ticket
is a short-lived credential for the platform's `runner-relay` service, so that the access token never
reaches the relay and the throttles of §2 count each ticket request. Authenticated with the
environment's access token. The request has no body, and the gateway does not read one.

`200 OK`, with `Cache-Control: no-store`:

```json
{ "ticket": "artun_eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJ2IjoxLC4uLn0.q1w2e3...", "expires_at": "2026-11-20T15:01:00Z" }
```

- `ticket` is a bearer credential: the runner presents it once, as `Authorization: Bearer <ticket>`, on the
  tunnel's upgrade (§8.11), and never logs it. **A runner treats it as opaque**: it does not parse it and
  does not depend on its format. The platform makes it `artun_` followed by a standard compact JWT
  (RFC 7519), signed with HS256 under a key that the gateway and the relay share and no runner has. The
  `artun_` prefix is for secret scanners. The claims are a JSON object,
  `{"v":1,"e":<environment id>,"r":<runner id>,"s":<session id>,"jti":"<unique id>","exp":<unix seconds>}`.
  Only the platform and the relay read them, and a runner never believes itself about which session it holds.
- `expires_at` is 60 seconds after the ticket was minted. The relay refuses a ticket past it, with 5
  seconds of tolerance for clocks, and a second use of the same ticket.

**The checks** are the common ones of §3. A platform that has no relay configured (no ticket key) then
answers `404 not_found`. Whether it mints a ticket does not depend on its check-in telling runners to connect
(§5.9): a platform can answer tickets before it turns the tunnel on for its runners, and a runner asks only after
its check-in said so; a machine that holds no session answers `409 no_session`, so an idle
machine opens no connection. The session in the claim is the one that holds the machine when the ticket is
minted.

**What the runner does.** It asks only when its check-in said the tunnel is on (§5.9) and its machine holds a
session, and asks again for each connection, a reconnect included: a ticket is used once. A `409
no_session` is not an error: the runner asks again when the machine holds a session. Any other refusal is
the common table's (§3).

Its own refusals: `409 no_session`, and `404 not_found` for a platform that does not offer the tunnel.

Fixtures: `tunnel_ticket/`.

## 6. Ops

An op, as `GET ops` returns it:

| Field | Type | Meaning |
| --- | --- | --- |
| `id` | integer | The op's identity, used in its result's path and to recognise a redelivery. |
| `sequence` | integer | Its position in the machine's queue. Each op's is greater than every earlier op's. |
| `op` | string | The op's name, below. |
| `session_id` | integer | The session a session op is for, above 0. A session op always has it; an environment op (`env.scrub`, `env.reset`) never has the key. |
| `deadline_at` | timestamp | A runner that receives the op after this time does not run it, and reports `expired`. |
| `payload` | object | The op's arguments. |

The result shape is the body of §5.5.

**The session ops** are `exec`, `write_file`, `read_file`, `batch`, `status`, `logs`,
`container.start`, `container.stop`, `host.start`, `host.stop`, `session.start` and `session.stop`. Every one of them acts
for the session its envelope names, and for no other (§6.2, §6.3):

- A session op whose envelope has no `session_id` is not run: it answers an `error` result with
  `error.class` `session_required`.
- A session op that finds the environment's session container labelled with another session
  (`aixle.com/session`) does not touch it: it answers an `error` result with `error.class`
  `session_mismatch`. This holds for `container.start` and `container.stop` too (§6.2). So a late
  op of a finished session never reaches the next session's container.
- A session op that finds no session container answers `no_session_container` (`status`
  answers `missing` instead, §6.3).

The platform sends a session's ops only while the session holds the machine; once it has
released it, the platform answers them itself, as `no_session_container`, and enqueues nothing.
The runner's check is the safety net for an op enqueued just before the release.

**The platform's side of a deadline.** The platform stops waiting for an op at its `deadline_at`
and marks it `expired`, as if the runner had answered `expired`. An op that nobody waits for any
more, still without a result 10 seconds past its `deadline_at`, `pending` or `delivered`, is
marked `expired` by the platform's sweep: `delivered` does not prove the runner received it
(§5.4). A result that arrives later changes nothing (§5.5, the first result wins). Finished ops
are kept 7 days. `sequence` comes from a per-machine counter, so it keeps growing after a prune.

The op names of protocol 1 (DESIGN.md §6.4): `exec`, `write_file`, `read_file`, `batch`, `status`,
`logs`, `session.start`, `session.stop`, `container.start`, `container.stop`, `host.start`,
`host.stop`, `env.scrub` and `env.reset`. `host.start` and `host.stop` are the ops of a host-mode
machine (§6.6), a minor addition that a platform of protocol 1 may send to a runner that has them,
and that an older runner answers `unsupported_op`. There is no op that only pulls an image: `container.start` pulls it (§6.1).

**Payload and result schemas.** The gateway carries the payload as an opaque object. Each op's
payload and result, with its fixtures, are specified below: the agent image (§6.1), the agent
container (§6.2), the session ops (§6.3) and scrub and reset (§6.4). The platform enqueues
them from `ContainerRuntime::RunnerRuntime`, one op per runtime call of the session's strategy. `session.start` and `session.stop` are reserved and have no schema:
a runner answers them `unsupported_op` (below).

**Who runs them.** On a machine that is not in host mode (§6.6), the runner runs every op of this section itself. It runs the
session ops through the Docker Engine API against the environment's session container (exec,
the archive API for files, inspect for the status), as the platform's development runtime
does. Nothing of the runner runs inside the agent container. A machine installed for the `host`
execution mode runs the session ops on the machine itself, as the agent user (§6.6).

**Rules every op follows.**

- **Unknown payload fields are ignored**, so a newer platform can add optional fields (§7). A
  payload field of the wrong type, or a value outside its rule, is an `error` result with
  `error.class` `invalid_payload`, and nothing is run.
- **A failure of the Docker daemon** that the op's own classes do not cover is `docker_error`,
  with the daemon's message.
- **The output cap is 1 MiB** (1 048 576 bytes): the most an op returns inline, in its result, of
  one output stream or one file. It is a constant of protocol 1, since the runner reads no platform
  settings. An output or a file over it comes back through an upload to a signed URL that the op's
  payload carries (§6.5); without one, the stream is cut and the file refused, as below.
- **A result over the body cap is `result_too_large`.** Before it journals and posts a result,
  the runner encodes it once. If the encoded result is over the gateway's 2 MiB body cap (§2) less
  a 16 KiB margin, the runner posts an `error` result with `error.class` `result_too_large`
  instead, and nothing else: the gateway would refuse the larger body with `413`, which is not
  resent (§3), and the op would never be answered. The message names the op and the encoded size,
  and for a `batch` how many steps it has and how many ran. The op did run: a `batch` of
  `write_file`s, for example, wrote its files. It happens to an `exec` near the output cap on both
  streams, a `batch` of large steps, or output that JSON escapes heavily (`<`, `>`, `&` and control
  bytes such as the `ESC` of a terminal's colours take 6 bytes each).
- **`error.class` is the contract**; `error.message` is for people and may change.

**An op this runner does not implement.** The platform can be newer than the runner. A runner
that receives an op name it does not implement does not run it, and answers an `error` result
with `error.class` `unsupported_op` and a message that names the op and the runner's version.

**An op interrupted by a restart.** Ops run at most once. A runner that stopped while an op ran
does not run it again when it is redelivered: it answers an `error` result with `error.class`
`interrupted`. This holds for the session ops too. The session container belongs to the Docker
daemon, not to the runner, so a runner restart does not stop it: a command an `exec` started
keeps running in the container, and the restarted runner finds the container again by its
labels.

### 6.1 The agent image

The agent image is pulled by `container.start` (§6.2), as a Kubernetes pod pulls its image: the
platform never sends an op that only pulls, and its own pull phase does nothing on a runner.

An `image` in a payload is an image reference as the platform was given it, by tag or by digest,
e.g. `ghcr.io/aixlehq/flow-agent-claude-code:latest` or
`ghcr.io/aixlehq/flow-agent-claude-code@sha256:…`. A reference with neither is read as `:latest`,
as `docker pull` reads it. A value that is not a reference is `invalid_payload`.

`container.start` always pulls the reference through the Docker Engine API before it creates the
container, because Docker's create API does not pull. A tag that moved is followed, and the
daemon downloads only the layers it lacks. There is no pull policy, and no digest is returned:
the platform never contacts a registry.

The runner pulls with the Docker credentials of the user it runs as, resolved as the Docker CLI
resolves them for `docker pull`: from that user's Docker configuration (`$DOCKER_CONFIG`, or
`~/.docker/config.json`), credential helpers included, for the image's registry. Docker Hub's
credentials are looked up under `https://index.docker.io/v1/`, where `docker login` stores them,
for a reference on `docker.io` or `index.docker.io`. An operator who
runs agent images from a private registry runs `docker login`, or configures a credential helper,
as that user. With no credentials for the registry, the pull is anonymous. A pull that fails is the `container.start` outcome
`image_pull_failed`, even with an older copy of the image on the daemon, and its message carries
the registry's or the daemon's own words, e.g. `manifest unknown` or `pull access denied`.

### 6.2 The agent container: `container.start` and `container.stop`

Host-runner ops (`manual`). An environment has at most one session container at a time.

**Names, labels and volumes.** For an environment of key `<key>`:

| What | Name | Label |
| --- | --- | --- |
| The session container | `aixle-<key>-<session_id>`, with the envelope's `session_id` | `aixle.com/environment=<key>` and `aixle.com/session=<session_id>`; with `network: host` also `aixle.com/proxy-port=<proxy_port>` |
| The session's proxy sidecar (§5.8) | `aixle-<key>-<session_id>-proxy` | `aixle.com/environment=<key>`, `aixle.com/session=<session_id>` and `aixle.com/role=proxy` |
| The workspace volume | `aixle-ws-<key>` | `aixle.com/environment=<key>` |
| A cache volume | `aixle-cache-<key>-<name>` | `aixle.com/environment=<key>` |

#### `container.start`

Pulls the agent image (§6.1), then creates and starts the session's agent container from it,
named and labelled with the envelope's `session_id`. The pull, the volumes, the create and the
start run until the op's `deadline_at` at most: past it nobody waits for the result, so the op
creates nothing more, removes a container whose create the deadline cut off, and answers
`container_start_failed`, and the runner moves on to the next op. The container runs the image's own entrypoint and
command, unchanged, as a hosted pod does. The
runner puts nothing of its own into it: no binary, no socket, no token and nothing of its state
directory.

**The proxy sidecar** (§5.8). Unless `network` is `host`, the op creates and starts the session's
proxy sidecar after the volumes and before the agent container, from the same image: its
entrypoint is the host runner's own binary, bind-mounted read-only, in proxy mode on
`127.0.0.1:<proxy_port>`, and the session's relay socket directory is bind-mounted read-only beside it. It
runs as `65534:65534` with every capability dropped, `no-new-privileges`, a read-only root
filesystem, the restart policy `no`, no environment of the session's and the `network` of the
payload. The agent container is then created in its network namespace
(`NetworkMode: container:<sidecar>`), so the proxy outlives the agent's last call. With
`network: host` there is no sidecar: the host runner listens on `127.0.0.1:<proxy_port>` of the
machine. A sidecar that exits during the session takes the agent's network with it: the host
runner stops the agent container, which then reports `terminated` (§6.3), and logs the sidecar's
exit code and the tail of its log. It stops the agent first and reads the log after, under a
deadline of its own, so a log that can't be read never keeps the agent running.

Payload:

| Field | Type | Rule |
| --- | --- | --- |
| `image` | string | Required. The agent image's reference (§6.1), which the op always pulls before it creates the container. |
| `env` | object | Optional, string to string. The container's environment variables, on top of the image's. A name must not be empty or contain `=`. |
| `workspace_volume` | boolean | Optional, default `true`: the workspace volume is mounted at `/workspace`. `false` mounts nothing there. |
| `mounts` | array | Optional, default `[]`. Each entry is one of the two below. |
| `network` | string | Optional: `bridge` (the default) or `host`. |
| `proxy_port` | integer | Required, from `1024` to `65535`: the session's port of the callback proxy on `127.0.0.1` (§5.8). The sidecar listens on it in the session's network namespace, or with `network: host` the host runner on the machine. |
| `tunnel` | object | Optional: `{"ports": {"tty": <integer>, "view": <integer>, "fs": <integer>, "upload": <integer>, "ide": <integer>}}`, the five ports of the session's interactive surfaces, each from `1024` to `65535`, which the tunnel (§5.11) reaches and serves for this session alone. On the bridge network they are the image's own ports (`7681`, `7682`, `4040`, `4041`, `8443`). With `network: host` they are five consecutive ports of the machine, `base + (session id mod 1000) × 8 + 0…4` (`base` is `30000` by default, a deployment setting), and `env` carries the image's port variables set from them (`TTYD_PORT`, `VIEW_PORT`, `WATCHER_PORT`, `UPLOAD_PORT`, `VSCODE_PORT`), but only once the platform has turned the tunnel on for the machine (the check-in's `config.tunnel`, §5.11). A runner that does not know the field ignores it. |
| `pid` | string | Optional: `private` (the default) or `host`. |
| `resources` | object | Optional: `{"cpus": <number>, "memory_bytes": <integer>, "pids_limit": <integer>}`, each optional and not negative. An absent or `0` field sets no limit. `memory_bytes` also caps swap. |
| `privilege_escalation` | boolean | Optional, default `false`. `false` starts the container with `no-new-privileges`, as the hosted pod is started for a runtime that needs no `sudo`. |

A field marked "Optional" may be absent, and an absent field keeps its default. An explicit JSON `null`
in `env`, `workspace_volume`, `mounts`, `network`, `pid`, `resources`, `privilege_escalation` or
`tunnel`, in `name`, `source` or `writable` of a `mounts` entry, or in a field of `resources`, is
`invalid_payload`, and nothing is created, as in `host.start` (§6.6).

A `mounts` entry:

| `type` | Fields | Mounted as |
| --- | --- | --- |
| `cache` | `name`: letters, digits, `_`, `.` and `-`, starting with a letter or digit; `target` | The cache volume `aixle-cache-<key>-<name>` at `target`, writable. |
| `bind` | `source`: an absolute, clean path of the machine; `target`; `writable`, a boolean, default `false` | `source` at `target`, read-only unless `writable` is `true`. |

A `target` is an absolute, clean path other than `/`. A `bind` whose `source`, symlinks
resolved, is the runner's state directory, is inside it or contains it, is refused with
`forbidden_mount`: the state directory holds the environment's credentials. A source the runner
cannot resolve is refused the same way.

A runner installed as the service runs with systemd's `PrivateTmp=true`, so it sees a private
`/tmp` and `/var/tmp`, not the machine's. A `bind` whose `source` is under the machine's `/tmp`
or `/var/tmp` does not resolve there and is refused with `forbidden_mount`. This is a known
limitation: a bind source must be outside those directories when the runner runs as the
service.

The container is also created with the restart policy `no` (an agent cannot resume mid-turn, so
a container that stops stays stopped and keeps its exit code), the `NET_RAW` capability dropped,
and no published ports. The runner creates the workspace and cache volumes with the
environment's label before it creates the container. Creating a volume that already exists
returns it unchanged, so a volume with one of these names that does not carry
`aixle.com/environment=<key>` is not the environment's: `container.start` refuses with
`volume_not_owned`, naming it, and neither mounts nor changes it.

Results:

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| The container runs | `ok` | `{"container_id": <string>, "name": <string>}` | |
| The environment has another session's container | `error` | | `session_mismatch`; the message names it and both sessions, and nothing is started |
| The environment already has a container: this session's own, or one left over that names no session | `error` | | `container_exists`; the message names it. Run `container.stop` or `env.scrub` first. |
| The pull failed, even with an older copy of the image on the daemon | `error` | | `image_pull_failed`; the message carries the registry's or the daemon's own words (§6.1). Nothing is created. |
| A bind would expose the state directory | `error` | | `forbidden_mount` |
| A workspace or cache volume with the environment's name exists without its label | `error` | | `volume_not_owned`; the message names the volume. No container is created. |
| The daemon refused to mount the host runner's binary or socket into the sidecar because it does not see this machine's files ("bind source path does not exist"): a remote `DOCKER_HOST`, or a daemon that runs elsewhere | `error` | | `docker_files_not_visible`; the message names the paths and the cause. Nothing is left. |
| With `network: host`, the session's `proxy_port` is in use on the machine | `error` | | `proxy_port_in_use`. Nothing is created. |
| With `network: host` and the tunnel on, one of the session's five `tunnel.ports` is in use on the machine | `error` | | `ports_in_use`; the message names the ports. Checked before the pull, so nothing is created. |
| With the tunnel on, the five `tunnel.ports` did not all answer within 30 seconds, or the container stopped meanwhile | `error` | | `container_start_failed`; the message names the ports that did not answer. The container, the sidecar and the relay are removed (§8.12). |
| The relay or the sidecar could not be started for another reason | `error` | | `proxy_start_failed`, with the cause. Nothing is left. |
| The daemon refused to create or start the container | `error` | | `container_start_failed`, with the daemon's words. The proxy sidecar is removed with it. A container that was created but did not start is removed, under the removal's own timeout of 30 seconds, not the op's. A removal that fails or times out is logged and named in the message, and the answer stays `container_start_failed`: the session's cleanup sends `env.reset`, which removes what is left. |
| The payload is not the one above | `error` | | `invalid_payload` |

```json
{ "status": "ok", "data": { "container_id": "4f1c…", "name": "aixle-aixle-r7-1f2e3d4c-123" } }
```

**The tunnel's ports** (§8.12). With the tunnel on for this machine (the check-in's `config.tunnel`, §5.9) and `tunnel`
in the payload, the runner:

- checks the five ports with `network: host`, before it pulls or creates anything, by binding each on the machine's
  interfaces: one that cannot be bound is `ports_in_use`;
- on the bridge network, starts the sidecar with a second socket and the five ports (§8.12);
- labels the agent container `aixle.com/tunnel-ports` with the five ports, so that a restarted runner serves them again;
- waits for the five ports to answer, with the dial the tunnel's streams use, for up to 30 seconds (a hosted session waits
  for its ports the same way), and only then answers `ok`, so the platform's `ready` means the terminal can open;
- serves exactly these five ports for exactly this session from then on, until `container.stop` or `env.reset`.

With the tunnel off the field is ignored and nothing about the container changes.

#### `container.stop`

Stops the container of the envelope's session, sending SIGTERM and SIGKILL 10 seconds later, and
removes it with its anonymous volumes, then removes the session's proxy sidecar, when it has one
with the three labels of the table above, and stops the session's relay. The workspace and cache
volumes stay. The name alone is
not proof: a container named `aixle-<key>-<session_id>` that does not carry both
`aixle.com/environment=<key>` and `aixle.com/session=<session_id>` is refused with
`container_not_owned`, and is neither stopped nor removed. Without a container of this session
the op answers an `error` and touches nothing, so that the platform can tell "this session's
container is already gone" from "the machine holds another session".

Payload: `{}`.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| The container is gone | `ok` | `{"removed": <boolean>}`: `false` only when the container went away while it was being stopped | |
| The environment's session container is another session's | `error` | | `session_mismatch`; the container is not touched |
| The environment has no session container | `error` | | `no_session_container` |
| A container has the name but not both labels | `error` | | `container_not_owned`; the container is not touched |
| The daemon refused | `error` | | `docker_error` |
| The payload is not the one above | `error` | | `invalid_payload` |

Fixtures: `ops/container_start.json`, `ops/container_stop.json`.

### 6.3 The session ops

`exec`, `write_file`, `read_file`, `batch`, `status` and `logs` act on the environment's session
container, the one labelled `aixle.com/environment=<key>` and `aixle.com/session`, and only when
its `aixle.com/session` is the envelope's `session_id` (§6). Every step of a `batch` is checked
the same way.

| Outcome | `status` | `error.class` |
| --- | --- | --- |
| The envelope has no `session_id` | `error` | `session_required`; nothing is run |
| The session container is another session's | `error` | `session_mismatch`; the message names the container and both sessions, and the container is not touched. `status` answers this too, not `missing`. |

**Without a session container.** `exec`, and an `exec` in a `batch`, need the container
running. `write_file`, `read_file` and `logs` need it to exist, and work on a container that has
exited, so that the platform can collect the output of an agent that ended. Without what it
needs, an op answers an `error` result with `error.class` `no_session_container`. `status`
answers `missing` instead.

#### `exec`

Runs a command in the session container through the daemon's exec API, without a TTY.

| Field | Type | Rule |
| --- | --- | --- |
| `cmd` | array of strings | Required, not empty. The command and its arguments; no shell is added. |
| `env` | object | Optional, string to string. Added to the container's environment for this command. |
| `cwd` | string | Optional, an absolute path. Default: the image's working directory. |
| `user` | string | Optional. A user name or uid, with an optional `:group`. Default: the image's user. |
| `timeout` | integer | Optional, seconds. The command runs under coreutils `timeout` (which the agent images have): SIGTERM at `timeout` seconds, SIGKILL 5 seconds later, to its whole process group. The op's `deadline_at` bounds it too: absent or `0`, or longer than the seconds left until `deadline_at` when the command starts, the command gets those seconds instead (at least 1), the same way. After the deadline nobody waits for the result, and the runner runs one op at a time. |
| `stdin` | string | Optional. Written to the command's standard input, which is then closed. Without it the command's standard input is not attached. |
| `uploads` | object | Optional. `stdout` and `stderr` each a slot for the output over the output cap (§6.5). |

| Outcome | `status` | `exit_code` | `stdout`, `stderr` | `data` | `error.class` |
| --- | --- | --- | --- | --- | --- |
| The command ran, whatever its exit code | `ok` | Its exit code | Each up to the output cap | `{"stdout_truncated": <boolean>, "stderr_truncated": <boolean>}` | |
| The command ran past its `timeout`, or past the op's `deadline_at` when that came first, and was ended | `error` | `124` (or `137` after SIGKILL), when the daemon reported it | What it wrote, capped | as above | `exec_timeout` |
| The daemon refused the exec | `error` | | | | `exec_failed` |
| No running session container | `error` | | | | `no_session_container` |
| The payload is not the one above | `error` | | | | `invalid_payload` |

**The output cap.** Each stream keeps its first 1 MiB inline; the rest is read and dropped, so the
command never blocks on a full pipe, and `<stream>_truncated` is `true`. A UTF-8 character cut
by the cap is dropped, and bytes that are not UTF-8 arrive as U+FFFD. **With a slot** for the
stream (§6.5), a stream over the cap is kept whole, up to the slot's `max_bytes`, and uploaded:
the result has no inline text for it, and `data.uploads.<stream>` names the upload.

```json
{ "status": "ok", "exit_code": 0, "stdout": "main\n", "stderr": "", "data": { "stdout_truncated": false, "stderr_truncated": false } }
```

#### `write_file`

Writes one file into the session container through the archive API (what `docker cp` does).
Missing parent directories are created, owned by root with mode `0755` (on a host-mode machine, those under an agent home belong to the file's `uid`/`gid`); an existing file is
replaced.

| Field | Type | Rule |
| --- | --- | --- |
| `path` | string | Required. An absolute, clean path other than `/`. |
| `content` | string | Required. The file's bytes, standard base64 with padding. `""` writes an empty file. An absent or `null` `content` is `invalid_payload`, in a `batch` step too, and nothing is written. |
| `mode` | integer | Optional, default `420` (`0644`). From `0` to `4095` (`07777`). |
| `uid`, `gid` | integer | Optional, default `0`, not negative. The file's owner. |

| Outcome | `status` | `error.class` |
| --- | --- | --- |
| Written | `ok`, no `data` | |
| The daemon refused the write | `error` | `write_failed` |
| No session container | `error` | `no_session_container` |
| The payload is not the one above | `error` | `invalid_payload` |

#### `read_file`

Reads one regular file of the session container through the archive API. A symlink is followed
once, to the target the daemon resolves.

Payload: `{"path": <an absolute, clean path other than />, "uploads": {"content": <a slot, optional>}}`.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| Read | `ok` | `{"content": <base64>, "size": <integer>}`: the file's bytes and their number | |
| The file is over the output cap, and the payload has a slot for `content` that takes it (§6.5) | `ok` | `{"size": <integer>, "uploads": {"content": {"id": <string>, "size": <integer>}}}`: no inline `content` | |
| The file is over the output cap, and the payload has no slot, or its slot takes less than the file, or the upload failed | `error` | | `file_too_large`. Nothing of it is returned; the message says which. |
| No such file | `error` | | `file_not_found` |
| A directory or another non-regular file | `error` | | `not_a_file` |
| No session container | `error` | | `no_session_container` |
| The payload is not the one above | `error` | | `invalid_payload` |

#### `batch`

An ordered list of `exec`, `write_file` and `read_file` ops, run one after another until the
first that fails. A step fails when its result is an `error`, or when it is an `exec` whose
exit code is not `0`.

Payload: `{"ops": [{"op": <"exec" | "write_file" | "read_file">, "payload": <that op's payload>}, …]}`,
at least one. Every step is checked before the first runs: an empty list, another op name (a
nested `batch` included) or an invalid step payload is `invalid_payload`, and nothing runs.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| Every step succeeded | `ok` | `{"results": [<result>, …]}`: each step's result, in the shape of §5.5, in order | |
| A step failed | `error` | `{"results": […]}`, ending with the failed step's result | `batch_step_failed`; the message names the step's index and op, and how many did not run |

#### `status`

The session container's state, read from the daemon's inspect. Payload: `{}`.

| `data.state` | When | Other `data` |
| --- | --- | --- |
| `running` | The container runs (a paused one counts: it has not exited) | `container_id`, `name` |
| `starting` | Created and not started yet, or restarting | `container_id`, `name` |
| `terminated` | Exited, dead, or being removed | `container_id`, `name`, `exit_code` (integer), `oom_killed` (boolean) |
| `missing` | The environment has no session container | none |

Each is an `ok` result. A daemon that cannot be asked is `docker_error`.

#### `logs`

The tail of the terminal-output file, `/tmp/terminal_output.log`, which the agent image's
entrypoint writes from the agent's tmux pane (DESIGN.md §6.5).

Payload: `{"bytes": <integer>}`, optional: how much of the end of the file to return, from `1`
to the output cap. Absent or `0` means the output cap.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| Read | `ok` | `{"tail": <string>, "size": <integer>, "truncated": <boolean>}`: the last `bytes` of the file as text, the file's size, and whether the tail is shorter than the file. Before the agent has written anything the file does not exist, and `tail` is `""` with `size` `0`. | |
| No session container | `error` | | `no_session_container` |
| The payload is not the one above | `error` | | `invalid_payload` |

A UTF-8 character cut at the start of the tail is dropped, and bytes that are not UTF-8 arrive
as U+FFFD.

Fixtures: `ops/exec.json`, `ops/write_and_read_file.json`, `ops/batch.json`,
`ops/status_and_logs.json`, `ops/no_session_container.json`, `ops/reserved_session_ops.json`.

### 6.4 `env.scrub` and `env.reset`

Host-runner ops (`manual`), the scrub and the reset of DESIGN.md §7.2. Who decides between
them, and when, is the platform's.

**Scope by ownership, never by enumeration.** Both act only on what the runner created for the
environment: containers labelled `aixle.com/environment=<key>`, and the volumes `aixle-ws-<key>`
and `aixle-cache-<key>-*` that also carry that label. Nothing of another environment is touched,
even one whose key starts with this one's. Neither op walks a host-path mount: what an agent
wrote through a writable bind mount is outside the guarantee.

#### `env.scrub`

1. Removes every container of the environment with `docker rm -f` and its anonymous volumes, the
   proxy sidecars included, and stops every relay of the environment (§5.8).
2. Checks by label that none is left.
3. If the workspace volume exists, empties `/workspace/outputs` on it: a short-lived container
   of the agent image, labelled with the environment and `aixle.com/role=scrub`, running as root
   with no network and only the workspace volume mounted, deletes everything inside the
   directory and is removed. A `/workspace/outputs` that is a symlink is not followed.
4. Checks by label again that no container is left.

Repository checkouts, the cache volumes and the pulled images stay. A workspace volume that does
not carry `aixle.com/environment=<key>` is not the environment's: step 3 does not mount it, nothing
is emptied, and the scrub answers `scrub_failed` naming it.

Payload: `{"image": <string>}`, a reference as in §6.1: the agent image the container of step 3
runs. The daemon must have it: the session's `container.start` pulled it.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| Scrubbed | `ok` | `{"removed_containers": [<name>, …], "outputs_emptied": <boolean>}`: the containers removed, sorted, and whether a workspace volume was there to empty | |
| A container could not be removed, one is left, the outputs could not be emptied, or the workspace volume is not the environment's | `error` | | `scrub_failed` |
| The payload is not the one above | `error` | | `invalid_payload` |

#### `env.reset`

The scrub's steps 1 and 2, then the removal of the workspace volume and every cache volume of
the environment, and a check that none of them is left. There are no outputs to empty, since
the volume goes. Pulled images stay.

Before it removes a volume, the reset looks for volumes named like the environment's that are not
its own: `aixle-ws-<key>`, or `aixle-cache-<key>-*`, without `aixle.com/environment=<key>`. A cache
volume whose label is another key `<other>` and whose name starts with `aixle-cache-<other>-`
belongs to that environment and is not counted. If there is one, no volume is removed, and the
reset answers `reset_failed` naming it.

Payload: `{}`.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| Reset | `ok` | `{"removed_containers": [<name>, …], "removed_volumes": [<name>, …]}`, each sorted | |
| A container or a volume could not be removed, for example a volume another container uses, one is left, or a volume named like the environment's is not its own | `error` | | `reset_failed` |

Fixtures: `ops/env_scrub_and_reset.json`.

### 6.5 Output and files over the output cap: uploads to a signed URL

An `exec` and a `read_file` are the ops whose result can be larger than the output cap (§6).
The platform offers each of them **a signed URL per output** in the payload, so that what is
over the cap comes back whole without passing through the gateway.

```json
{
  "cmd": ["cat", "/tmp/terminal_output.log"],
  "uploads": {
    "stdout": { "id": "9f2c…", "url": "https://bucket.s3.amazonaws.com/cache/9f2c…?X-Amz-…", "max_bytes": 33554432 },
    "stderr": { "id": "41ab…", "url": "https://bucket.s3.amazonaws.com/cache/41ab…?X-Amz-…", "max_bytes": 33554432 }
  }
}
```

| Op | Slots (`uploads` keys) |
| --- | --- |
| `exec` | `stdout`, `stderr` |
| `read_file` | `content` |

A `batch` step carries its own `uploads` as its op does. A slot is `{id, url, max_bytes}`: `id` an
opaque string that names the upload in the result, `url` the signed URL, `max_bytes` the largest
object it takes. A payload whose `uploads` is not an object of such slots, or whose slot lacks an
`id` or a `url`, is `invalid_payload`. A key the op has no output for is ignored, as is a slot
whose `max_bytes` is not above the output cap: what the cap holds is returned inline.

**Who issues the URL, and when.** The platform does, when it enqueues the op: every `exec` and
`read_file` it sends carries its slots. Signing is local, so a slot that is not used costs nothing.
The URL is a capability: it carries its own signature, so **the runner sends no `Authorization`
header and no other header of the protocol to it**, and it does not follow a redirect.

**What the URL is.** A presigned `PUT` URL of the bucket. The runner `PUT`s the bytes to `url`, as
they are, with the exact `Content-Length`, and a `2xx` answer is the upload. The platform reads the
object from its storage, never through the URL.

**Known limitation: uploads need a storage that presigns (S3).** With a storage that cannot sign
its own uploads (the filesystem storage of a development platform), the platform issues no slots:
the payload has no `uploads`, and output over 1 MiB comes back as it did before uploads: an `exec`
answers the first 1 MiB of a stream, marked truncated, and a `read_file` of a larger file answers
`file_too_large`. The platform's cleanup says so in its `log-collection-report.txt`.

**Its lifetime.** Until the op's `deadline_at` plus 5 minutes (and at least a minute). The extra
minutes are only a margin for a clock that differs: there is one deadline. The runner never uploads
past the op's `deadline_at`, and the platform stops waiting for the op there (§6). So an op that
carries slots gets, with its `deadline_at`, a budget that fits an upload of the largest size (the
platform adds it to the time the op needs itself), and an upload that cannot finish before the
deadline falls back as in "When the upload fails".

**The largest upload** is the slot's `max_bytes`, the platform's `Settings.runners.upload_limit`
(32 MiB), and `config.upload_max_bytes` of the check-in tells it (§5.9). A presigned `PUT` cannot
carry a size limit of its own, so the limit is kept by both sides: the runner uploads no more, and
the platform refuses an object over it when it reads it. A stream of an `exec` over it is cut there
and `<stream>_truncated` is `true`; a file over it is `file_too_large`.

**How the result names the upload.** `data.uploads.<name>` is `{"id": <the slot's id>, "size":
<bytes uploaded>}`. The platform accepts it only when the `id` is the one it issued for that
output and the object really has that many bytes; anything else counts as no output, and the
platform reports why (it never takes a part of an upload). For an `exec`, a stream that is uploaded
has no inline `stdout` or `stderr`; the other stream is inline as before. For a `read_file`, the
result has `size` and no `content`.

```json
{ "status": "ok", "exit_code": 0, "stderr": "",
  "data": { "stdout_truncated": false, "stderr_truncated": false,
            "uploads": { "stdout": { "id": "9f2c…", "size": 3145728 } } } }
```

**When the upload fails.** The runner sends it again after 0.5 s and after 2 s when it failed on
the network or with a `5xx`; a `4xx` (an expired or refused signature) is not retried. If it
still fails, the op still has its one result: an `exec` answers the first 1 MiB of the stream
inline as it does without a slot, marks the stream truncated and says why in
`data.upload_errors.<name>`; a `read_file` answers `file_too_large`, with the cause in its message.

**An upload no result claims.** The platform removes the object of every upload a result names,
once it has read it, and every slot of an op that ended without a usable result (it expired, or
failed with no result). What that cannot reach stays in the storage's `cache/` prefix: an upload
that landed after the platform stopped waiting, or one whose result was never posted. Nothing
refers to it and its key cannot be guessed. It is removed by an expiry rule on the `cache/`
prefix of the bucket, the one an abandoned browser upload needs too: the platform deletes no
object it did not read, and it adds no sweep of its own (DESIGN.md §6.4).

**On the machine.** The runner keeps the output it uploads in a temporary file, which it removes
when the op ends, and no longer than the op runs. A file of the session container is copied out
through the archive API into one before it is sent.

Fixtures: `ops/exec_upload.json`, `ops/exec_upload_failed.json`, `ops/read_file_upload.json`.

### 6.6 A host-mode machine

A machine installed for the `host` execution mode (`aixle-runner service install --host-sessions`;
runner-host-mode.md §3.7) has no session container for the agent's shell: the agent is a process of
the machine, as the user `aixle-agent` (uid 1001). The runner chooses its backend at start, from the
mode its install persisted, and the platform sees the same ops with the same payloads, results and
error classes as §6.3 and §6.4, except where this section says otherwise. `batch`, the caps of §6.3,
the uploads of §6.5, `session_required`, `session_mismatch`, `no_session_container`, `interrupted`
and `result_too_large` hold for both backends, and one set of cases runs against both.

**The session's container.** What §6.3 calls the session container is, on a host-mode machine, the
**support container**: the container labelled `aixle.com/environment=<key>`,
`aixle.com/session=<session_id>` and `aixle.com/role=host-support` (`host.start`, row 20e of
DESIGN.md §15, creates it). The runner finds it by label, as it finds a session container, and an op
whose `session_id` is not its label's is refused with `session_mismatch`. `exec` needs it running;
the file ops and `logs` need it to exist.

**The session ops on the machine.**

| Op | On the machine |
| --- | --- |
| `exec` | The command runs as `aixle-agent`, with its groups (`docker` among them), no TTY, in its own process group. Its environment is the defaults of the user (`PATH`, `HOME`, `USER`, `LOGNAME`), then the session's environment file (`/var/lib/aixle-runner/host/<key>/env`, root-only), then the payload's `env`. Nothing of the runner's own environment reaches it. `cwd` defaults to `/workspace`. `timeout`, the op's `deadline_at`, `stdin` and the output cap work as in §6.3: the command runs under coreutils `timeout`, and an exit by a signal is reported as `128 + signal` |
| `write_file` | The file is written beside its target and renamed into place, so a symlink at the target is replaced and never written through. Missing parents are created, owned by root with mode `0755`, as in §6.3 |
| `read_file` | One regular file of the machine; a symlink is followed once |
| `status` | `missing` without a support container; `starting` for a container that is created or restarting, or whose tmux has no `agent` session yet; `terminated` for a container that has exited, or whose pane is dead (`remain-on-exit` keeps the pane of a CLI that ended), with the `exit_code` of the container or the pane's `pane_dead_status`; otherwise `running`. `data` carries `container_id` and `name` |
| `logs` | The tail of `/tmp/terminal_output.log` on the machine, which the support container writes through its mount of the machine |

**The uid map.** An op names an owner in the numbering of a session container, where the agent is
uid and gid `1001` and root is `0`. The machine maps exactly those two: `exec`'s `user` (a name or
uid with an optional `:group`) is `""`, `aixle-agent` or `1001` for the agent and `root` or `0` for
root; `write_file`'s `uid` and `gid` are `0` or `1001`. Anything else is refused before it runs,
with `error.class` `forbidden_owner`: the machine has users the platform knows nothing about.

#### `host.start`

Starts the envelope's session on the machine, in the order of runner-host-mode.md §3.5, and answers
once the agent's pane has its command. A host-mode machine answers `container.start` and
`container.stop` with `unsupported_op`; a container-mode machine answers `host.start` so.

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `image` | string | yes | The agent image: the support container's, and the source of the kit. Pulled as `container.start` pulls it (§6.1) |
| `cli_version` | string | no | The registry's pin of the runtime's CLI. When the image's `/etc/aixle-cli-version` does not contain it, the runner logs it and starts with the image's; `data.image_cli_version` carries what the image reports |
| `env` | object | no | The session's environment, as `container.start`'s. It goes into the session's environment file and into the support container. `TTYD_CMD`, the CLI's command, goes to neither: the runner sends it into the pane at the end |
| `home` | string | yes | The runtime's `HOME` (`/home/claude`, …). Created owned by `aixle-agent` when it is absent, and recorded for the scrub |
| `mitm_port` | integer | yes | The support container's `mitmdump` port on `127.0.0.1` |
| `proxy_port` | integer | yes | The runner's callback-proxy listener on `127.0.0.1` (§5.8) |
| `tunnel` | object | yes | `{"ports": {"tty", "view", "fs", "upload", "ide"}}` as `container.start`'s (§6.2). The seven ports are distinct, from 1024 to 65535 |
| `agent_sudo` | boolean | no | On: `/etc/sudoers.d/90-aixle-agent` (`aixle-agent ALL=(ALL) NOPASSWD: ALL`, mode `0440`, checked with `visudo -cf` before it is renamed into place). Off: the file is removed |

A field marked "no" may be absent, and an absent field keeps its default. An explicit JSON `null` in
`env`, `cli_version` or `agent_sudo` is `invalid_payload`, and nothing is run.

The steps:

1. Nothing is made when the environment has a support container (`container_exists`, or
   `session_mismatch` when it is another session's), the machine has no `aixle-agent` or no
   `/workspace` (`host_not_ready`), a port of the tunnel or `mitm_port` cannot be bound on
   `127.0.0.1` (`ports_in_use`), `home` is another user's (`home_taken`), or `agent_sudo` is on and
   the machine has no `sudo` (`agent_sudo_unavailable`).
2. The image is pulled. A one-shot container of it, labelled `aixle.com/role=host-kit`, with the
   machine's root at `/host`, places the kit at `/opt/aixle/kits/<image digest, 12 hex digits>` when
   that digest has none (the image's `/opt/aixle/kit.manifest` lists the paths; a kit is built under
   a temporary name and renamed), and prints the MITM variables of `mitm-env.sh` with the machine's
   paths. A failure is `kit_failed`. The session's environment file is written: `env`, the MITM
   variables, `HOME`, `PATH` (the kit's `host-bin`, the kit's CLI directories, then the system's),
   `COMPOSE_PROJECT_NAME=aixle-s<session_id>` and `AIXLE_SUPPORT_CONTAINER`. The MITM log
   `/var/log/mitm/http.log` is created, root's, group `aixle-agent`, mode `0664`.
3. The proxy listener is opened (`proxy_port_in_use`, `proxy_start_failed`), then the support
   container `aixle-<key>-<session_id>-support` is created and started: the image as root, the
   machine's network and pid namespaces, Docker's default capabilities and seccomp profile plus
   `SYS_ADMIN` and `SYS_PTRACE`, the machine's `/` at `/host`, the session's CA directory at
   `/root/.mitmproxy`, and the machine's `/var/log/mitm` and `/workspace` at the same paths. It runs
   the image's `/opt/aixle/host-support.sh` under `tini` as a subreaper (`TINI_SUBREAPER`, since it is
   not pid 1 in the machine's pid namespace), with every service on `127.0.0.1`. It carries the labels
   of §6.6 and `aixle.com/proxy-port` and `aixle.com/tunnel-ports`, so a restarted runner serves the
   session again.
4. The runner waits for the script's `Container ready.` line and for `mitmproxy-ca-cert.pem` in the
   CA directory (`support_container_unusable` when the container exits or never prints the line,
   `mitm_not_ready` when the certificate never comes), waits for mitmdump's port to accept a
   connection on `127.0.0.1` (`mitm_not_ready` when it never does), checks that the container can enter pid 1's
   namespaces (`support_container_unusable`), and installs trust in the agent's own stores only:
   `<home>/.mitmproxy/mitmproxy-ca-cert.pem` and `<home>/.mitmproxy/combined-ca-bundle.pem` (the
   machine's bundle and the CA), and the NSS store when the machine has `certutil`. The machine's
   own trust store is never changed. With the tunnel on, the five ports are waited for and served.
5. `TTYD_CMD`, when it is set and is not `bash`, is sent into the pane with `tmux send-keys`.

A failure after step 3 removes the support container and closes the listener. The files stay for
the scrub. The op runs until its `deadline_at` at most; past it, nothing is left running and the
answer is `container_start_failed`.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| Started | `ok` | `{"container_id", "name", "kit", "image_cli_version"?}` | |
| Refused or failed | `error` | | the classes above, `image_pull_failed`, `container_start_failed`, `docker_error`, `invalid_payload` |

#### `host.stop`

Stops the support container of the envelope's session, SIGTERM and SIGKILL 10 seconds later, and
removes it with its anonymous volumes. The agent's files stay: the platform reads the session's
outputs with `read_file` before the scrub. The session's environment file (its secrets) is removed
first, once the support container is found to be the session's. The session's tunnel streams end
and its proxy listener is closed. Payload: `{}`.

| Outcome | `status` | `data` | `error.class` |
| --- | --- | --- | --- |
| The container is gone | `ok` | `{"removed": <boolean>}`: `false` only when it went away while it was being stopped | |
| The environment's support container is another session's | `error` | | `session_mismatch`; the container is not touched |
| The environment has no support container | `error` | | `no_session_container` |
| The daemon refused, or the environment file could not be removed (the op can be retried) | `error` | | `docker_error` |
| The payload is not an object | `error` | | `invalid_payload` |

#### `env.scrub` and `env.reset`

The same ops as §6.4, by ownership and never by enumeration, with the payload's `image` accepted and
not used. The runner acts on its own uid, its labels and the paths below:

| | `env.scrub` | `env.reset` |
| --- | --- | --- |
| The environment's containers (the support container) | Stopped and removed with `docker rm -f -v` | the same |
| The agent's processes | Every process of uid 1001 ended with SIGKILL, until none is left | the same |
| The Docker objects of the session | Containers, networks and volumes that carry `aixle.com/environment=<key>`, an `aixle.com/session` label, or the compose project `aixle-s<digits>` that a host session's `docker compose` uses. Containers go with `docker rm -f -v`, so the anonymous volumes of an image's `VOLUME` go too. Images stay. **An object made by a bare `docker run`, or under another project name, carries none of these labels and survives** | the same |
| The agent's homes (each `HOME` the runner has seen) | Emptied, the skeleton (`/etc/skel`) restored, owned by the agent | the same |
| `/tmp`, `/dev/shm/tmux` | The files and empty directories owned by uid 1001, on the same filesystem, removed | the same |
| `/tmp/terminal_output.log`, `/var/log/mitm` | Removed, emptied | the same |
| `/workspace/outputs`, `/workspace/.aixle` | Emptied (a link there is removed, not followed) | Everything under `/workspace` removed; the directory stays |
| `/workspace` checkouts | **Kept** | **Wiped** |
| The session directory (the environment file, the CA) | Removed | Removed |

The result's `data` carries `removed_containers`, `removed_networks`, `removed_volumes` (each sorted),
`killed_processes` (how many it ended), and for a scrub `outputs_emptied`. A step that fails, or
a process or the support container that is left, is `scrub_failed` (`reset_failed` for a reset).
**Changes made through `sudo`, and anything outside the rows above, are not cleaned**: only a fresh
machine guarantees that.

Fixtures: `ops/host_start.json`, `ops/host_stop.json`, `ops/host_scrub_and_reset.json`.

## 7. Versioning

- The protocol version is an integer, sent in `X-Aixle-Runner-Protocol`. The gateway accepts `1`
  only; `1.0` is not `1`.
- A breaking change bumps the integer, and adds `fixtures/v2/`. Adding an endpoint, an op or an
  optional field is not a breaking change, so a runner ignores response fields it does not know.
- **The skew policy** (DESIGN.md §14.4). The platform supports the protocol versions its pins
  list in `protocol_supported`, which is the current and the previous one after the first bump,
  and runners at or above its `min_version`. A runner below the minimum is refused at
  `register` (§5.1) and at `check-in` (§5.9), which it makes when it starts, never in the middle of
  a session. A runner below `recommended_version` is offered the update while it is idle (§5.4).

## 8. The relay tunnel

The interactive tunnel carries a browser's connections to the ports of a session container through
one WebSocket per machine, which the runner opens to the platform's `runner-relay` service. The
connection is multiplexed: many streams, one binary message per frame. This section is the
frame protocol, as the Go package [`tunnel/`](tunnel/) implements it for both ends, the relay and
the runner, so that there is one implementation of it. It describes what the package does and
nothing it does not.

§8.1 to §8.10 are the frames. The ticket that authorizes the connection is §5.11, and the upgrade that
opens it, the refusals of the relay and when the runner connects are §8.11. Not built yet, and so not part
of this section: the browser's path through the relay, and the runner's dialers, which reach a session's
ports. Until they exist the runner answers every `OPEN` with `RESET refused` (§8.4). The package works
over any connection that carries messages (`tunnel.Conn`), and `tunnel.NewWSConn` adapts a
[`coder/websocket`](https://github.com/coder/websocket) connection to it.

### 8.1 Frames

```
frame = type (1 byte) | stream id (4 bytes) | payload
```

All integers are big-endian. One frame is one message. Stream id `0` is the connection. The relay
is the end that opens streams: it assigns their ids (§8.4). The runner is the end that accepts them.

| Type | Code | Stream id | Sent by | Payload | Meaning |
| --- | --- | --- | --- | --- | --- |
| `HELLO` | `0x01` | 0 | both, once, the relay first | JSON object | Version and limits (§8.3) |
| `OPEN` | `0x02` | ≥ 1 | relay | JSON `{"session_id":123,"port":7681}` | Open a stream: dial `port` of the session |
| `OPEN_OK` | `0x03` | ≥ 1 | runner | none | The dial succeeded; `DATA` may flow both ways |
| `DATA` | `0x04` | ≥ 1 | both | 1 to `max_frame` bytes | Stream bytes |
| `WINDOW` | `0x05` | ≥ 1 | both | `u32`, bytes | The sender of this frame may receive that many more `DATA` bytes |
| `CLOSE` | `0x06` | ≥ 1 | both | none | Half-close: this end will send no more `DATA` |
| `RESET` | `0x07` | ≥ 1 | both | `u8` code, then optional UTF-8 text | Abort the stream in both directions at once |
| `PING` | `0x08` | 0 | both | 8 bytes | Heartbeat |
| `PONG` | `0x09` | 0 | both | the same 8 bytes | Heartbeat answer |
| `GOAWAY` | `0x0A` | 0 | relay | none | No new streams; finish the open ones and reconnect |

### 8.2 Encoding and refusals

- `HELLO` and `OPEN` payloads are JSON objects. The encoder writes the keys in the order of §8.1 and §8.3,
  with no whitespace, so that a fixture is byte-exact. The decoder accepts any key order and ignores unknown keys.
- `WINDOW` is a `u32`. `PING` and `PONG` are 8 bytes, and the `PONG` echoes the `PING`. The relay's `PING` carries a
  counter that starts at 1; a receiver does not check the value.
- `RESET` is a code byte and then text of at most 256 bytes. A sender cuts a longer text on a character
  boundary. A receiver that gets a longer one ignores the text and keeps the code. The text is for logs only.
- A zero-length `DATA` frame is dropped. `OPEN_OK`, `CLOSE` and `GOAWAY` carry no payload.

A receiver closes the connection with `1002` (protocol error) for each of these:

- a message shorter than 5 bytes;
- an unknown frame type;
- a `HELLO`, `PING`, `PONG` or `GOAWAY` with a stream id other than 0, or a stream frame with stream id 0;
- a payload that does not fit its type (a `WINDOW` that is not 4 bytes, a `PING` or `PONG` that is not 8,
  a `RESET` without a code, a payload on `OPEN_OK`, `CLOSE` or `GOAWAY`, a `HELLO` or `OPEN` that is not a
  JSON object with its required fields);
- a `HELLO` after the handshake, an `OPEN` from the runner, an `OPEN_OK` from the relay, a `GOAWAY` from the runner;
- a frame for a stream id that was never opened;
- on the runner, an `OPEN` whose id is not above the last one it received.

A `DATA` frame over the negotiated `max_frame` closes the connection with `1009`.

### 8.3 `HELLO` and negotiation

The relay sends first, as the first message of the connection:

```json
{"v":1,"max_frame":32768,"max_streams":64,"window":262144,"ping_interval":20,"session_id":123}
```

`session_id` is the session the machine holds, or `null`. The runner answers with its own limits, each at or
below the relay's:

```json
{"v":1,"max_frame":32768,"max_streams":64,"window":262144,"runner_version":"1.4.0"}
```

Either end may add `"features"`, an array of strings after the other keys (§8.9).

- The connection uses the **minimum of each limit**. `ping_interval`, in seconds, is the relay's. A `Config.PingInterval` that is not a whole number of seconds is refused by `Handshake` before anything is sent, so both ends count the same interval.
- A first message that is not a `HELLO`, or a `v` that the receiver does not speak (`1` only), closes with `1002`.
- A value that makes the connection unusable closes with `1002`, whether it is the peer's own or the result of the
  minimum: `max_frame` under 1024 or over 65536, `window` under `max_frame`, `max_streams` of 0, `ping_interval` of 0.
  A `HELLO` without `v`, `max_frame`, `max_streams` or `window` is the same.

Defaults of both ends: `max_frame` 32768, `max_streams` 64, `window` 262144, `ping_interval` 20.

### 8.4 Streams

- **Ids.** The relay assigns them, from 1, one higher each time. An id is never reused on a connection. The
  high bit is reserved for a runner-initiated stream, which version 1 does not have.
- **Open.** The relay sends `OPEN` and waits. The runner checks the session and the port (the package hands both to the caller of `Accept`), dials, and answers
  `OPEN_OK` or `RESET` with `refused`, `dial_failed` or `timeout`. `DATA` before `OPEN_OK` is a protocol error of the
  stream (`RESET protocol`). A relay that gets no answer in 10 seconds sends `RESET timeout` and gives the stream up.
- **Half-close.** `CLOSE` ends one direction, as a TCP FIN. The other end may keep sending. `DATA` after the peer's `CLOSE`,
  and a second `CLOSE`, are protocol errors of the stream (`RESET protocol`).
- **Finished.** A stream is finished when both ends have sent `CLOSE`, or after any `RESET`. Frames for the id of a finished stream that
  arrive later were in flight, and are dropped: they are not errors.
- **Closing a stream** (`Stream.Close`) is a full close, as `net.Conn`'s is: it sends `CLOSE` and, if the peer has not sent
  `CLOSE`, `RESET cancelled`.

**Reset codes**, the first payload byte of `RESET`:

| Code | Name | Meaning |
| --- | --- | --- |
| 1 | `cancelled` | The browser went away, or the opener gave up |
| 2 | `refused` | Not this session or not one of the ports, or the stream cap |
| 3 | `dial_failed` | The runner could not connect to the port |
| 4 | `timeout` | No `OPEN_OK` in 10 seconds |
| 5 | `session_changed` | The machine's session changed |
| 6 | `revoked` | The machine or the session was revoked |
| 7 | `flow_violation` | `DATA` or `WINDOW` beyond the window (§8.6) |
| 8 | `protocol` | The stream broke §8.4 |
| 9 | `internal` | An error on the runner's side of the stream |
| 10 | `shutdown` | The end that sent it is closing |

### 8.5 Limits

| Limit | Value | When exceeded |
| --- | --- | --- |
| Frame payload | `max_frame`, 32768 by default, between 1024 and 65536 | Close `1009` |
| Streams per connection | `max_streams`, 64 by default | The relay does not send the `OPEN` (`Open` returns `ErrStreamLimit`). A runner answers an `OPEN` above its limit with `RESET refused`, and the stream never reaches `Accept` |
| Stream window | `window`, 262144 by default | `RESET flow_violation` |
| Time to `OPEN_OK` | 10 s | `RESET timeout` |
| Drain after `GOAWAY` | 30 s | The relay closes the connection |

A stream that is reset or finished frees its slot at once.

### 8.6 Flow control and fairness

Credit-based, per stream and per direction. There is no window for the connection.

- Each end starts with `window` bytes of credit for the other. A sender has at most that many `DATA` bytes
  unacknowledged on a stream, so a receiver buffers at most `window` bytes for it. `DATA` beyond the credit resets the
  stream with `flow_violation`, and the bytes are dropped.
- The receiver sends `WINDOW` with the bytes it has handed to its reader, once at least half the window is owed.
- A `WINDOW` that would make the sender's credit larger than `window` resets the stream with `flow_violation`.
- A sender with no credit waits, and the wait reaches the connection on its own side. A stalled stream stalls only itself.
- The bound for a connection is `max_streams × window` of buffered data in each direction: 16 MiB at the defaults.
- **Fairness.** Each end writes with one goroutine that takes control frames first, in the order they were queued, and then
  one `DATA` frame of at most `max_frame` bytes from the next stream in turn. A control frame therefore waits for one
  `DATA` frame at most, and a stream with data waits for one frame of every other stream with data.

### 8.7 What happens to open streams

| Event | Streams |
| --- | --- |
| The local side closes a stream | `CLOSE`, and `RESET cancelled` if the peer has not sent `CLOSE` (§8.4) |
| `RESET` from the peer | That stream ends; a reader gets the code, and bytes not read yet are dropped |
| A protocol error on the connection (§8.2) | The connection closes with `1002` or `1009`; every stream ends with `protocol` |
| The local end closes the session | Every stream ends with `shutdown` |
| The connection is lost, closed by the peer, or closed after a heartbeat timeout or the drain | Every stream ends with the connection's error; nothing resumes |

A stream's `Read` after the peer's `CLOSE` returns the buffered data and then end of file.

### 8.8 Heartbeat, `GOAWAY`, close

- The relay sends `PING` every `ping_interval`, and the runner answers `PONG`. The runner sends its own `PING` when it has heard
  nothing for more than one interval. Either end that has received no frame of any kind for three intervals closes the
  connection with `1000`. Pings are frames of this protocol, not WebSocket control frames, because intermediaries answer those.
- `GOAWAY` from the relay: no new stream is opened (a relay's `Open` returns `ErrGoAway`, a runner's `Accept` returns it once
  no `OPEN` is waiting, and an `OPEN` that still arrives is answered `RESET refused`). The open streams go on. The relay closes the
  connection with `1000` when the last stream has ended and everything queued was written, or 30 seconds after the `GOAWAY`.
- `GOAWAY` followed by a close: with no open stream the relay's `1000` close comes right behind the `GOAWAY`, so a runner can
  read both before it asks. A runner's `Accept` still returns `ErrGoAway` then, not a closed session: a `GOAWAY` that was
  received is never hidden by a `1000` close from the relay. A close without a prior `GOAWAY`, a close with another code, a
  heartbeat timeout and a local `Close` are not drains, and keep their own errors.
- Control frames that wait for the writer are capped at 4096. Past the cap a `PONG` answering a `PING`, and a `RESET refused` answering an
  `OPEN` that is over the stream cap or after `GOAWAY`, are dropped, not queued: a peer that does not read cannot grow this end's memory.
  The connection is not closed. A dropped refusal leaves the opener to its open timeout.

Close codes of the WebSocket:

| Code | Meaning |
| --- | --- |
| 1000 | Normal: a local close, a heartbeat timeout, the end of a drain |
| 1001 | Going away: the relay is shutting down, and closed what its drain left |
| 1002 | Protocol error (§8.2, §8.3) |
| 1009 | A frame over `max_frame` |
| 1013 | Try again: the relay is full |
| 4000 | `replaced`: a newer connection of the same machine |
| 4001 | `revoked`: the machine no longer holds a session, or is revoked |
| 4002 | `ticket`: the ticket was refused |

The package defines all of them; it sends `1000`, `1002` and `1009`. The others belong to the service that accepts
the connection. The relay sends `4000` and `1001` (§8.11), and `4001` in two cases: on the `machine_revoked` signal, and
when a reconcile pass finds that the platform no longer confirms the machine (a `false` from `checks`). `4002` is reserved
for a ticket the relay can only judge after the upgrade. A runner that receives any close code reconnects as §8.11 says.

### 8.9 Evolution inside version 1

Unknown JSON fields are ignored. A frame type added later is sent only when both `HELLO`s list its name in `features`; the
package keeps the names both ends list (`Limits.Features`) and defines no type that needs one. An unknown type that arrives
without that closes with `1002`. Anything that changes the meaning of an existing frame or limit is protocol version 2 (§7).

### 8.10 Fixtures

[`fixtures/v1/tunnel/`](fixtures/v1/tunnel/) holds frame sequences, byte-exact, in the text format of
[`fixtures/README.md`](fixtures/README.md) (`*.frames`, not JSON). There is a file for each frame type and one for each
scenario of this section. The package's tests run each file twice, with the package as the relay and as the runner, and fail if a
frame type or a scenario has no file.

### 8.11 The upgrade, the ticket and when the runner connects

**The upgrade.** The runner opens `GET <path>` on the gateway's host, where `<path>` is `config.tunnel.path` of its
check-in (§5.9), `/runner/v1/tunnel` by default. The ingress routes that one path to the `runner-relay` service and
every other `/runner/v1/` path to the gateway, so the runner's only destination is still the platform's host.
It is a WebSocket upgrade over HTTP/1.1, with these headers:

| Header | Value | Refused with |
| --- | --- | --- |
| `Sec-WebSocket-Protocol` | `aixle-runner-relay.v1`, the subprotocol of this protocol | `400 unsupported_protocol` |
| `X-Aixle-Runner-Protocol` | `1`, as everywhere (§1) | `400 unsupported_protocol` |
| `X-Aixle-Runner-Version` | The runner's own version, strict SemVer 2.0 (§1) | `400 invalid_runner_version` |
| `Authorization` | `Bearer <ticket>`, the ticket of §5.11, never in the URL | `401 invalid_ticket`, `403 ticket_replayed` |

**The relay checks, in this order**, and the first failure answers, in the JSON shape of §3: the protocol header and the
subprotocol, the version, then the ticket (its signature, the claims' version, and `exp` with 5 seconds of tolerance),
then that the ticket was not used before. A ticket's id is recorded for 90 seconds when it is first used, so a second use
of it is `403 ticket_replayed`, even where the first connection has ended. The relay answers `503 unavailable` (with
`Retry-After`) while it cannot record the id or is draining, and accepts no connection then.

| Status | `code` | Meaning |
| --- | --- | --- |
| 400 | `unsupported_protocol` | The protocol header is not `1`, or the subprotocol is not offered. |
| 400 | `invalid_runner_version` | `X-Aixle-Runner-Version` is missing or not a semantic version. |
| 401 | `invalid_ticket` | The ticket is missing, malformed, forged, of another version, or expired. One answer for every case, so a probe cannot tell them apart. |
| 403 | `ticket_replayed` | The ticket was used already. |
| 503 | `unavailable` | The relay cannot take connections now. |

On success the relay answers `101` with the subprotocol, and sends `HELLO` first (§8.3). Its `session_id` is the session
in the ticket's claims, never one the runner said. The connection then runs by §8.1 to §8.10.

**One connection per machine.** A second connection of the same machine replaces the first: the relay closes the older one with
code `4000` (§8.8). It does that once the newer one has completed its `HELLO`, so a connection that fails its handshake never
replaces a working one. A runner that sees `4000` is not told to stay away: it backs off like for any lost connection.

**What the runner does.**

- It connects while its machine holds a session (the check-in's `config.tunnel.mode` is `session`), and not otherwise: an idle
  machine holds no connection. It closes the connection when the session's container is gone.
- For each connection it asks for a ticket (§5.11), opens the upgrade and completes the `HELLO`. It never logs the ticket.
- **A refused ticket** (`401 invalid_ticket` or `403 ticket_replayed`) is met with a new ticket and one retry; a second
  refusal is a failure.
- **A failure** (a network error, `503`, a refusal of the ticket request that the table of §3 says to wait out, a
  connection that ended) is retried with backoff, 1 s growing to 30 s with jitter, as the long-poll's is. The backoff starts
  over once a connection has held for 30 seconds.
- **After `GOAWAY`** (§8.8) the runner reconnects at once, after up to 2 seconds of jitter, and the old connection drains
  until it closes. A `GOAWAY` is not a failure and does not grow the backoff.
- **`400 unsupported_protocol`** or `400 invalid_runner_version` from the upgrade means the relay and this runner do not
  speak the same protocol: the tunnel stays off until the runner is updated and restarted. Nothing else of the runner stops.
- The tunnel is not a liveness signal. Losing it changes nothing about the machine, its session or the grace period; a
  session with a down tunnel has no terminal, and has not failed (§5.10 is the liveness).

### 8.12 Reaching the ports: what the runner serves for an `OPEN`

The runner serves exactly the five ports of the session its own `container.start` created (§6.2), and nothing else. The
relay's `HELLO` and `OPEN` are not believed about which session the machine holds: the grant comes from the op the
platform sent.

- **An `OPEN` for another session, or for a port that is not one of the five, is `RESET refused`.** So is every `OPEN`
  while no session is granted (before `container.start` finished, after `container.stop`, after `env.reset`).
- **A port that does not answer** within 8 seconds is `RESET dial_failed`. The relay turns that into a `502` for the
  browser; ttyd's own client and the page's frame retry.
- **A grant that is taken away** (`container.stop`, `env.scrub`, `env.reset`, or a new session's `container.start`) resets
  every open stream of that session with `session_changed`, before the container goes (§8.7).
- **After a restart of the runner** the grant is read back from the agent container's `aixle.com/tunnel-ports` label, so a
  running session's terminal comes back with the runner.

**How the runner reaches the ports.** One way per kind of session network:

- **`network: host`.** The runner dials `127.0.0.1:<port>` itself. The five ports are the machine's own, chosen by the platform
  (`tunnel.ports`), and checked free before the container starts (`ports_in_use`).
- **The bridge network.** Through the session's proxy sidecar, which owns the session's network namespace. The sidecar listens on a
  second Unix socket, `dial.sock`, in a directory of the runner's state directory (`<state>/tunnel/<session>`, mode 0777 below
  the 0700 state directory) that is mounted read-write into the sidecar at `/run/aixle-dial`. The sidecar's command line
  carries `--dial-socket /run/aixle-dial/dial.sock --dial-ports <p,p,p,p,p>`, from `container.start`'s `tunnel.ports`, and
  the sidecar refuses any other port. The directory is not mounted into the agent container. For each stream the runner
  connects to the socket and the two speak one short exchange before the bytes flow:

  ```text
  runner  → sidecar   "<port>\n"
  sidecar → runner    "OK\n"             the sidecar dialed 127.0.0.1:<port>; bytes follow, both ways
                      "ERR <reason>\n"   the port is not one of the five, or it did not answer; the sidecar closes
  ```

  Each line is at most 256 bytes. This keeps rootless Docker working, where a container's address is not reachable from the
  machine, and puts no credential in the sidecar.

## 9. Not in protocol 1 yet

Each of these is designed in DESIGN.md §6 and comes with its own section and fixtures:

- The running-session summary in the heartbeat's body (DESIGN.md §6.7, §15 task 11): the heartbeat
  has no body in protocol 1, and a later release can add the field, which is not a breaking change.
- `POST /runner/v1/sessions/:id/log` and live-log chunks: not built (Alex, 2026-11-11). A runner
  session's terminal is read as a hosted one's, through `exec` and `tmux capture-pane`, which is
  one `exec` op (§6.3); the live view of a runner session comes with the interactive tunnel's browser
  path (DESIGN.md §15 task 16; the tunnel's frames are §8). The `local` log driver and the follow of the container's log are not
  built either.
- `POST /runner/v1/sessions/:id/events`: later.
- A result whose encoded body is over the gateway's 2 MiB cap is still answered
  `result_too_large` (§6): the output of an `exec` and the file of a `read_file` leave the result
  for an upload (§6.5), but a `batch` of large steps, or output that JSON escapes heavily, can
  still reach it.
- `session.start` and `session.stop`: reserved, answered `unsupported_op`.
- The bootstrap-token exchange of `check-in` on `coder` and `kubernetes`: with those types (§5.9
  is the `manual` check-in).
- `409 busy` on `DELETE /registration` while a session runs. Task 8a assigns sessions to machines
  without it: a machine unregistered during a session stops holding that session, the session's
  next ops are not enqueued and answer `no_session_container`, and the session fails as one whose
  container is gone. That session's container keeps running on the machine: nothing can stop it,
  because the runner is unregistered and its credentials are revoked, so the operator removes it
  by hand. Scrub is task 11a (#242).
- An endpoint that issues registration tokens ("Add machine"): built (task 12a, #225). `POST
  /company/settings/runners/:id/registration_token` and `POST /company/projects/:project_id/runners/:id/registration_token`
  on the web application (not the gateway; the caller is a signed-in user who may manage the runner) mint one through
  `Runners::Core::Registration.issue_token!` and answer once with the token, its expiry, the recommended runner version
  and, for each pinned platform, the binary's URL on the platform's own host and its SHA-256. A revoked runner is
  refused with `runner_revoked`. The Machines table and per-machine Revoke remain task 12.
