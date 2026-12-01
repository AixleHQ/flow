# Self-hosting with Docker Compose

Aixle Flow runs on one machine from the published images: no checkout and no local build.
`deploy/compose/compose.yml` is the stack, and `install.sh` writes the secrets it needs and
starts it. For working on Flow itself, see [quickstart.md](../quickstart.md), which builds the
development stack from source.

## Requirements

- Docker 24 or later with Compose 2.23.1 or later (Docker Desktop on macOS and Windows,
  Docker Engine on Linux). The images are built for `linux/amd64` and `linux/arm64`.
- As a starting point, 4 CPUs, 8 GB of memory and 30 GB of free disk for one or two agent
  sessions at a time (not yet measured). Each session is capped at 4 GB and 2 CPUs, so the
  default of four sessions per project wants about 16 GB.
- A model account for at least one agent: an Anthropic API key or a Claude login for
  Claude Code, and so on ([runtimes](../user-guide/runtimes.md)). You connect it in the browser
  after signing in; nothing about it goes into the install.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/AixleHQ/flow/develop/install.sh | sh
```

It asks you to confirm the Docker socket warning below, then:

1. writes `~/aixle-flow/.env` (mode 600) with generated secrets, a database password and
   the first admin's password;
2. downloads the latest release's `compose.yml` next to it;
3. pulls the images (about 1 GB the first time; the Claude Code image, about 0.9 GB more,
   is pulled in the background) and starts the stack;
4. waits for the app and prints the address, the admin's email and password.

Open `http://localhost:8080` and sign in. Onboarding asks you to connect an agent; then
create a project and drop a card on the board.

The script reads a few variables, all optional: `FLOW_DIR` (default `~/aixle-flow`),
`FLOW_VERSION` (default the latest release), `FLOW_PORT` (8080), `FLOW_DOMAIN`
(`localhost:<port>`), `FLOW_BIND` (`127.0.0.1`), `FLOW_ADMIN_EMAIL` (`admin@flow.local`)
and `FLOW_YES=1` to skip the confirmation.

### Without the script

Download `deploy/compose/compose.yml` from the release you want, put a `.env` next to it
with the variables the script writes (`POSTGRES_PASSWORD`, `RAILS_SECRET_KEY_BASE`,
`CREDENTIALS_SECRET_KEY`, `CONFIG_ITEMS_SECRET_KEY`, `INTEGRATIONS_SECRET_KEY`,
`OAUTH_SECRET_KEY`, `RUNNERS_SECRET_KEY`, `FLOW_VERSION`, and on Linux `DOCKER_GID`, the group
that owns `/var/run/docker.sock`), and run `docker compose up -d`. The first start prints
the admin's password once if `FLOW_ADMIN_PASSWORD` is blank: `docker compose logs migrate`.

## What runs

| Service | Image | Does |
| --- | --- | --- |
| `migrate` | `flow-web` | Runs on every start, then exits: migrations, the featured catalog, and on the first start only the first company and its admin (`bin/rails self_hosted:bootstrap`) |
| `web` | `flow-web` | The app |
| `mcp` | `flow-web` | The MCP server agent sessions call back into |
| `worker` | `flow-web` | Temporal worker: runs workflows and starts agent containers |
| `temporal`, `db`, `redis` | upstream | Workflow engine, PostgreSQL, Redis |
| `otlp-ingest` | `flow-otlp-ingest` | Collects token and cost telemetry from agent sessions |
| `traefik` | upstream | The only published port: the app, and the terminals of agent containers under `/t/…` |

Agent sessions are containers the worker starts from `ghcr.io/aixlehq/flow-<runtime>`, at the
same version as `flow-web`.

## The Docker socket

**Aixle Flow controls Docker on the machine it runs on.** The `worker` service mounts
`/var/run/docker.sock` so it can start one container per agent run, and access to the Docker
socket is root on the host: anyone who can run code inside the worker, through a bug in Flow
or one of its dependencies, can take over the machine. Run Flow on a host or VM dedicated to
it, and don't expose it to the internet without TLS and an authentication layer you trust.
Traefik mounts the socket read-only to read container labels; `:ro` keeps the socket file from
being replaced but does not make the Docker API read-only.

Agent containers themselves get no socket and no privileged mode, run with `NET_RAW`
dropped and `no-new-privileges` (unless the runtime's image needs `sudo`), and are capped at
4 GB, 2 CPUs and 4096 processes. They sit on a network that reaches
the app but not the database, Redis or Temporal. They do have outbound internet access, and
they run with the model credentials you give them. For several teams or production use, run
Flow on Kubernetes (`CONTAINER_RUNTIME=kubernetes`), where agents are pods under a service
account you scope.

## A domain and TLS

The stack listens on `127.0.0.1:8080` over plain http. To serve it on a domain, put a
TLS-terminating proxy in front and tell Flow the address people open, in `.env`:

```bash
FLOW_DOMAIN=flow.example.com
FLOW_PROTOCOL=https
```

then `docker compose up -d`. With `https`, Flow marks its cookies Secure and redirects http
to https (`ASSUME_SSL` and `FORCE_SSL` follow `PROTOCOL`). A Caddy example:

```
flow.example.com {
  reverse_proxy 127.0.0.1:8080
}
```

To reach a plain-http install from another machine on your network instead, set
`FLOW_BIND=0.0.0.0` and `FLOW_DOMAIN=<the machine's address>:8080`. Agent terminals open on the
same origin, so `FLOW_DOMAIN` has to match what the browser shows.

## Uploads

Files people attach and files agents produce are kept in the `uploads_cache` and
`uploads_store` volumes (`STORAGE_BACKEND=file_system`) and served by the app from
`/store/…` without a sign-in, under names with a random 32-character part. Anyone who has a
file's link can open it. To keep them in S3 or an S3-compatible service (MinIO, Cloudflare R2,
Backblaze B2) instead, set `STORAGE_BACKEND=s3` and the `AWS_*` variables in a
`compose.override.yml` ([configuration](../reference/configuration.md#storage)).

## Email, sign-in providers and integrations

Password sign-in works without email. Invitations, magic links and password resets need SMTP
(`MAILER_*`). Google and Microsoft sign-in, the GitHub App, Slack, Teams and the trackers each
need the deployment's own app registration. All of them are environment variables, listed in
the [configuration reference](../reference/configuration.md); add them to the `x-flow-env`
block through a `compose.override.yml`, so an upgrade that replaces `compose.yml` keeps them.

## Back up

Three things, together:

- the `pg_data` volume (or `docker compose exec db pg_dump -U flow flow`);
- the `uploads_store` volume;
- `.env`. Losing `CREDENTIALS_SECRET_KEY`, `CONFIG_ITEMS_SECRET_KEY`,
  `INTEGRATIONS_SECRET_KEY` or `OAUTH_SECRET_KEY` makes every stored agent login, config
  item and integration token unreadable.

## Upgrade

Run `install.sh` again: it keeps `.env`, moves `FLOW_VERSION` to the latest release, fetches
that release's `compose.yml` and restarts the stack; `migrate` applies the new migrations. By
hand: set `FLOW_VERSION` in `.env`, then `docker compose pull && docker compose up -d`. What each
kind of version bump promises is in [releasing.md](./releasing.md).

## Stop and remove

```bash
cd ~/aixle-flow
docker compose down       # stop; data stays in the volumes
docker compose down -v    # stop and delete every volume: database, uploads, all of it
```
