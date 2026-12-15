# Releasing

Aixle Flow is released as `vX.Y.Z` tags on `develop`, following
[Semantic Versioning](https://semver.org/) from **1.0.0**. A tag is the only thing that
publishes images; a merge to `develop` publishes nothing. The runner, `aixle-runner`, is
released on its own `runner-vX.Y.Z` tags ([Releasing the runner](#releasing-the-runner)).

## What a version number promises

The contract is what a self-hosted deployment depends on: configuration, the database,
the HTTP and MCP APIs, and the runtimes it can launch.

| Bump | When |
| --- | --- |
| **Major** (`2.0.0`) | An upgrade needs an operator's hand: a configuration variable renamed or removed without a fallback, a migration that cannot run unattended, a breaking change to the REST or MCP API, a runtime removed. The changelog entry says what to do. |
| **Minor** (`1.1.0`) | New features, new runtimes, new configuration with a working default, deprecations. |
| **Patch** (`1.0.1`) | Fixes, and raised CLI pins in `config/agent_runtimes.json` — a vendor's CLI update ships as a patch release. |

Pre-releases (`v1.1.0-rc.1`) exist for trying a release on staging first. They publish
their own image tags only, never `latest`, and get no changelog section: their GitHub
Release (marked pre-release) shows `[Unreleased]` as of the tagged commit. Tag them
straight from `develop`, without a changelog PR.

## What a release publishes

Pushing `vX.Y.Z` runs two workflows:

- **`images.yml`** publishes every image — `flow-web`, `flow-otlp-ingest`,
  `flow-runner-relay`, `flow-pages`, `flow-agent-base-core` and one `flow-<image>` per entry in
  `config/agent_runtimes.json` — to `ghcr.io/aixlehq` as `X.Y.Z`, plus `X.Y`, `X` and
  `latest` for a stable release. Each is one image for `linux/amd64` and `linux/arm64`
  (an agent runtime whose `platforms` in the registry is amd64 only excepted). The web
  image and the agent base image are built natively on an arm64 runner for arm64, and
  each image's two builds are tagged together last (`Publish Web`, `Publish Agent Base`),
  so its tags appear only once both builds have passed. The agent runtime images build
  on the published agent base, with their arm64 half under QEMU.
  The web image carries `APP_VERSION=X.Y.Z` (the Sentry release) and
  `AGENT_IMAGE_TAG=X.Y.Z`, so it launches the agent images built with it. A deployment
  that pins `flow-web:X.Y.Z` therefore runs one version end to end.
  The web build also uploads the frontend's source maps to Sentry under that release,
  so a browser error's stack trace reads as source ([Frontend source maps](#frontend-source-maps)).
- **`release.yml`** checks that the tag is on `develop` and creates the GitHub Release,
  whose notes are the `[X.Y.Z]` section of `CHANGELOG.md`, the image list, and the PRs
  merged since the previous tag.

## Cutting a release

1. **Changelog PR.** On a branch off `develop`, run
   `docker compose exec -T web bin/changelog release X.Y.Z`. It moves everything under
   `[Unreleased]` into a dated `[X.Y.Z]` section and updates the compare links. Read the
   section as a user would — it is the release announcement — then open the PR as
   `chore(release): X.Y.Z`. Once an installation runs the release, everyone on it gets an
   Inbox item listing the first sentence of each entry that has a product area
   ([design/notifications.md](../design/notifications.md) §14).
2. **Merge it**, after CI is green.
3. **Tag the merge commit** and push the tag:

   ```bash
   git fetch origin develop
   git tag -a vX.Y.Z -m "vX.Y.Z" origin/develop
   git push origin vX.Y.Z
   ```

   The tag has to be pushed by a person: a tag created with a workflow's `GITHUB_TOKEN`
   starts no other workflow, so nothing would be published.
4. **Check both runs** (`Build Images`, `Release`) and the GitHub Release. A release
   that publishes an image for the first time (as the first with `flow-pages`) creates
   its GHCR package, which may start private: check that it is public like the others
   (`gh api orgs/AixleHQ/packages/container/flow-pages --jq .visibility`) and make it
   public in the package's settings if not.

`bin/changelog notes X.Y.Z` prints a section exactly as the release will show it.

## Runner compatibility

`aixle-runner`, the program a customer runs on their own machine, has versions of its own,
independent of the application's (docs/design/agent-runtimes/DESIGN.md §14.2). What the platform
accepts is pinned in committed configuration, the `runners.release` block of
`config/settings.yml`:

- **Platform `X.Y` supports runner protocol versions `[N-1, N]` and runners at or above
  `min_version`, as the `runners.release` block of `config/settings.yml` declares at that
  release.** Its
  `protocol_supported` lists the protocol versions (`[1]` until the first protocol bump, the
  current and the previous one after it), and a runner below `min_version` is refused when it
  registers, with a message that names the minimum. A session is never stopped because a newer
  runner came out.
- **`recommended_version`** is what an idle machine below it is offered: it updates itself to
  that version, unless its runner or the machine opted out (`config.auto_update: false`, or
  `aixle-runner configure --no-auto-update`).
- **`binaries`** pins the SHA-256 of every runner binary the platform serves. The platform
  serves nothing else: `GET /runner/v1/releases/:version/:os-:arch` redirects only to a pinned
  binary, with its pinned digest.

Changing any of these is an application PR to the `runners.release` block of
`config/settings.yml`, and the changelog entry of that PR says what changed, so the release notes
state each release's runner compatibility. An invalid block fails the application's boot.

## Frontend source maps

The production Vite build (`assets:precompile` in the `Dockerfile`) makes hidden source
maps, uploads them to Sentry with `@sentry/vite-plugin` under the release
`APP_VERSION`, and leaves none in the image. It does so only when it is given a Sentry
token; without one it makes no source maps at all, which is how a development or test
build, a fork and a self-hosted `docker build` run. A token that is set but cannot
upload fails the build rather than shipping a release Sentry cannot read.

`images.yml` passes, to both arches' web builds:

| Repository setting | Kind | Passed as | Value |
| --- | --- | --- | --- |
| `SENTRY_AUTH_TOKEN` | Actions secret | BuildKit secret `sentry_auth_token` | A Sentry organization auth token (it carries the source map upload scope). |
| `SENTRY_ORG` | Actions variable | build-arg `SENTRY_ORG` | The organization slug. |
| `SENTRY_FRONTEND_PROJECT` | Actions variable | build-arg `SENTRY_PROJECT` | The slug of the project `SENTRY_FRONTEND_DSN` reports to. |

The token goes in as a secret mount, never a build-arg, so it does not reach the image's
history. To build an image with source maps by hand:

```sh
SENTRY_AUTH_TOKEN=... docker buildx build --target production \
  --secret id=sentry_auth_token,env=SENTRY_AUTH_TOKEN \
  --build-arg APP_VERSION=X.Y.Z --build-arg SENTRY_ORG=<org> --build-arg SENTRY_PROJECT=<project> .
```

## Releasing the runner

A runner release is a `runner-vX.Y.Z` tag on `develop`, and nothing else publishes one: an
application `vX.Y.Z` tag never builds a runner, and a `runner-v*` tag runs neither `images.yml`
nor `release.yml`.

A person can do the steps below by hand. On Aixle's own board, a separate task tagged
`runner-release` that names the version does them in its Release step: the dry run, the tag, the
wait for the release run, and the pin PR, which it merges once its CI passes. No other task tags
a runner release, even when it changes `runner/`.

1. **Dry run.** Run `Runner Release` (`.github/workflows/runner-release.yml`) by hand from the
   Actions tab with a version such as `0.2.0-dryrun.1`. It runs the Go checks, builds both
   binaries, writes `checksums.txt`, checks that the binaries are static and report that
   version, and builds the image for both platforms, and it pushes and releases nothing.

   The same dry run starts from a `runner-release-dry-run` repository dispatch that names the
   `develop` commit to build. This is the Release step's path: the agents' GitHub App cannot send
   a `workflow_dispatch` (that needs the Actions: write permission), but it can send a
   `repository_dispatch` (Contents: write).

   ```bash
   git fetch origin develop
   gh api repos/AixleHQ/flow/dispatches -f event_type=runner-release-dry-run \
     -f "client_payload[version]=X.Y.Z-dryrun.1" -f "client_payload[sha]=$(git rev-parse origin/develop)"
   ```

   The run is named `Runner Release X.Y.Z-dryrun.1`. Tag the commit it built.
2. **Tag** the commit on `develop`. The tag is pushed by a person or by the Release step, never
   from a workflow: a tag pushed with a workflow's `GITHUB_TOKEN` starts nothing, while one pushed
   by a person or by a GitHub App starts the release run.

   ```bash
   git fetch origin develop
   git tag -a runner-vX.Y.Z -m "runner-vX.Y.Z" origin/develop
   git push origin runner-vX.Y.Z
   ```

   The run attaches `aixle-runner-linux-amd64`, `aixle-runner-linux-arm64` and `checksums.txt`
   to a GitHub Release, which is never marked the repository's latest, and pushes
   `ghcr.io/aixlehq/aixle-runner:X.Y.Z`. A pre-release (`runner-vX.Y.Z-rc.1`) is marked as one.
   The image does not update itself: it sets `AIXLE_RUNNER_NO_SELF_UPDATE=1`, because in a
   container the image tag is the version (DESIGN.md §14.4).
3. **Pin it.** Publishing changes nothing on the platform yet. An application PR adds the
   version and the SHA-256 of `linux-amd64` and `linux-arm64` under `binaries` in the
   `runners.release` block of `config/settings.yml`, taken from the release's `checksums.txt`
   (`gh release download runner-vX.Y.Z -R AixleHQ/flow -p checksums.txt`), and moves
   `recommended_version` (and, when older runners must go, `min_version`) with a changelog entry.
   Machines start updating once that PR is deployed.

   **Update the machines before you raise `min_version`.** A runner below it is refused at
   `check-in` when it starts, and there is no drain-safe mode: a host that restarts while a
   session container is running stops before it takes an op, and the session continues only once
   the runner is updated and starts again (DESIGN.md §14.4). So raise `recommended_version` first,
   wait until the machines have updated (or update them yourself), and raise `min_version` only
   when none runs below it.

## Writing the changelog

Every PR with a user-visible change adds its entry under `[Unreleased]` in the same PR —
prefixed with its product area from
[product/changelog-product-areas.md](../product/changelog-product-areas.md) — so cutting
a release is a move, not an archaeology session. The first sentence of an entry with a product
area is all the release's Inbox item shows of it, so it says the change on its own. PR titles are Conventional Commits
(checked by `pr-title.yml`), because the squash-merged title is the line the release
notes list for that PR.

## Rolling back

Deploy the previous version's images. Two things decide whether that is safe:

- **Migrations do not roll back.** A release that ran a migration the previous code
  cannot read (a dropped or renamed column) cannot be rolled back past; write such
  changes expand/contract, so the release that adds a column is not the one that drops
  the old one.
- **Temporal histories.** Workflows started on the newer release replay on the older
  code. A workflow change guarded with `patched` replays safely in both directions;
  see [architecture/temporal-versioning.md](../architecture/temporal-versioning.md).
