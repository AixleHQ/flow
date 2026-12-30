# Configuration reference

Every environment variable Aixle Flow reads, what it does, and whether
it's required.

> **info** **Keep secrets out of git.** Variables live in `.env.development` for local dev. Production reads real environment variables: no `.env` file is loaded there or copied into the image. Anything that's a secret should never be committed. See `.env.example` for the template.

Almost everything here is read in one place — `config/settings.yml` (plus the
per-environment files beside it) — and reached from code as `Settings.*`. The
handful of variables read before the settings file loads (the web server's own
knobs) are called out in *Process and boot* below. A test
(`test/config/configuration_reference_test.rb`) fails if a variable is added to
the settings files without a row here, or if a row here names a variable
nothing reads, and a rubocop cop (`Configuration/NoEnvInApp`) keeps application
code from reading the environment behind this file's back.

## Core Rails

| Variable                | Required   | Default          | Purpose                                                       |
| ----------------------- | ---------- | ---------------- | ------------------------------------------------------------- |
| `RAILS_SECRET_KEY_BASE` | yes (deployed) | dev key      | Rails secret key base — session encryption, signed IDs.       |
| `RAILS_MAX_THREADS`     | no         | `10`             | Thread budget: Puma pool, the Active Record pool (`+3`), and the Temporal worker's activity slots (80% of it). |
| `APP_VERSION`           | no         | `unknown`        | Version string shown in the UI and used as the Sentry release. Set as a build arg by the Dockerfile. |
| `DOMAIN`                | no         | `localhost:4000` | Public host the app is reachable at. Also the mailer's domain. |
| `PROTOCOL`              | no         | `https`          | `http` or `https` (development and test default to `http`).   |
| `ASSET_HOST`            | no         | blank (Rails serves assets) | Host static assets are served from; also becomes the frontend build's asset host. |
| `CONTAINER_ASSET_HOST`  | no         | `web:4000`       | Host an agent container uses to fetch and upload assets.      |
| `CSP_ENFORCE`           | no         | `false`          | `true` enforces the full Content-Security-Policy; otherwise it is sent report-only (violations go to Sentry's security endpoint when `SENTRY_FRONTEND_DSN` is set). `base-uri`, `object-src` and `frame-ancestors` are enforced either way. |
| `ALLOWED_HOSTS`         | no         | unset            | Comma-separated `Host` header allowlist (DNS rebinding and Host header protection). Unset leaves it off. Name every host the app is dialed on: `DOMAIN` and its `www.`, a separate webhook host, and the in-cluster service names agent containers (`INTERNAL_BASE_URL`) and Traefik's ForwardAuth use — anything missing gets a 403. `/up` is always allowed. |

## Process and boot

Read straight from the environment, before or outside the settings files.

| Variable                        | Required | Default             | Purpose                                                     |
| ------------------------------- | -------- | ------------------- | ----------------------------------------------------------- |
| `PORT`                          | no       | `4000`              | Port the web Puma listens on (`config/puma.rb`). Also the port `domain`, `asset_host` and `container_asset_host` default to, so overriding it moves the whole stack — which is how a second stack runs beside the first on one machine. |
| `RAILS_MIN_THREADS`             | no       | `RAILS_MAX_THREADS` | Puma's minimum thread count.                                 |
| `PIDFILE`                       | no       | `tmp/pids/server.pid` | Web Puma pidfile.                                          |
| `SOLID_QUEUE_IN_PUMA`           | no       | unset               | `false` stops Puma from supervising Solid Queue in-process — set it wherever the queue runs as its own workload. |
| `MCP_PORT`                      | no       | `4002`              | Port the MCP Puma listens on (`config/puma_mcp.rb`), and the port `INTERNAL_BASE_URL` defaults to. |
| `MCP_MAX_THREADS`               | no       | `RAILS_MAX_THREADS` | MCP Puma thread budget.                                      |
| `MCP_MIN_THREADS`               | no       | `MCP_MAX_THREADS`   | MCP Puma minimum thread count.                               |
| `MCP_PIDFILE`                   | no       | `tmp/pids/mcp.pid`  | MCP Puma pidfile.                                            |
| `RAILS_ENV`                     | no       | `development`       | Rails environment; also selects the per-environment settings file. |
| `RAILS_LOG_TO_STDOUT`           | no       | unset               | Log to stdout — set it in containers.                        |
| `RAILS_LOG_LEVEL`               | no       | `info`              | Log level in production and QA (`error` in test).            |
| `AIXLE_TOOLS_RECONCILE_ON_BOOT` | no       | unset               | `0` skips the internal-tool registry reconciliation at boot. |
| `WORKER_BOOT_CHECK_TIMEOUT`     | no       | `180`               | Seconds `bin/worker_boot_check` waits for the Temporal worker to come up. |

## Database & cache

| Variable      | Required | Default               | Purpose                                                        |
| ------------- | -------- | --------------------- | -------------------------------------------------------------- |
| `DB_HOST`     | yes      | `127.0.0.1`           | Postgres host.                                                 |
| `DB_PORT`     | no       | `5432`                | Postgres port.                                                 |
| `DB_NAME`     | yes      | unset                 | Database name.                                                 |
| `DB_USERNAME` | no       | `postgres`            | DB user.                                                       |
| `DB_PASSWORD` | no       | empty                 | DB password.                                                   |
| `DB_POOL`     | no       | `RAILS_MAX_THREADS+3` | Overrides the derived Active Record pool size outright. Keep it above the process' thread count: one request thread holds one connection, and an equal pool leaves no headroom for checkouts that are not request-bound. |
| `REDIS_URL`   | yes      | `redis://redis:6379/1` | Redis connection URL.                                         |

## Encryption keys

> **warning** **Rotate carefully.** Generate with `openssl rand -hex 32`. To rotate one, set the new value, move the old one into its `_PREVIOUS` variable, deploy, then run `bin/rails encryption:reencrypt`; clear `_PREVIOUS` once it reports nothing left on an old key (`DRY_RUN=true` only reads and lists what no key can read). A secret no configured key can read is refused loudly (the session or request fails and asks for a reconnect) — it is never treated as empty.

All four are mandatory in every deployed environment (production and staging):
`config/initializers/required_env.rb` fails the boot if any is blank. Development
and test fall back to fixed non-secret values.

| Variable                  | Purpose                                                       |
| ------------------------- | ------------------------------------------------------------- |
| `CREDENTIALS_SECRET_KEY`  | Encrypts user agent credentials at rest.                      |
| `CONFIG_ITEMS_SECRET_KEY` | Encrypts config items (project secrets).                      |
| `INTEGRATIONS_SECRET_KEY` | Encrypts git host and other integration tokens.               |
| `OAUTH_SECRET_KEY`        | Encrypts OAuth client secrets and stored provider tokens.     |
| `CREDENTIALS_SECRET_KEY_PREVIOUS`  | Optional. Retired `CREDENTIALS_SECRET_KEY` value(s), comma-separated, still read during a rotation. |
| `CONFIG_ITEMS_SECRET_KEY_PREVIOUS` | Optional. Retired `CONFIG_ITEMS_SECRET_KEY` value(s), as above. |
| `INTEGRATIONS_SECRET_KEY_PREVIOUS` | Optional. Retired `INTEGRATIONS_SECRET_KEY` value(s), as above. |
| `OAUTH_SECRET_KEY_PREVIOUS`        | Optional. Retired `OAUTH_SECRET_KEY` value(s), as above.        |
| `ENCRYPTION_BIND_PURPOSE`          | Optional, default `false`. `true` binds every new ciphertext to its model and column. Turn it on once no pod of the previous release can run (that release reads a bound value as empty), then run `bin/rails encryption:reencrypt`. |
| `RUNNERS_SECRET_KEY`               | Optional at boot. Encrypts the op payloads queued for external runners (`runner_operations`), which carry the credentials a session receives, and the results the runners report. Not checked by `required_env.rb`: without it the app boots and serves everything else, and only queueing, delivering or recording the result of a runner op fails. Development and test fall back to a fixed value. |
| `RUNNERS_SECRET_KEY_PREVIOUS`      | Optional. Retired `RUNNERS_SECRET_KEY` value(s), as above. |

## Session queue

| Variable                              | Required | Default | Purpose                                                        |
| ------------------------------------- | -------- | ------- | -------------------------------------------------------------- |
| `DEPLOYMENT_MODE`                     | no       | `self_hosted` | One of `self_hosted`, `saas`, `aws_marketplace`. Decides who may move a company's session limit and where the installation's capacity is metered: nowhere for `self_hosted`, Stripe for `saas`, AWS Marketplace for `aws_marketplace`. In `aws_marketplace` every company also has at least 3 workers. `self_hosted` has no worker limits and shows no worker settings. An unrecognised value reads as `saas`. With `STRIPE_SECRET_KEY` set, `self_hosted` refuses to boot: a hosted installation sets `saas`. |
| `REGISTRATION_ENABLED`                | no       | `false` | `true` opens self-serve signup: the public `/workspace/new` form and the `/how-it-works` page that leads to it. Hosted (`saas`) deployments only — elsewhere it has no effect, since a workspace is made by the operator or bought through AWS. Off by default so the screens can ship before the product is ready to take strangers. Refuses to boot where Stripe is not configured: a workspace that signs itself up spends its free capacity and then has nowhere to pay. |
| `PRICING_QUEUE_HOURLY_RATE`           | no       | `5`     | List price of one worker-hour, in US dollars, as shown on the public `/how-it-works` calculator. Nothing is billed from it — metering reports quantities and the invoice is priced by Stripe or AWS Marketplace — so changing it changes what visitors are quoted, and the expected revenue and managed cost the admin dashboard prices at it, and nothing else. |
| `AWS_MARKETPLACE_PRODUCT_CODE`        | no       | unset   | The product an installation bought through AWS Marketplace meters against, put here by the installation from the code the buyer's subscription issued. Without it nothing calls `MeterUsage`: capacity is measured and recorded but never sent, and an installation in `aws_marketplace` mode without it records failed hours rather than pretending to have billed. Empty everywhere else. |
| `AWS_MARKETPLACE_SAAS_PRODUCT_CODE`   | no       | unset   | The SaaS listing we sell and host, as against `AWS_MARKETPLACE_PRODUCT_CODE` above, which is the container product a buyer runs in their own account. Set only on the installation that sells the listing. Without it, and without the seller role below, the Marketplace registration page answers 404 and no buyer can be bound. |
| `AWS_MARKETPLACE_SAAS_PRODUCT_ID`     | no       | unset   | The same SaaS listing's catalogue id (`prod-…`), beside the code above. Both are needed because the two halves of the subscription event stream name the product differently: agreement events carry only the id, licence events carry both. The rule that delivers those events matches a source and an event type rather than a product, so every other listing the seller account sells arrives too — without this they are kept and retried for ever. |
| `AWS_MARKETPLACE_SELLER_ROLE_ARN`     | no       | unset   | Role in the AWS account that owns the SaaS listing, assumed from this installation to resolve a buyer's registration token and to meter their usage. Needed because a SaaS metering call must be signed by the listing's own account while the application runs in another; the container product needs nothing like it, since there the pod and the subscription are the same account. |
| `AWS_MARKETPLACE_SAAS_REGION`         | no       | `us-east-1` | The listing's region, which is not the cluster's. Both AWS Marketplace calls are made there explicitly rather than wherever the pod happens to run. |
| `AWS_MARKETPLACE_EVENTS_QUEUE_URL`    | no       | unset   | The SQS queue a rule in the listing's own AWS account delivers subscription events into — agreements created and ended, licences updated and deprovisioned. Unlike the two settings above, this queue belongs to the account the application runs in, so it is read with the pod's own identity rather than the seller role. Without it the reader stays idle: metering still runs, but a cancellation is never noticed and the final hour AWS allows after a licence is deprovisioned is never reported. |
| `AWS_MARKETPLACE_SAAS_LISTING_URL`   | no       | unset   | The SaaS listing's public page in AWS Marketplace (`https://aws.amazon.com/marketplace/pp/prodview-…`), where a workspace whose subscription has ended is sent to subscribe again. It cannot be derived: the page is keyed on a `prodview-` id the catalogue API never answers. Unset, the application sends the buyer to their subscription library instead, which lists the ended subscription and offers no way to a new one. |
| `STRIPE_SECRET_KEY`                   | no       | unset   | Stripe API key for the hosted product's metered billing. Without it (and `STRIPE_PRICE_ID`) nothing calls Stripe: no card can be added, and capacity is measured and recorded but never sent. |
| `STRIPE_PRICE_ID`                     | no       | unset   | The metered price capacity is billed against. The meter counts worker-MINUTES and the price buys them sixty at a time, so its unit amount is `PRICING_QUEUE_HOURLY_RATE` itself — the two are copies of one number and drift if nobody checks. |
| `STRIPE_WEBHOOK_SECRET`               | no       | unset   | Signing secret for `/webhooks/stripe`, shown once when the endpoint is created. Without it every delivery is refused, which is the right default: the URL is not a secret, so the signature is the whole of the authentication. |
| `TRIAL_DAYS`                          | no       | `14`    | How long the free trial of a company that signed itself up lasts, in days. Hosted (`saas`) deployments only. A trialing company runs one worker whatever limit it has, and the trial is counted in worker-hours from the same hourly measurement an invoice is made from, so 14 days is at most 336 hours: the signup day is the first, and the trial ends with the last day's end (UTC). A company keeps the length of the trial it started; a platform administrator moves a company's last day from its admin page. When it ends the company is stopped until a card is added. |
| `SESSION_PROJECT_CONCURRENCY_DEFAULT` | no       | unset   | Workers a project may use when it has set no maximum of its own. Unset, a self-hosted project has no limit, and elsewhere the default is `4`. In SaaS only for a company with no limit: otherwise such a project may use all of its company's workers. Read live — takes effect on the next boot of each pod. |
| `SESSION_MAX_WAIT_MINUTES` | no       | `60`    | SaaS only. After this many minutes a waiting session gets the next shared worker ahead of projects of higher priority that have not waited as long, and goes ahead of its own project's queue order. Not a positive integer means 60. Read on the next boot of each pod. |
| `SESSION_ADD_WORKERS_PROMPT_MINUTES` | no       | `5`     | SaaS only. How many minutes sessions wait because every worker of the company is busy before Flow suggests adding workers. Not a positive integer means 5. Read on the next boot of each pod. |
| `SESSION_PINNED_RELEASE_ENABLED` | no | `true` | `false` stops the reconciler from ending a pinned reservation on its own, leaving it for an operator. A reservation is pinned when a create or start never reported its outcome; the slot is held so a late Pod cannot land on someone else's. |
| `SESSION_PINNED_RELEASE_CONFIRMATION_MINUTES` | no | `5` | How long the reconciler must keep re-proving that no workload exists before it abandons such an operation and releases the slot. A pass that sees the workload again resets the clock. |

A row in `session_concurrency_limits` sets the limit of one project (in place
of the default above) or one company; edit those in the admin, not here.

## Internal URLs & routing

| Variable                | Required | Default                              | Purpose                                                    |
| ----------------------- | -------- | ------------------------------------ | ---------------------------------------------------------- |
| `INTERNAL_BASE_URL`     | no       | `http://web:4002`                    | How agent containers reach this app over the docker network or cluster DNS. The two URLs below are derived from it. |
| `MCP_SERVER_URL`        | no       | `<internal base>/action_mcp`         | Overrides the internal MCP endpoint injected into agent containers. |
| `MCP_PUBLIC_SERVER_URL` | no       | `<protocol>://<domain>/mcp`          | The URL users configure their own MCP clients with (personal token) — a public host, unlike `MCP_SERVER_URL`. |
| `MCP_PROXY_URL` | no | none (development: `http://mcp-proxy:8080/mcp/proxy`) | The MCP proxy (`flow-mcp-proxy`) that agent containers reach every remote MCP server through, as `<url>/<server id>`, so the servers' credentials stay out of the container. Blank: remote servers get their credentials in the container, and a server with a tool limit is left out of the session. On Kubernetes, run the proxy in the app's namespace with the label `app: mcp-proxy` on port 8080: session namespaces reach only that, through the NetworkPolicy `runtime-allow-mcp-proxy-egress`. |
| `MCP_PROXY_INTERNAL_TOKEN` | with `MCP_PROXY_URL` | none (development: `mcp-proxy-development-internal-token`) | The bearer the proxy presents on `/api/v1/internal/mcp_proxy/authorizations`, which refuses every call while it is blank. Set the same value on both. |
| `CLOUD_CREDENTIALS_URL` | no       | `<internal base>/cloud/aws/credentials` | Where the in-container credential helper asks for short-lived cloud credentials. Never a public host: the request carries a per-session vending key. |
| `TRAEFIK_HTTP_BASE`     | no       | `http://localhost`                   | Public base URL agent session URLs are built on. With `SESSIONS_DOMAIN` set, only its scheme and port are used. |
| `SESSIONS_DOMAIN`       | no       | none                                 | Serves each agent session on a host of its own, `<session token>.<SESSIONS_DOMAIN>`. Whatever a container answers is its agent's; on the app's host it would run with the viewer's standing in the app. Use a domain registered apart from `DOMAIN`, not a subdomain of it, with a wildcard DNS record and a wildcard certificate, both pointed at Traefik. Container links then carry a short-lived ticket that the gate trades for a cookie on the session's host, and a session's routes answer on no other host. A browser needs support for partitioned cookies (Chrome and Edge 114, Firefox 141, Safari 26.2). Blank: every session is served on `TRAEFIK_HTTP_BASE`. |
| `TRAEFIK_WS_BASE`       | no       | derived from `TRAEFIK_HTTP_BASE`     | Same origin over websockets (`http`→`ws`, `https`→`wss`). Set it only to override the derived value. |
| `TRAEFIK_INTERNAL_URL`  | no       | `http://traefik`                     | Traefik as seen from inside the docker network.            |

## Temporal

| Variable                                   | Required | Default             | Purpose                                     |
| ------------------------------------------ | -------- | ------------------- | ------------------------------------------- |
| `TEMPORAL_ENABLED`                         | no       | unset (off in test) | Toggles Temporal workflow execution in the test environment only. Development, staging and production always run Temporal: their settings files set `temporal.enabled: true` and ignore the variable. |
| `TEMPORAL_HOST`                            | no       | `temporal`          | Temporal server host.                       |
| `TEMPORAL_PORT`                            | no       | `7233`              | Temporal server port.                       |
| `TEMPORAL_NAMESPACE`                       | no       | `default`           | Temporal namespace.                         |
| `TEMPORAL_TASK_QUEUE`                      | no       | `aixle_ruby`        | Task queue name.                            |
| `TEMPORAL_WORKER_GRACEFUL_SHUTDOWN_PERIOD` | no       | `900`               | Seconds the worker drains for on shutdown.  |
| `TEMPORAL_WORKER_MAX_THREADS`              | no       | `RAILS_MAX_THREADS`, else `5` | The worker's thread budget: activity slots are 80% of it, and the worker's Active Record pool is sized from it. Set it to scale worker concurrency without touching the web pods. |

## Container runtime

The Docker runtime is single-tenant: every company's agents run on one host and
share one agent network, so it suits one team's own installation. It keeps
agents off the platform's data stores (see `DOCKER_AGENT_NETWORK`), but a
deployment that serves several companies runs the Kubernetes runtime, whose
per-project namespaces and network policies separate them.

| Variable                       | Required | Default           | Purpose                                                          |
| ------------------------------ | -------- | ----------------- | ---------------------------------------------------------------- |
| `CONTAINER_RUNTIME`            | no       | `docker`          | `kubernetes` (or `k8s`, which the deployed ConfigMaps use) selects the Kubernetes runtime; anything else, including the default, selects Docker. |
| `DOCKER_NETWORK`               | no       | `app_default`     | The stack's own Docker network (web, db, redis, temporal).       |
| `DOCKER_AGENT_NETWORK`         | no       | `DOCKER_NETWORK`, else `app_agents` | The Docker network agent containers join. Keep it separate from `DOCKER_NETWORK`: it should reach web, otlp-ingest and traefik and nothing else. |
| `AGENT_IMAGE_PREFIX`           | no       | `aixle/`          | Registry/name prefix every built-in runtime image is derived from: runtime `claude_code` becomes `<prefix>claude-code[:<tag>]`. Deployed environments default to `ghcr.io/aixlehq/flow-`, where the images are published. |
| `AGENT_IMAGE_TAG`              | no       | `latest`          | Tag appended to derived images; blank means the registry default. A release web image sets it to its own version, so web `X.Y.Z` launches agent images `X.Y.Z`; set it only to run a different agent version. |
| `AGENT_IMAGE_CLAUDE_CODE`      | no       | derived           | Per-runtime override (a digest pin, or a different registry).    |
| `AGENT_IMAGE_CURSOR_CLI`       | no       | derived           | Per-runtime override.                                            |
| `AGENT_IMAGE_CODEX`            | no       | derived           | Per-runtime override.                                            |
| `AGENT_IMAGE_ANTIGRAVITY_CLI`  | no       | derived           | Per-runtime override.                                            |
| `AGENT_IMAGE_GROK`             | no       | derived           | Per-runtime override.                                            |
| `AGENT_IMAGE_KIRO_CLI`         | no       | derived           | Per-runtime override.                                            |
| `AGENT_IMAGE_COPILOT_CLI`      | no       | derived           | Per-runtime override.                                            |
| `AGENT_IMAGE_OPENCODE`         | no       | derived           | Per-runtime override.                                            |
| `AGENT_MCP_STARTUP_TIMEOUT_MS` | no       | `90000`           | How long an agent CLI waits for its MCP servers to hand shake. A Cursor CLI session that has not listed Flow's tools by then fails before it gets its task. |
| `AGENT_CREDENTIAL_SYNC_URL`    | no       | derived from `INTERNAL_BASE_URL` | Where the in-container watcher reports a token the CLI rotated. Internal host only: the request carries a per-session write-back key. |
| `AGENT_CREDENTIAL_REFRESH_URL` | no       | derived from `INTERNAL_BASE_URL` | Where the in-container proxy hands a CLI's OAuth refresh, so every container of one login refreshes under one lock instead of each spending the same single-use refresh token. Internal host only: the request carries the same per-session key as the write-back. |
| `AGENT_AUTH_PAUSE_LIMIT_MINUTES` | no     | `720`             | How long a workflow step whose agent's login was refused stays paused, waiting for the login to be renewed, before it fails. |
| `AGENT_LOGIN_TTL_SECONDS`      | no       | `3600`            | How long an agent login (onboarding, profile) may stay unfinished before its container is removed. A login abandoned for this long is closed; the user starts a fresh one. |
| `ANTIGRAVITY_UNIFIED_OAUTH_CLIENT_ID` | no | —                 | Google OAuth client `agy` signs in with since 1.6. With the secret, Antigravity tokens are refreshed server-side; unset, only the CLI in the container renews them. |
| `ANTIGRAVITY_UNIFIED_OAUTH_CLIENT_SECRET` | no | —             | The matching secret. Never commit it: secret scanning reports it to Google, which revokes the client for every `agy` user. |
| `ANTIGRAVITY_OAUTH_CLIENT_ID`  | no       | —                 | The same for logins made before `agy` 1.6, which use another client. |
| `ANTIGRAVITY_OAUTH_CLIENT_SECRET` | no    | —                 | The matching secret, under the same rule. |
| `KIRO_CREDIT_USD`              | no       | `0.10`            | What one Kiro credit is reported as in a session's cost, in USD: its price at the models' API rates, not what the Kiro plan charges. |
| `COPILOT_AI_CREDIT_USD`        | no       | `0.01`            | What one GitHub AI credit is reported as in a session's cost, in USD. GitHub prices a credit at $0.01 and charges each model call at that model's API rate, so the default is already the API-equivalent figure. |

### External runners' callback proxy

An agent on an external runner calls the platform through a proxy on its own
`127.0.0.1` (`runner/protocol/PROTOCOL.md` §5.8). The platform alone sets its
ports: `container.start` sends a session's port, and the runner listens there.

| Variable                       | Required | Default | Purpose                                                          |
| ------------------------------ | -------- | ------- | ---------------------------------------------------------------- |
| `RUNNER_PROXY_PORT`            | no       | `7690`  | The proxy sidecar's port in the session's network namespace. Keep it off the agent image's own ports (7681, 7682, 4040, 4041, 8443, 8888). |
| `RUNNER_PROXY_HOST_PORT_BASE`  | no       | `20000` | With `network: host`, a session listens on the machine's `127.0.0.1` on this base plus its id mod `RUNNER_PROXY_HOST_PORT_SPAN`. |
| `RUNNER_PROXY_HOST_PORT_SPAN`  | no       | `10000` | The size of that port range, at least 1. Base plus span must not pass 65536, the base must be at least 1024, and the range must not include any of the agent image's own ports (7681, 7682, 4040, 4041, 8443, 8888). A deployed app refuses to boot on a proxy port outside these rules. |

### External runners' interactive tunnel

The `runner-relay` service holds one WebSocket per machine
(`docs/design/agent-runtimes/runner-relay.md`). The app mints the tickets a machine
opens it with (`POST /runner/v1/tunnel-ticket`, `runner/protocol/PROTOCOL.md` §5.11); the
relay verifies them, with the same key. The relay's own variables are `RUNNER_RELAY_*`
(`runner-relay/internal/config`), and are not read by the app.

| Variable                       | Required | Default | Purpose                                                          |
| ------------------------------ | -------- | ------- | ---------------------------------------------------------------- |
| `RUNNERS_RELAY_TICKET_KEY`     | no       | none (development and test: a fixed value) | The HMAC key of tunnel tickets. The relay's `RUNNER_RELAY_TICKET_KEY` must be the same value. A key of its own, never `RUNNERS_SECRET_KEY`: a compromised relay must not read `runner_operations`. Generate with `openssl rand -hex 32`. Without it no ticket is minted. |
| `RUNNERS_RELAY_INTERNAL_TOKEN` | no       | none    | The bearer the relay presents on its short calls to the app. Read by the internal endpoints `/api/v1/internal/runner_relay/*`, which refuse every call while it is blank. |
| `RUNNERS_RELAY_PUBLIC_PATH`    | no       | `/runner/v1/tunnel` | The path on the gateway's host where a runner opens the WebSocket, which the ingress routes to the relay. It is sent to runners in the check-in's `config.tunnel.path`. |
| `RUNNERS_RELAY_TUNNEL_MODE`    | no       | none    | `session`: tell runners to connect to the relay while their machine holds a session. Blank: tell them nothing, so no runner tries to connect. Turn it on only once the relay is deployed and its ingress route exists. |
| `RUNNERS_TRUSTED_PROXIES`      | no       | none    | Comma-separated CIDRs of proxies, beyond the private ranges Rails and Rack already trust, whose `X-Forwarded-For` the app believes. The runner gateway's per-address throttle counts the address left after skipping them, so the runner relay's and the ingress's pod ranges must be trusted. Name in-cluster ranges only: a range the internet can reach lets a client choose the address that is counted. The app reads the client's address from `X-Forwarded-For` alone, never from `Forwarded`, so a proxy in front of it must append to `X-Forwarded-For`. |
| `RUNNERS_TUNNEL_HOST_PORT_BASE` | no       | `30000` | With `network: host`, a session's five tunnel ports are this base plus (its id mod 1000) × 8, plus 0 to 4. The range is 8000 ports from the base: it must fit below 65536, start at 1024 or above, and include neither the proxy's host ports (`RUNNER_PROXY_HOST_PORT_BASE` and its span) nor any of the agent image's own ports. A deployed app refuses to boot on a range outside these rules. |

### External runners' agent images

A session on an external runner gets its own default agent images, set apart
from the hosted `AGENT_IMAGE_*` ones (a hosted prefix is often a private
registry that a customer's machine cannot pull from). The tag is
`RUNNER_AGENT_IMAGE_TAG` (default `latest`), not the hosted `AGENT_IMAGE_TAG`. A
runner's `container.image_override` wins over both.

Hosted sessions follow "web X.Y.Z launches agent images X.Y.Z"
(`config/settings/production.yml`). The runner default `latest` moves with every
stable release, so a deployment that stays on an older version runs newer agent
images on its runners. Production deployments should pin `RUNNER_AGENT_IMAGE_TAG`
to the release they run.

| Variable                                  | Required | Default                | Purpose                                                                 |
| ----------------------------------------- | -------- | ---------------------- | ----------------------------------------------------------------------- |
| `RUNNER_AGENT_IMAGE_PREFIX`               | no       | `ghcr.io/aixlehq/flow-` | Registry/name prefix runner sessions' images are derived from (the public images). |
| `RUNNER_AGENT_IMAGE_TAG`                  | no       | `latest`               | Tag of runner sessions' images. Must exist in the registry the prefix names (GHCR has release tags and `latest`). |
| `RUNNER_AGENT_IMAGE_CLAUDE_CODE`          | no       | derived                | Per-runtime override for runner sessions.                               |
| `RUNNER_AGENT_IMAGE_CURSOR_CLI`           | no       | derived                | Per-runtime override for runner sessions.                               |
| `RUNNER_AGENT_IMAGE_CODEX`                | no       | derived                | Per-runtime override for runner sessions.                               |
| `RUNNER_AGENT_IMAGE_ANTIGRAVITY_CLI`      | no       | derived                | Per-runtime override for runner sessions.                               |
| `RUNNER_AGENT_IMAGE_GROK`                 | no       | derived                | Per-runtime override for runner sessions.                               |
| `RUNNER_AGENT_IMAGE_KIRO_CLI`             | no       | derived                | Per-runtime override for runner sessions.                               |
| `RUNNER_AGENT_IMAGE_COPILOT_CLI`          | no       | derived                | Per-runtime override for runner sessions.                               |
| `RUNNER_AGENT_IMAGE_OPENCODE`             | no       | derived                | Per-runtime override for runner sessions.                               |

### Kubernetes runtime (when `CONTAINER_RUNTIME=kubernetes`)

| Variable                          | Required | Default                                                | Purpose                                                     |
| --------------------------------- | -------- | ------------------------------------------------------ | ----------------------------------------------------------- |
| `KUBECONFIG`                      | no       | `$HOME/.kube/config`                                   | Kubeconfig path when running outside the cluster.           |
| `KUBERNETES_SERVICE_HOST`         | no       | `kubernetes.default.svc`                               | Kubernetes API host (the kubelet injects this in-cluster).  |
| `KUBERNETES_SERVICE_PORT`         | no       | `443`                                                  | Kubernetes API port.                                        |
| `K8S_NAMESPACE`                   | no       | `aixle`                                                | The app's namespace. Agent pods run in namespaces named from it, `<K8S_NAMESPACE>-project-<id>` (or `-user-<id>`). |
| `K8S_SA_TOKEN_PATH`               | no       | `/var/run/secrets/kubernetes.io/serviceaccount/token`  | Service account token path.                                 |
| `K8S_SA_CA_PATH`                  | no       | `/var/run/secrets/kubernetes.io/serviceaccount/ca.crt` | Service account CA certificate path.                        |
| `K8S_AGENTS_IMAGE_PULL_SECRETS`   | no       | empty                                                  | Comma-separated image pull secrets for agent pods.          |
| `K8S_AGENTS_NODE_POOL`            | no       | empty                                                  | Pin agent session and tool-run pods to a node group: comma-separated `key=value[:Effect]`. Each entry becomes both a `nodeSelector` label and a matching toleration. Leave unset where no such node group exists, or every agent and tool pod stays Pending. |
| `K8S_IMAGE_PULL_POLICY`           | no       | `IfNotPresent`                                         | Pod image pull policy for a pinned image; an image with no tag or `latest` is always pulled. |
| `K8S_READY_TIMEOUT`               | no       | `60`                                                   | Seconds to wait for a pod to become Ready once its containers are created. |
| `K8S_IMAGE_PULL_TIMEOUT`          | no       | `240`                                                  | Seconds a new pod may spend pulling its image (a node's first pull of an agent image) before `K8S_READY_TIMEOUT` starts. Keep it under 300: the session's container start has 300 seconds in all. |
| `K8S_READY_INTERVAL`              | no       | `0.25`                                                 | Seconds between readiness polls.                            |
| `K8S_RUNTIME_REQUESTS_CPU`        | no       | `100m`                                                 | Agent pod CPU request.                                      |
| `K8S_RUNTIME_REQUESTS_MEMORY`     | no       | `512Mi`                                                | Agent pod memory request.                                   |
| `K8S_RUNTIME_LIMITS_CPU`          | no       | `1000m`                                                | Agent pod CPU limit.                                        |
| `K8S_RUNTIME_LIMITS_MEMORY`       | no       | `1Gi`                                                  | Agent pod memory limit.                                     |
| `K8S_RESTRICTED_AGENT_PODS`   | no       | `false`           | `true` applies the Pod Security *restricted* profile to agent pods: non-root, every capability dropped, RuntimeDefault seccomp. Requires agent images that run as a non-root user. Without it agent pods still run with no privilege escalation and no raw sockets. |
| `K8S_AGENT_USER_NAMESPACES`   | no       | `false`           | `true` runs agent and tool pods in a user namespace of their own (`hostUsers: false`): root in the container is an unprivileged user on the node, and installing packages works as before. Needs Kubernetes 1.33 or newer and nodes with Linux 6.3, containerd 2.0 and runc 1.2 or newer; on an older node the pods do not start. In such a pod `tar` run as root cannot unpack a file whose owner id is above 65535 without `--no-same-owner`. |
| `K8S_SERVICE_PORTS`               | no       | `7681,4040`                                            | Ports the agent pod's service exposes.                      |
| `K8S_WORKSPACE_DIR`               | no       | `/workspace`                                           | Workspace directory inside the pod.                         |
| `K8S_EKS_VPC_CIDR`                | no       | `10.10.0.0/16`                                         | Cluster VPC CIDR, allowed through the agent egress policy.   |
| `K8S_RUNTIME_BLOCKED_IPV4_CIDRS`  | no       | RFC1918 + CGNAT + link-local                           | IPv4 ranges agent pods may not reach.                       |
| `K8S_RUNTIME_BLOCKED_IPV6_CIDRS`  | no       | `fc00::/7,fe80::/10`                                   | IPv6 ranges agent pods may not reach.                       |
| `K8S_TRAEFIK_VERIFY_TLS`          | no       | `true`                                                 | Verifies the certificate of `TRAEFIK_HTTP_BASE` when the app probes a new session's route. Set `false` only when that points at a listener with a self-signed certificate (a probe that cannot verify waits out `K8S_READY_TIMEOUT` before the session starts). |
| `TRAEFIK_ENTRYPOINT`              | no       | `websecure`                                            | Traefik entrypoint agent routes are attached to.            |
| `TRAEFIK_AUTH_MIDDLEWARE`         | no       | `terminal-auth`                                        | Traefik middleware that authenticates agent routes.         |

## Coder integration

| Variable                           | Required | Default  | Purpose                                                                 |
| ---------------------------------- | -------- | -------- | ----------------------------------------------------------------------- |
| `CODER_AWAIT_BUILD_TIMEOUT`        | no       | `240`    | Seconds `await_build` polls a workspace build for.                      |
| `CODER_HEALTH_PROBE_ENABLED`       | no       | `true`   | `false` falls back to passive (agent-reported) health filtering. The reaper then cannot confirm a dead agent and stops deleting those workspaces, but still deletes ones whose last start or stop failed; `CODER_REAP_ENABLED=false` stops all deletion. |
| `CODER_HEALTH_PROBE_TIMEOUT`       | no       | `15`     | Seconds the active SSH health probe may take.                           |
| `CODER_HEALTH_LOAD_FACTOR`         | no       | `2.0`    | Reject a workspace when its 1-minute load average exceeds `cores × this`. |
| `CODER_UNHEALTHY_COOLDOWN_MINUTES` | no       | `30`     | How long a workspace stays out of the pool after failing a probe.       |
| `CODER_SSH_EXEC_INLINE_BYTES`      | no       | `262144` | Total response budget for one `coder_ssh_exec`; the rest is read back through the tool-result path. |
| `CODER_SSH_EXEC_CEILING_SECONDS`   | no       | `120`    | Wall-clock ceiling one `coder_ssh_exec` can reach regardless of its own timeout. Longer work must run detached. |
| `CODER_JOB_STATUS_TAIL_LINES`      | no       | `40`     | Log tail `coder_job_status` returns by default.                          |
| `CODER_REAP_ENABLED`               | no       | `true`   | `false` disables deletion of dead workspaces. The reaper only ever looks at workspaces the integration's token owns under its machine prefix, and does nothing for an integration without one; a workspace whose last start or stop failed is confirmed twice like a dead one, and one whose delete failed is left for an operator. It is the `coder_reap` feature flag's own ENV lock (its `env:` in `config/feature_flags.yml`), parsed like `FEATURE_<KEY>`: `on`, `true`, `1` and `off`, `false`, `0`, and any other value fails boot. Unset, the reaper can be paused at runtime from `/admin/feature_flags`; `FEATURE_CODER_REAP` wins when both are set. |
| `CODER_REAP_CONFIRMATION_MINUTES`  | no       | `10`     | How far apart the two "this box is dead" observations must be before a workspace is deleted. |
| `CODER_REAP_MAX_DELETIONS_PER_RUN` | no       | `3`      | Cap on deletions in one reaper sweep, however dead the pool looks.       |

A Coder integration's template and machine prefix are per-integration settings
stored on the integration row, not environment variables.

## CI gates

| Variable                         | Required | Default | Purpose                                                            |
| -------------------------------- | -------- | ------- | ------------------------------------------------------------------ |
| `GATES_TTL_HOURS`                | no       | `12`    | How long a pending CI gate may wait for a webhook before it is marked stale. |
| `GATES_RECONCILE_AFTER_MINUTES`  | no       | `10`    | Grace before the first provider probe, and the minimum gap between probes. |
| `GATES_RECONCILE_BATCH_SIZE`     | no       | `100`   | Gates probed per reconciliation sweep.                              |

## Interactive pages

Pages that run JavaScript, with a chat answered by a page agent and reviews
(docs/design/interactive-pages.md). The `pages` service serves them on a registrable
domain of their own; the app links to it and answers its internal calls. With
`PAGES_DOMAIN` or `PAGES_SIGNING_KEY` blank there are no interactive pages; with
both set, every project has them.

| Variable               | Required | Default | Purpose |
| ---------------------- | -------- | ------- | ------- |
| `PAGES_DOMAIN`         | no       | none (development: `pages.localhost:4006`) | The pages domain. Each page is served at `<id>.<domain>`. Never a subdomain of the app's domain. |
| `PAGES_SCHEME`         | no       | `https` (development: `http`) | The scheme of page links. `http` only with `PAGES_INSECURE=1` on the service, which takes its scheme from that. |
| `PAGES_INTERNAL_TOKEN` | with `PAGES_DOMAIN` | none (development: `dev-pages-internal-token`) | The bearer `pages` presents on its calls to `/api/v1/internal/pages/*`, which refuse every call while it is blank. Set the same value on both. |
| `PAGES_SIGNING_KEY`    | with `PAGES_DOMAIN` | none (development: `dev-pages-signing-key`) | The HMAC key of signed canvas URLs, access cookies and live app entries, shared with `pages`. 16 characters or more: the service refuses a shorter one (`openssl rand -hex 32`). |
| `PAGES_EXPIRY_DAYS`    | no       | `30`    | How many days a page is served when it was made without an expiry date of its own. |

The `pages` service has variables of its own (the app's URL, Redis, where it
reads page files from, its listen addresses and rate limit), listed in
[`pages/README.md`](https://github.com/AixleHQ/flow/blob/develop/pages/README.md).
Its `PAGES_DOMAIN`, `PAGES_INTERNAL_TOKEN` and `PAGES_SIGNING_KEY` must be the app's.
In development the `pages` compose profile
(`docker compose --profile pages up -d pages`) runs it with the app's defaults.

Two more settings decide whether a page works in full inside Flow:

- **`PAGES_APP_ORIGIN` on the service**: the app's origin, such as
  `https://flow.example.com`. The service lets only a page's own address and this
  origin frame the page's canvas and App tab. Unset, pages work at their own
  address, but Flow's page screen shows neither the canvas nor the App
  tab, so members can neither comment nor review there. The development profile
  sets it.
- **The App tab on Kubernetes.** The service proxies a page's App tab to its page
  agent's pod, on port 7700. The namespaces agent pods run in admit no ingress but
  Traefik's; the runtime adds the NetworkPolicy `runtime-allow-pages-app-ingress`
  to each, which admits pods labelled `app: pages` from the `K8S_NAMESPACE`
  namespace on TCP 7700. Run the `pages` deployment in that namespace with that
  label, or the App tab never reaches a page agent.

How people make and use pages is in the **Pages and reviews** guide.

## Git host integration

| Variable                       | Required | Default                       | Purpose                                                    |
| ------------------------------ | -------- | ----------------------------- | ---------------------------------------------------------- |
| `GITHUB_APP_ID`                | no       | unset                         | GitHub App ID.                                             |
| `GITHUB_APP_SLUG`              | no       | unset                         | The App's slug (used to build install URLs).               |
| `GITHUB_APP_PRIVATE_KEY`       | no       | unset                         | GitHub App private key, inline (multi-line PEM).           |
| `GITHUB_APP_PRIVATE_KEY_PATH`  | no       | unset                         | Path to the key file instead, for deployments that mount the PEM as a secret. Read only when the inline key is blank. |
| `GITHUB_WEBHOOK_SECRET`        | no       | unset                         | HMAC secret verifying `/webhooks/github`.                  |
| `GITHUB_APP_CLIENT_ID`         | no       | unset                         | The App's OAuth client id. With the secret below, users can connect their own GitHub account (Profile → Connected accounts). It does not turn on the installation check; that is `GITHUB_APP_VERIFY_INSTALLATION_OWNER`. |
| `GITHUB_APP_CLIENT_SECRET`     | no       | unset                         | The App's OAuth client secret, paired with `GITHUB_APP_CLIENT_ID`. |
| `GITHUB_APP_VERIFY_INSTALLATION_OWNER` | no | `false`                    | When `true` (and the client id and secret are set, and `https://<domain>/company/integrations/github_setup` is one of the App's Redirect URIs), an installation connects only for a user who can see it on GitHub — and then one GitHub organization can be connected to several companies. Off, an installation belongs to the first company that connects it. |
| `GITLAB_ENDPOINT`              | no       | `https://gitlab.com/api/v4`   | GitLab API base URL. Repositories clone from the same host. |
| `GITLAB_WEBHOOK_BASE_URL`      | no       | `<protocol>://<domain>`       | Where GitLab posts pipeline events (`/webhooks/gitlab` is appended). Set it only when the deployment's own domain is not reachable from GitLab (a tunnel in development). A loopback host registers no hooks, and neither does a private one unless `GITLAB_ENDPOINT` is itself on a private host. |
| `GITLAB_OAUTH_CLIENT_ID`       | no       | unset                         | Application ID of the deployment's GitLab OAuth app (scope `api`, redirect URI `<protocol>://<domain>/integrations/gitlab/oauth/callback`). With the secret, it turns on **Sign in with GitLab** in the Connect GitLab dialog: a group Owner signs in once and Flow creates a service account for the connection. |
| `GITLAB_OAUTH_CLIENT_SECRET`   | no       | unset                         | Secret of the deployment's GitLab OAuth app. |
| `GIT_CREDENTIALS_URL`                   | no       | `<internal base>/agents/git/credentials`       | Where the in-container git credential helper asks for a short-lived GitHub, GitLab or Bitbucket token. Never a public host: the request carries a per-session vending key. |

None of the `GITHUB_APP_*` variables is needed to connect GitHub: a project can
connect with a personal access token instead (stored encrypted per integration,
not an environment variable), which is the path a local deployment uses. The App
variables buy the production path — installation tokens scoped per repository,
and webhooks. Without them the connect dialog offers only the token path.

GitLab access uses a per-integration personal access token (stored encrypted,
not an environment variable). The GitLab webhook endpoint is verified with a
per-repository secret, also not an environment variable.

### Azure DevOps

One operator-owned multi-tenant Entra app registration per deployment (see
`docs/design/azure-devops-integration.md`). Customers do not register their own
app: their Entra administrator provisions a tenant-local service principal for
this client id. There is no enable flag — the feature is offered exactly when a
client id and one credential are present, or PAT mode is on.

| Variable                                | Required | Default                                        | Purpose                                                    |
| --------------------------------------- | -------- | ---------------------------------------------- | ---------------------------------------------------------- |
| `AZURE_DEVOPS_CLIENT_ID`                | no       | unset                                          | Client id of the deployment's Entra app registration (public). |
| `AZURE_DEVOPS_PRIVATE_KEY`              | no       | unset                                          | PEM private key of the certificate uploaded to that app — the production credential. Stays server-side. |
| `AZURE_DEVOPS_CERT_THUMBPRINT`          | no       | unset                                          | Thumbprint of that certificate.                            |
| `AZURE_DEVOPS_CLIENT_SECRET`            | no       | unset                                          | Client secret instead of the certificate — a setup/pilot alternative. Set exactly one of the two. |
| `AZURE_DEVOPS_CREDENTIAL_GENERATION`    | no       | `v1`                                           | Bump on every credential rotation: cached tokens minted under an older generation stop being served. |
| `AZURE_DEVOPS_PAT_MODE_ENABLED`         | no       | `false`                                        | `true` permits the PAT fallback identity, which acts as the token's owner and carries that person's upstream permissions. Opt-in per deployment. |
| `AZURE_DEVOPS_RESOURCE`                 | no       | `https://app.vssps.visualstudio.com/.default`  | OAuth resource for the client-credentials flow. Not a legacy ADAL value — do not "fix" it. |
| `AZURE_DEVOPS_LOGIN_HOST`               | no       | `https://login.microsoftonline.com`            | Entra token endpoint host; sovereign clouds use a different one. |
| `AZURE_DEVOPS_API_HOST`                 | no       | `https://dev.azure.com`                        | Azure DevOps API host.                                     |
| `AZURE_DEVOPS_WEBHOOK_BASE_URL`         | no       | `<protocol>://<domain>`                        | Where Azure posts Service Hook deliveries — the only inbound part of this integration. Set it only when the deployment's own domain is not reachable from Azure (a tunnel in development); a loopback or private host provisions no subscriptions at all. |
| `AZURE_DEVOPS_FEDERATION_AUDIENCE`      | no       | `api://AzureADTokenExchange`                   | Audience of the token a customer-owned Entra app exchanges (federated credential). Only a sovereign cloud uses another one. The issuer it is checked against, `<protocol>://<domain>/oidc/azure-devops`, needs no variable. |
| `AZURE_DEVOPS_GIT_CREDENTIALS_URL`      | no       | `<internal base>/azure/git/credentials`        | Where the in-container git credential helper asks for a short-lived token. Never a public host: the request carries a per-session vending key. |
| `AZURE_DEVOPS_TOKEN_REFRESH_SKEW`       | no       | `300`                                          | Seconds before the recorded expiry at which a cached token counts as spent. |
| `AZURE_DEVOPS_COMPLETION_POLL_INTERVAL` | no       | `1.0`                                          | Seconds between re-reads while confirming a pull-request completion (Azure merges asynchronously). |
| `AZURE_DEVOPS_OPEN_TIMEOUT`             | no       | `5`                                            | Connection open timeout, in seconds.                       |
| `AZURE_DEVOPS_READ_TIMEOUT`             | no       | `30`                                           | Response read timeout, in seconds.                         |

### Bitbucket Cloud

Bitbucket connects through the Aixle Flow Forge app installed on a workspace, or
with a workspace/project/repository access token or a scoped API token pasted
once (see `docs/user-guide/bitbucket.md` and `docs/operations/bitbucket-app.md`).
Token mode needs nothing here. App mode is offered exactly when the app id and
the environment id are set — there is no enable flag. Each
deployment registers its own Forge app: the app's remote endpoints point at one
deployment, and invocations are verified against its app id and environment.

| Variable                         | Required | Default | Purpose |
| -------------------------------- | -------- | ------- | ------- |
| `BITBUCKET_FORGE_APP_ID`         | no       | unset   | The Forge app id (`ari:cloud:ecosystem::app/<uuid>`). Invocations whose token is issued for another app are refused. |
| `BITBUCKET_FORGE_ENVIRONMENT_ID` | no       | unset   | The Forge environment whose installations this deployment serves. Invocations from any other environment of the same app are refused. |
| `BITBUCKET_FORGE_INSTALL_URL`    | no       | unset   | The app's sharing link from the Forge developer console, shown in the connect dialog. Optional: Forge shares only an app's production environment, so a staging deployment has none and its workspaces are installed with `forge install`; the dialog then tells people to ask the operator. |
| `BITBUCKET_FORGE_JWKS_URL`       | no       | `https://forge.cdn.prod.atlassian-dev.net/.well-known/jwks.json` | Keys that sign Forge invocation tokens. |
| `BITBUCKET_TOKEN_MIN_REMAINING`  | no       | `300`   | Seconds of life an app token must have left to be handed out. Forge pushes tokens and cannot be asked for one, so a token closer to expiry fails fast instead. |
| `BITBUCKET_MERGE_POLL_INTERVAL`  | no       | `1.0`   | Seconds between re-reads while confirming a merge Bitbucket accepted asynchronously. |
| `BITBUCKET_OPEN_TIMEOUT`         | no       | `5`     | Connection open timeout, in seconds. |
| `BITBUCKET_READ_TIMEOUT`         | no       | `30`    | Response read timeout, in seconds. |
| `BITBUCKET_OAUTH_CLIENT_ID`      | no       | unset   | Key of the deployment's Bitbucket OAuth client (Authorization code grant, callback `<protocol>://<domain>/oauth/callback`). With the secret, it turns on **Profile → Connected accounts → Bitbucket**, so people connect their own account and agents can act as them. A client has one callback URL, so each deployment registers its own. |
| `BITBUCKET_OAUTH_CLIENT_SECRET`  | no       | unset   | Secret of that OAuth client. |

### Jira

One Atlassian OAuth 2.0 (3LO) app per deployment, shared by every customer site
(see `docs/user-guide/jira.md`). Optional: without it Jira connects with a
customer's service account only, which needs nothing here.

| Variable                    | Required | Default                 | Purpose |
| --------------------------- | -------- | ----------------------- | ------- |
| `JIRA_OAUTH_CLIENT_ID`      | no       | unset                   | Client id of the deployment's Atlassian app. With the secret, it turns on connecting with an Atlassian account. |
| `JIRA_OAUTH_CLIENT_SECRET`  | no       | unset                   | The app's secret. It also verifies the JWT on the app's webhook deliveries. |
| `JIRA_WEBHOOK_BASE_URL`     | no       | `<protocol>://<domain>` | Where Jira posts webhooks. Set it only when the deployment's domain is not reachable from Atlassian (a tunnel in development); a loopback or private host registers no webhooks. |

### Linear

One Linear OAuth app per deployment, installed by each workspace with
`actor=app` (see `docs/user-guide/linear.md`). Optional: without it Linear
connects with a personal API key only, which needs nothing here.

| Variable                     | Required | Default                 | Purpose |
| ---------------------------- | -------- | ----------------------- | ------- |
| `LINEAR_OAUTH_CLIENT_ID`     | no       | unset                   | Client id of the deployment's Linear app. With the secret, it turns on connecting with the app. |
| `LINEAR_OAUTH_CLIENT_SECRET` | no       | unset                   | The app's secret. |
| `LINEAR_WEBHOOK_SECRET`      | no       | unset                   | The signing secret of the app's webhook (`/webhooks/trackers/app/linear`). Without it every delivery to that URL is refused. |
| `LINEAR_WEBHOOK_BASE_URL`    | no       | `<protocol>://<domain>` | Where API-key connections' webhooks point. Set it only when the deployment's domain is not reachable from Linear (a tunnel in development); a loopback or private host registers no webhooks. |

### YouTrack

YouTrack connects through the Aixle Flow app from JetBrains Marketplace and needs
nothing on the deployment (see `docs/user-guide/youtrack.md`). The app's
pairing endpoints (`/integrations/youtrack/pairings…`) answer CORS for any
origin without credentials, because the app calls them from a sandboxed widget.

| Variable                    | Required | Default                 | Purpose |
| --------------------------- | -------- | ----------------------- | ------- |
| `YOUTRACK_WEBHOOK_BASE_URL` | no       | `<protocol>://<domain>` | The base of the event addresses Flow hands to the Aixle Flow app. Set it only when the deployment's domain is not reachable from the YouTrack server (a private zone, a tunnel in development). |
| `YOUTRACK_TRUSTED_HOSTS`    | no       | unset                   | Self-hosted YouTrack hosts that resolve to a private address and may still be called, comma-separated. Every other host must resolve to a public address. |

## Aixle Insights

Forwards what the agents of switched-on projects report over OpenTelemetry — usage,
prompts, replies and tool calls — to an Aixle Insights organization
(`docs/design/insights-otlp-relay.md`). Those projects' agents send their full telemetry
(`docs/design/agent-telemetry.md`). Insights registers
the deployment and hands over its id and secret out of band; the integration is hidden
until all three variables are set. The secret is accepted by Insights only to redeem an
owner's pairing code; each connection then gets its own secret, stored encrypted.

| Variable                     | Required | Default | Purpose |
| ---------------------------- | -------- | ------- | ------- |
| `INSIGHTS_URL`               | no       | unset   | The Insights API host (not its OTLP collector). |
| `INSIGHTS_DEPLOYMENT_ID`     | no       | unset   | This deployment's id, issued by Insights. |
| `INSIGHTS_DEPLOYMENT_SECRET` | no       | unset   | This deployment's secret, issued by Insights. Rotated by Insights on request; two are valid for a day during the switch. |

## Model suggestions

**Suggest models** in the workflow builder rates each step's text with Jev, a classification model
from TypeSafe, and suggests per runtime the cheapest model that is enough. Each step's text —
instructions, persona, sub-steps, and the names and descriptions of its tools, skills and MCP
servers — is sent to TypeSafe's API; ratings are cached for 30 days. With the key unset the button
is not shown.

| Variable      | Required | Default | Purpose |
| ------------- | -------- | ------- | ------- |
| `JEV_API_KEY` | no       | unset   | TypeSafe API key for Jev (`console.typesafe.ai`). |

## Auth & OAuth providers

| Variable                     | Required | Default            | Purpose                                                      |
| ---------------------------- | -------- | ------------------ | ------------------------------------------------------------ |
| `GOOGLE_CLIENT_ID`           | no       | unset              | Google SSO client ID.                                        |
| `GOOGLE_CLIENT_SECRET`       | no       | unset              | Google SSO client secret.                                     |
| `SUPER_ADMIN_EMAIL`          | no       | `admin@operator.example` | The super admin `db/seeds.rb` creates (development and test only). |
| `MICROSOFT_CLIENT_ID`        | no       | unset              | Microsoft/Entra app registration client ID. A multi-tenant registration: one per deployment, any customer tenant. Domain auto-join trusts only an address its tenant shows it owns, so add the `upn` (or `xms_edov`) optional claim to the ID token; without it Microsoft sign-ins create accounts but join nobody. |
| `MICROSOFT_PRIVATE_KEY`      | no       | unset              | PEM private key of a certificate uploaded to that registration. When set, the app authenticates with a signed certificate assertion and `MICROSOFT_CLIENT_SECRET` is ignored. |
| `MICROSOFT_CERT_THUMBPRINT`  | no       | unset              | That certificate's SHA-1 thumbprint, as the Entra portal shows it. |
| `MICROSOFT_CLIENT_SECRET`    | no       | unset              | A client secret instead of the certificate. Used only when no private key is set. |
| `MICROSOFT_TENANT_ID`        | no       | `common`           | Which Entra directory to accept. `common` accepts any work or school tenant; a GUID restricts sign-in to that one. |
| `AUTH_ENABLED_KINDS`         | no       | unset              | Comma-separated allowlist narrowing which sign-in methods this deployment offers. Availability is already derived from which credentials are present, so this only ever offers LESS — an installation with no Microsoft credentials never offers Microsoft however this is set. |
| `ADMIN_PASSWORD`             | no       | unset              | First-boot bootstrap password for that admin.                  |
| `SESSION_IDLE_TIMEOUT_HOURS` | no       | `336` (14 days)    | A browser sign-in unused for this long is ended; the person signs in again. |
| `SESSION_MAX_AGE_HOURS`      | no       | `720` (30 days)    | A browser sign-in is ended this long after it began, however much it is used. |
| `SLACK_CLIENT_ID`            | no       | unset              | Slack app client ID — one app per deployment, multi-workspace via OAuth. Without it and `SLACK_CLIENT_SECRET`, projects are not offered Slack. |
| `SLACK_CLIENT_SECRET`        | no       | unset              | Slack app client secret.                                      |
| `SLACK_SIGNING_SECRET`       | no       | unset              | Verifies the Slack event payloads posted to `/webhooks/slack/events`. |
| `SLACK_SCOPES`               | no       | `app_mentions:read,channels:history,groups:history,channels:read,groups:read,users:read,files:read,files:write,chat:write,commands` | Bot scopes requested at install time. |
| `TEAMS_APP_ID`               | no       | `MICROSOFT_CLIENT_ID` | The Entra application (client) id of the deployment's Teams bot. |
| `TEAMS_HOME_TENANT_ID`       | no       | unset              | The tenant the bot's app registration and Azure Bot live in. Without it projects are not offered Microsoft Teams. |
| `TEAMS_PRIVATE_KEY`          | no       | `MICROSOFT_PRIVATE_KEY` | PEM private key of the bot's certificate.                    |
| `TEAMS_CERT_THUMBPRINT`      | no       | `MICROSOFT_CERT_THUMBPRINT` | SHA-1 thumbprint (hex) of that certificate.             |
| `TEAMS_CLIENT_SECRET`        | no       | unset              | A client secret instead of the certificate, for development only. |
| `TEAMS_ALLOWED_TENANT_IDS`   | no       | unset              | Comma-separated Microsoft 365 organizations that may connect. Unset, any organization's administrator may. |
| `TEAMS_CLOUD`                | no       | `public`           | The Microsoft cloud the bot talks to. Only `public` is supported. |
| `SENTRY_OAUTH_CLIENT_ID`     | no       | unset              | Client ID of the Sentry OAuth app users connect their org with. |
| `SENTRY_OAUTH_CLIENT_SECRET` | no       | unset              | Its client secret.                                            |
| `RAILWAY_OAUTH_CLIENT_ID`    | no       | unset              | Client ID of the Railway OAuth app.                           |
| `RAILWAY_OAUTH_CLIENT_SECRET` | no      | unset              | Its client secret.                                            |

## Mail

| Variable                | Required | Default | Purpose                              |
| ----------------------- | -------- | ------- | ------------------------------------ |
| `MAILER_ADDRESS`        | no       | unset   | SMTP server hostname.                |
| `MAILER_PORT`           | no       | unset   | SMTP port.                           |
| `MAILER_USERNAME`       | no       | unset   | SMTP username.                       |
| `MAILER_PASSWORD`       | no       | unset   | SMTP password.                       |
| `MAILER_AUTHENTICATION` | no       | `plain` | SMTP auth mechanism.                 |
| `SUPPORT_EMAIL`         | no       | `support@aixle.com` | The address a person is told to write to when their workspace is pending deletion: on the sign-in page and in the email its owners get. |

## Inbound email

Email triggers (`docs/user-guide/email-triggers.md`) need a domain to receive on
and one way for mail to reach Flow: Amazon SES, or your own mail server posting
each message. Without `INBOUND_EMAIL_DOMAIN` the **Email** trigger type is
greyed out and nothing reads the inbound queue. Agents' replies and failure
emails go out over SMTP.

| Variable                            | Required | Default | Purpose |
| ----------------------------------- | -------- | ------- | ------- |
| `INBOUND_EMAIL_DOMAIN`              | no       | unset   | The domain trigger addresses live on, such as `in.flow.example.com`. Its MX record points at the ingress below. Unset, the Email trigger type is greyed out. |
| `INBOUND_EMAIL_INGRESS`             | no       | `ses`   | How mail reaches Flow: `ses` (Amazon SES, through S3 and an SQS queue) or `raw` (your mail server posts each message to `/webhooks/email/raw`). |
| `INBOUND_EMAIL_QUEUE_URL`           | no       | unset   | `ses`: the SQS queue SES's notifications arrive in. Flow takes the region from the URL and reads the bucket in the same region. |
| `INBOUND_EMAIL_BUCKET`              | no       | unset   | `ses`: the S3 bucket SES stores each message in. |
| `INBOUND_EMAIL_RAW_TOKEN`           | no       | unset   | `raw`: the token your mail server sends as `Authorization: Bearer`. Unset, `/webhooks/email/raw` answers 404. |
| `INBOUND_EMAIL_TRUSTED_AUTHSERV_ID` | no       | unset   | `raw`: the authserv-id your own mail server writes in its `Authentication-Results` header, the only such header Flow believes. Unset, no sender is authenticated. |
| `EMAIL_REPLY_SMTP_ADDRESS`          | no       | unset   | SMTP server for agents' replies and failure emails. Unset, they go through the `MAILER_*` server, and the three below are not read. |
| `EMAIL_REPLY_SMTP_PORT`             | no       | unset   | Its port. |
| `EMAIL_REPLY_SMTP_USERNAME`         | no       | unset   | Its username. |
| `EMAIL_REPLY_SMTP_PASSWORD`         | no       | unset   | Its password. |
| `EMAIL_REPLY_CONFIGURATION_SET`     | no       | unset   | An SES configuration set named on every reply (`X-SES-CONFIGURATION-SET`). Its events tell Flow which replies bounced or were marked as spam. |

### Receiving through Amazon SES

1. Verify the domain as an SES identity in a region that receives email, and
   point the domain's MX record at it: `10 inbound-smtp.<region>.amazonaws.com`.
2. Create the bucket for the messages: private, encrypted, with a bucket policy
   that lets `ses.amazonaws.com` write to it for your account only
   (`aws:SourceAccount`, `aws:SourceArn`), and a lifecycle rule that deletes
   messages after 30 days.
3. Create an SNS topic, and an SQS queue subscribed to it with raw message
   delivery on. Give the queue a dead-letter queue.
4. Add a receipt rule for the domain with spam and virus scanning on, and an S3
   action that stores each message in the bucket and notifies the topic. Only
   one receipt rule set can be active per account and region, so deployments
   that share an account add their rules to the same set.
5. Set `INBOUND_EMAIL_INGRESS=ses`, `INBOUND_EMAIL_QUEUE_URL` and
   `INBOUND_EMAIL_BUCKET`. The app reads both with the AWS identity it runs
   under, which needs `sqs:ReceiveMessage`, `sqs:DeleteMessage` and
   `sqs:ChangeMessageVisibility` on the queue and `s3:GetObject` on the bucket.

Each notification carries SES's spam, virus, SPF, DKIM and DMARC verdicts, so
senders are authenticated with no further setting.

To learn which replies bounced or were marked as spam, Flow needs SES's events
for them: send replies through SES, and set `EMAIL_REPLY_CONFIGURATION_SET` to a
configuration set whose event destination (bounce, complaint, delivery) is an
SNS topic subscribed to the same queue. Without those events, replies are never
paused for bounces or complaints.

### Receiving raw MIME from your own mail server

With `INBOUND_EMAIL_INGRESS=raw`, your mail server posts each message for the
domain to Flow, exactly as it arrived:

```
POST https://<host>/webhooks/email/raw
Authorization: Bearer <INBOUND_EMAIL_RAW_TOKEN>
Content-Type: message/rfc822
X-Envelope-To: k7f3q9m2xa4tb8wd@in.flow.example.com

<the message>
```

`X-Envelope-To` holds the envelope recipients, comma-separated. Without it Flow
reads the recipients from the `To` and `Cc` headers, which miss Bcc. Flow
answers `202` once the message is stored, `401` for a wrong token, `413` above
40 MB, and `404` unless `INBOUND_EMAIL_DOMAIN`, `INBOUND_EMAIL_RAW_TOKEN` and
`INBOUND_EMAIL_INGRESS=raw` are all set.

With Postfix, a `pipe` transport hands each message to curl:

```
# main.cf
relay_domains = in.flow.example.com
transport_maps = hash:/etc/postfix/transport
flow_destination_recipient_limit = 1
message_size_limit = 41943040

# /etc/postfix/transport (then run: postmap /etc/postfix/transport)
in.flow.example.com  flow:

# master.cf
flow  unix  -  n  n  -  -  pipe
  flags=R user=flowmail argv=/usr/local/bin/flow-email ${recipient}
```

```sh
#!/bin/sh
# /usr/local/bin/flow-email. Exit 75 (EX_TEMPFAIL) makes Postfix keep the message and retry.
curl --silent --show-error --fail --max-time 60 \
  -H "Authorization: Bearer $(cat /etc/flow-email/token)" \
  -H "Content-Type: message/rfc822" \
  -H "X-Envelope-To: $1" \
  --data-binary @- \
  https://flow.example.com/webhooks/email/raw || exit 75
```

`flow_destination_recipient_limit = 1` runs the script once per recipient, and
`flags=R` adds the `Return-Path` header Flow uses to recognize bounces.

**Authenticated senders.** Flow believes an `Authentication-Results` header only
when its authserv-id equals `INBOUND_EMAIL_TRUSTED_AUTHSERV_ID`. Have your
server check DKIM and DMARC (OpenDKIM and OpenDMARC, or rspamd) and add that
header, and have it remove any header with the same authserv-id that arrives
with the mail: a sender could otherwise write one. Without a trusted header no
sender is authenticated: triggers open to **Anyone** still run, but a sender
list lets nobody in, and no reply or failure email is sent.

Flow scans nothing itself on this path: drops for spam or a virus come only from
SES's verdicts. Filter on your server before posting.

### Replies

A reply is sent from the trigger's address, so the SMTP server has to be allowed
to send for `INBOUND_EMAIL_DOMAIN`: with SES, a verified identity for that
domain in the sending region; elsewhere, SPF and DKIM for it. An installation
with one SMTP server sets no `EMAIL_REPLY_*` and sends replies through
`MAILER_*`. A separate account, such as another SES region, keeps complaints
about agents' replies from pausing or suppressing the installation's own mail:
sign-in codes and invitations.

## In-app feedback

**Send feedback** in the user menu delivers each message to every destination
configured here; with none configured the item is not shown. The sender's name,
email, company, the page they were on and the release go with the message, and
so do the files sent with it (up to five, 20 MB each): in the same Slack post,
and as attachments on the board card.

The Slack channel also hears of every new company: its name, id, domain, who
created it and when, and how — a self-serve signup, an AWS Marketplace signup or
the admin. Where we host, it also hears when a company starts paying — a card
through Stripe Checkout, or a subscription AWS Marketplace confirmed — with who
paid, the billing email typed on Stripe's page and how long the company has been
with us; and when a paying company's number of workers changes, from what to
what, who changed it (an owner in Settings or an operator in the admin) and how
many workers every paying company runs between them. A company on the trial or
managed by Aixle pays nothing, so its worker changes are not posted. With the
two Slack variables unset nothing is posted. A post that fails is retried and
then logged; the change it reports stands regardless.

| Variable                      | Required | Default | Purpose |
| ----------------------------- | -------- | ------- | ------- |
| `FEEDBACK_SLACK_BOT_TOKEN`    | no       | unset   | Bot token (`xoxb-…`) of a Slack app with the `chat:write` and `files:write` scopes. An incoming webhook will not do: it cannot carry files. Set together with `FEEDBACK_SLACK_CHANNEL_ID`. |
| `FEEDBACK_SLACK_CHANNEL_ID`   | no       | unset   | The channel the bot posts to, by id (`C…`). The bot has to be a member: invite it to a private channel, or every delivery is refused with `not_in_channel`. |
| `FEEDBACK_BOARD_PROJECT_ID`   | no       | unset   | Project that gets a task per message, tagged `feedback`. Set together with `FEEDBACK_BOARD_COLUMN_ID`. |
| `FEEDBACK_BOARD_COLUMN_ID`    | no       | unset   | The column of that project the tasks are created in. A column of another project fails each delivery rather than guessing. |

## Storage (S3)

| Variable                | Required | Default | Purpose                                         |
| ----------------------- | -------- | ------- | ----------------------------------------------- |
| `AWS_ACCESS_KEY_ID`     | no       | unset   | S3-compatible access key.                       |
| `AWS_SECRET_ACCESS_KEY` | no       | unset   | S3 secret.                                      |
| `AWS_DEFAULT_REGION`    | no       | `fake`  | S3 region.                                      |
| `AWS_S3_BUCKET`         | yes (deployed) | `fake` (development, test) | Bucket used for uploads and asset storage. A deployed environment refuses to boot without it. |

## Observability

| Variable                      | Required | Default                      | Purpose                                                    |
| ----------------------------- | -------- | ---------------------------- | ---------------------------------------------------------- |
| `SENTRY_RAILS_DSN`            | no       | unset                        | Sentry DSN for the Rails app.                              |
| `SENTRY_FRONTEND_DSN`         | no       | unset                        | Sentry DSN for the React frontend (public by design).      |
| `SENTRY_TEMPORAL_DSN`         | no       | unset                        | Sentry DSN for the Temporal worker.                        |
| `SENTRY_TRACES_SAMPLE_RATE`   | no       | `1.0`                        | Share of requests (web) and activities (worker) traced; the OTLP ingest route is never traced. |
| `POSTHOG_KEY`                 | no       | unset                        | PostHog project API key for product analytics (public by design). Read only where `DEPLOYMENT_MODE` is the hosted product; unset sends nothing, from the browser or the server. |
| `POSTHOG_HOST`                | no       | `https://us.i.posthog.com`   | PostHog ingest host. |
| `POSTHOG_INTERNAL_DOMAINS`    | no       | `acmeorbit.com`              | Comma-separated email domains of test tenants; their events carry `internal_company=true`. |
| `POSTHOG_ENABLE_IN_DEV`       | no       | unset                        | `1` lets a development server send to `POSTHOG_KEY`; otherwise development never sends. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | no       | `http://otlp-ingest:4318`    | Base OTLP endpoint handed to agent containers, which append their own signal paths. No OpenTelemetry SDK runs in this app. |

**Frontend source maps** are a build input, not a runtime variable. Build the image with a `SENTRY_AUTH_TOKEN` build secret and the `SENTRY_ORG` and `SENTRY_PROJECT` build arguments (`docker build --target production --secret id=SENTRY_AUTH_TOKEN,env=SENTRY_AUTH_TOKEN --build-arg SENTRY_ORG=… --build-arg SENTRY_PROJECT=… .`), and the frontend's source maps are uploaded to that Sentry project, so its frontend stack traces show the original source. A Sentry organization token (scope `org:ci`) is enough. The image never contains the maps, and without the secret nothing is uploaded.

## Catalogs & limits

| Variable                       | Required | Default                | Purpose                                                       |
| ------------------------------ | -------- | ---------------------- | ------------------------------------------------------------- |
| `MCP_REGISTRY_BASE_URL`        | no       | official MCP registry  | Point the connector catalog at a private subregistry implementing the same API. |
| `GITHUB_PUBLIC_READ_TOKEN`     | no       | unset                  | Raises the `api.github.com` limit from 60 to 5,000 requests/hour for the paths that read public repositories: the skills catalog, BMAD module installs, the template catalog, and checking a public repository you attach. The anonymous 60/hour is per source IP, so every agent container shares one budget. Needs no scopes; never use a tenant installation token. |
| `URL_SAFETY_TRUSTED_HOSTS`     | no       | empty                  | Comma-separated public hostnames allowed to resolve to a private IP (split-horizon DNS for our own staging hosts). Only the Coder integration reads it — its URL check, API calls and `coder ssh`; every other URL check (MCP servers, OAuth endpoints, identity providers) ignores it. |
| `TOOL_RESULTS_RETENTION_DAYS`  | no       | `30`                   | How long a tool result's stored payload is kept.               |
| `CONTEXT_TOKEN_BUDGET`         | no       | `6000`                 | Token budget for rendered prompt context.                      |

## Feature flags

Flags are declared in `config/feature_flags.yml`; a variable only locks a flag
declared there. A flag may also name one variable of its own (`env:`), parsed
the same way, as `coder_reap` does with `CODER_REAP_ENABLED`; `FEATURE_<KEY>`
wins when both are set. Read once at boot, so a change needs a restart.

| Variable                         | Required | Default | Purpose                                                     |
| -------------------------------- | -------- | ------- | ----------------------------------------------------------- |
| `FEATURE_<KEY>`                  | no       | unset   | Locks the declared flag `<key>` (upper-cased, e.g. `FEATURE_BOARD_AI_SUMMARY` for `board_ai_summary`) on or off, over every company override and admin value. `on`, `true`, `1` and `off`, `false`, `0`, case-insensitive; empty is unset. Any other value fails boot naming the variable. A variable for a flag nobody declares is ignored with one warning at boot (logged and sent to Sentry), so removing a flag never needs an infra change first. |

## Docs explorer

| Variable        | Required | Default | Purpose                                                 |
| --------------- | -------- | ------- | ------------------------------------------------------- |
| `DOCS_LOGIN`    | no       | unset   | Basic-auth username for `/api-docs` (outside development). With it or the password unset, `/api-docs` admits nobody. |
| `DOCS_PASSWORD` | no       | unset   | Basic-auth password for `/api-docs`.                    |

## Development, test and CI

| Variable                    | Required | Default                    | Purpose                                                     |
| --------------------------- | -------- | -------------------------- | ----------------------------------------------------------- |
| `CI`                        | no       | unset                      | Marks a CI run: eager loading in test, slower frontend timeouts. |
| `SKIP_COVERAGE`             | no       | unset                      | `1` disables SimpleCov instrumentation.                     |
| `COVERAGE_MIN`              | no       | unset                      | Coverage floor for the run; set by the `make` check targets. |
| `PARALLEL_WORKERS`          | no       | number of processors       | `1` forces a serial test run.                               |
| `CHROMIUM_PATH`             | no       | `/usr/bin/chromium`        | Browser binary for system tests.                            |
| `ACTION_CABLE_URL`          | no       | `ws://localhost:$PORT/cable` | Cable URL in development (`PORT` defaults to 4000).        |
| `VITE_RUBY_PORT`            | no       | `4001`                     | Port the Vite dev server binds to; Compose publishes the same one. |
| `SEED_COMPANY_SLUG`         | no       | `demo`                     | Company slug `db/seeds.rb` creates (development and test only — deployed environments never seed). |
| `SEED_COMPANY_NAME`         | no       | `Demo Company`             | Its display name.                                           |
| `SEED_COMPANY_EMAIL_DOMAIN` | no       | `example.com`              | Email domain seeded users get.                              |
| `SEED_COMPANY_ADMIN_EMAIL`  | no       | derived                    | Seeded admin's email address.                               |

## Catalog seed

Both catalogs are local mirrors filled by weekly sweeps, so a deployment that has
never run one would open the Connectors and Skills pages on an empty grid. To avoid
that, the curated entries (`Connector::FEATURED`, `CatalogSkill::FEATURED`) are
committed to the repo as `db/seeds/catalog/*.json` and loaded at boot — no network,
no token, no Temporal worker. The sweeps fill in the rest of the catalog later, and
never overwrite a mirrored row with the committed copy.

- `bin/docker-entrypoint` (the Compose entrypoint) runs `rails catalog:featured:load`
  after `db:prepare`. Nothing to configure.
- A deployment that does **not** use that entrypoint — Kubernetes, or any image
  started straight on `bundle exec puma` — should run `rails catalog:featured:load`
  wherever it runs migrations. The task is idempotent and safe to run on every deploy.
- After editing either `FEATURED` list, regenerate the files with
  `rails catalog:featured:dump` against a database whose mirror is already synced,
  and commit the result. A test fails if the two drift apart.

The Skills.sh registry needs no key: its v1 API authenticates with Vercel OIDC
only, so the catalog is browsed through the local mirror instead.

## Removed variables

These were read by nothing (or by a key nothing read) and have been deleted.
Setting them now has no effect, so they can be dropped from ConfigMaps, compose
files and CI build args:

- AUTHOR_NAME, AUTHOR_EMAIL — fed a settings key no code consulted. Agent
  commit identity does not come from here.
- RAILS_PORT — a second name for PORT that nothing read.
- TEMPORAL_UI_URL, REDIS_UI_URL, TRAEFIK_DASHBOARD_URL — no admin link ever
  consumed them.
- TRAEFIK_CORS_ORIGINS — CORS is not configured from a setting.
- OTEL_EXPORTER_OTLP_METRICS_ENDPOINT, OTEL_EXPORTER_OTLP_LOGS_ENDPOINT — only
  OTEL_EXPORTER_OTLP_ENDPOINT is read now; the one reader of the metrics
  endpoint stripped the signal suffix back off to recover the base.
- CODER_DEFAULT_TEMPLATE, CODER_MACHINE_PREFIX — both are per-integration
  columns, read straight off the integration row with no settings fallback.
- MAX_FILE_SIZE — read by nothing; upload limits come from the uploaders.
- ENVIRONMENT — a stray CI-only variable nothing read.
- FEATURE_FLAGS_REFRESH_INTERVAL, FEATURE_FLAGS_MAX_STALENESS — flag values are
  now read through the Rails cache with a fixed 10-second TTL, and an admin
  change drops the cached values at once. Left set, they are reported at boot
  as `FEATURE_*` variables no flag declares.
- SESSION_CONCURRENCY_LIMIT — a session ceiling for the whole installation. A
  project's limit is a reservation drawn from its company's own limit, which
  is set in the admin.
- SESSION_USER_CONCURRENCY_DEFAULT — sessions started outside a project are
  not queued, so there is no per-user default.
