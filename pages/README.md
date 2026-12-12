# pages

The Go service that serves interactive pages (`docs/design/interactive-pages.md` §6.2). It
answers every host of the pages domain, a registrable domain of its own:

| Host | What it serves |
|---|---|
| `<id>.<domain>` | The shell: password gate, canvas frame, chat, review panel, App tab, and the `/_flow/*` API the shell calls |
| `<id>-c.<domain>` | The canvas: a version's files, served from storage only behind a signed URL, with the comment toolkit (`/_flow/canvas.js`) injected into HTML |
| `<id>-app.<domain>` | The live app: a reverse proxy (WebSockets included) to the page agent's port, entered through a signed entry URL that lives two minutes; it answers only requests its own origin makes |

Page state, chat, reviews and the app's address come from the app's internal API
(`/api/v1/internal/pages/<id>`, bearer `PAGES_INTERNAL_TOKEN`). Live updates arrive on
Redis (`<prefix>:pages:events:<id>`) and reach the browser as Server-Sent Events. Signed
canvas URLs, access cookies and app entries are HMAC-SHA256 under `PAGES_SIGNING_KEY`, the
same key the app signs with (`app/services/pages/urls.rb`); change both or neither.

## Configuration

| Variable | Default | |
|---|---|---|
| `PAGES_DOMAIN` | required | The pages domain, `host[:port]`, e.g. `aixle.page` |
| `PAGES_RAILS_URL` | required | The app's base URL for the internal API |
| `PAGES_INTERNAL_TOKEN` | required | Bearer on every call to the app |
| `PAGES_SIGNING_KEY` | required | HMAC key shared with the app, 16 characters or more |
| `PAGES_REDIS_URL` | required | `redis://` or `rediss://`: events and the flood guard |
| `PAGES_REDIS_CHANNEL_PREFIX` | none | Action Cable's channel prefix, `aixle_<RAILS_ENV>` (`config/cable.yml`); joined as `<prefix>:pages:events:<id>`. A wrong one leaves pages without live updates |
| `PAGES_APP_ORIGIN` | none | The app's origin, allowed to frame the page, its canvas and its app (Flow's page and review screens); unset, nobody frames the page, and only the page itself frames its canvas and app |
| `PAGES_STORAGE` | required | `dir` or `s3` |
| `PAGES_STORAGE_DIR` | | With `dir`: the directory that holds `pages/<id>/v/<n>/…` |
| `PAGES_S3_BUCKET`, `PAGES_S3_REGION` | | With `s3`; credentials from the default chain (IRSA) |
| `PAGES_S3_PREFIX` | none | Key prefix, e.g. `store` for the app's Shrine store |
| `PAGES_S3_ENDPOINT` | none | An S3-compatible endpoint (path-style) |
| `PAGES_LISTEN` | `:8080` | The pages domain |
| `PAGES_ADMIN_LISTEN` | `:9090` | `/healthz`, `/readyz`; never routed by the ingress |
| `PAGES_INSECURE` | `false` | Plain http and cookies without `Secure`/`__Host-` (the app cookie keeps `Secure` on a `*.localhost` host, where Flow frames it from another site): development only |
| `PAGES_TRUST_PROXY` | `false` | Take the client address from `X-Forwarded-For`: its rightmost hop outside the private ranges, the one the load balancer appended |
| `PAGES_RATE_PER_MIN` | `300` | Requests per minute per client address, on the shell, the canvas and the app origins counted apart |
| `PAGES_ABUSE_EMAIL` | none | The Report link's address; unset shows no link |

## Development

`docker compose --profile pages up -d pages` serves `http://<id>.pages.localhost:4006`
with the app's development defaults (see `.env.example`).

There is no Go on the host; run it in Docker:

```sh
docker run --rm -v "$PWD/pages:/src" -w /src -v pages-gomod:/go/pkg/mod golang:1.27.5 \
  sh -c 'gofmt -l . && go vet ./... && go test -race ./...'
docker build pages
```
