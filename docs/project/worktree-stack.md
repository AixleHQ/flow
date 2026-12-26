# Running a second stack from a git worktree

For agents and humans reviewing a branch in a `git worktree` while the default
stack in the main checkout keeps running.

By default every checkout brings up the **same** stack: the Compose network is
pinned to `app_default`, the image is tagged `web`, and Traefik, Temporal and the
OTLP collector publish fixed host ports. Two checkouts started that way do not
run side by side — they fight. The second one either fails to bind a port, or
worse, silently resolves `db`, `redis` and `web` to the *first* stack's
containers, so a branch appears to pass against the wrong database.

Everything that makes a stack global is a variable with the old value as its
default. Set them and the worktree gets its own network, its own Postgres, its
own agent containers; leave them unset and nothing changes.

## Procedure

1. Create the worktree outside the main checkout, then symlink `node_modules`
   from it — the tree is mounted into the container and yarn's state file has to
   resolve:

   ```bash
   ln -s ../../app/node_modules node_modules   # relative, from the worktree root
   ```

2. Write a `.env` **in the worktree root**. Compose only ever reads `.env`, never
   `.env.development`; Rails' dotenv reads both, so one file covers both sides.
   `.env.example` carries this block ready to uncomment:

   ```bash
   DOCKER_NETWORK=trevally_net
   DOCKER_AGENT_NETWORK=trevally_agents
   WEB_IMAGE=web-trevally
   PORT=4010
   VITE_RUBY_PORT=4011
   MCP_PORT=4012
   RUNNER_RELAY_PORT=4014
   RUNNER_RELAY_ADMIN_PORT=4015
   TEMPORAL_HOST_PORT=7333
   TEMPORAL_UI_HOST_PORT=8180
   OTLP_HOST_PORT=4418
   HTTP_HOST_PORT=8081
   HTTPS_HOST_PORT=8444
   TRAEFIK_DASHBOARD_HOST_PORT=8091
   TRAEFIK_HTTP_BASE=http://localhost:8081
   ```

3. Bring it up and check what Compose resolved before trusting it:

   ```bash
   docker compose config | grep -E '^name:|published:|name: .*_net'
   docker compose up -d
   ```

   To see sessions as a deployment with `SESSIONS_DOMAIN` serves them, each on a host of
   its own and another site than the app, add `SESSIONS_DOMAIN=sessions.localhost`. Browsers
   resolve `*.localhost` themselves; no DNS or certificate is needed. Restart `web` and
   `worker` after changing it, and pass `-e SESSIONS_DOMAIN=` to a test run.

4. Tear down with `docker compose down -v`. The volumes are named after the
   Compose project (the worktree directory), so `-v` drops this stack's database
   and never the main one's.

## What each variable protects

| Variable | Default | What shares state without it |
|---|---|---|
| `DOCKER_NETWORK` | `app_default` | `db`, `redis` and `web` resolve to the other stack |
| `DOCKER_AGENT_NETWORK` | `app_agents` | Agent containers join the other stack's agent network (`Settings.docker.agent_network`) and reach its `web` |
| `WEB_IMAGE` | `web` | A build in the worktree overwrites the image the main stack runs |
| `PORT`, `VITE_RUBY_PORT`, `MCP_PORT` | `4000`–`4002` | Port bind conflict |
| `RUNNER_RELAY_PORT`, `RUNNER_RELAY_ADMIN_PORT` | `4004`, `4005` | Port bind conflict (`web` publishes both, with or without the `runners` profile) |
| `TEMPORAL_HOST_PORT`, `TEMPORAL_UI_HOST_PORT` | `7233`, `8080` | Port bind conflict (in-network traffic still uses `temporal:7233`) |
| `OTLP_HOST_PORT` | `4318` | Port bind conflict |
| `HTTP_HOST_PORT`, `HTTPS_HOST_PORT`, `TRAEFIK_DASHBOARD_HOST_PORT` | `80`, `443`, `8090` | Port bind conflict |
| `TRAEFIK_HTTP_BASE` | `http://localhost` | Terminal / file-watcher / IDE URLs point at the other stack's Traefik |

## Things that bite

- **Tests can now run in parallel — but only because of this.** AGENTS.md bans
  two concurrent backend test runs *that share a Postgres*. An isolated stack has
  its own `db` container and its own `aixle_test-N` databases, so a suite here
  does not touch the main checkout's. Note that the `make` flock lives at
  `tmp/.rails-test.lock`, which is repo-relative: it does **not** serialize a
  worktree run against the main checkout. Isolation is what makes that safe, not
  the lock.
- **Google sign-in will not work.** The OAuth redirect URI is registered for
  `:4000` only, so a stack on another port always fails with
  `redirect_uri_mismatch`. Sign in as a seeded local user instead.
- **Both Traefiks watch the same Docker socket**, so each one sees the other
  stack's containers and logs that it cannot reach them. Harmless: routers are
  named per network (`<network>-api`) and per session (`terminal-<route_token>`),
  so nothing collides, and each Traefik only resolves addresses on its own
  network.
- **The worker does not autoreload.** Changing container-launch code needs
  `docker compose restart worker`.
- **Agent images are shared.** Every stack starts `aixle/<image>:latest` from
  the one Docker daemon, so `make pull-agents` or `make build-agents` in any
  checkout changes the agent images of all of them. To try other images in one
  stack only, give them their own tag (`AGENT_IMAGE_TAG=<tag> make build-agents`,
  or `make pull-agents`) and set the same `AGENT_IMAGE_TAG` in that worktree's
  `.env`.
- **Never kill containers by image.** With `WEB_IMAGE` set the filter is less
  ambiguous, but `docker rm -f $(docker ps -q --filter ancestor=web)` still
  reaches the other stack. Kill by container name.
