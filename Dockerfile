# Two images from one file:
#   --target production   what a deployment runs: production gems, precompiled
#                          assets, runtime libraries only, and it runs as `app`.
#   (default)              the development image — compilers, Chromium, every gem
#                          group and node_modules — which Compose and CI build.
# The development stage is last so that a build naming no target keeps producing
# the image it always did.

FROM ruby:4.0.10-alpine AS base

# Runtime libraries of the gems' native extensions (pg → libpq, ruby-vips → vips,
# psych → yaml) and the tools the app itself runs.
RUN apk add --no-cache tzdata bash curl libpq postgresql-client vips yaml gcompat su-exec

# Coder CLI — used by Coder::SshRunner to exec commands on workspaces (N1 / DD-1).
# Only present in the Rails image; the workflow-step image deliberately does NOT
# receive the CLI or Coder env vars.
#
# Downloads the linux build for the image's architecture (`TARGETARCH`, set by
# BuildKit; Coder's tarballs use the same `amd64`/`arm64` names) from the GitHub
# release tarball (~175MB compressed, ~400MB installed) and ships a single
# `coder` binary plus license/readme files. The binary is this large because
# Coder only publishes "fat" builds — every release (all OSes/arches) embeds
# the web dashboard, so there's no official CLI-only artifact to switch to. A
# slim, dashboard-less binary exists as an internal build target in the coder
# repo (`make build/coder-slim_...`) but isn't published anywhere, including
# their own Docker images — using it here would mean building coder from
# source in-tree. Decided that's not worth it just to talk to workspaces over
# SSH; keeping the official fat binary.
ARG CODER_CLI_VERSION=v2.34.22
ARG TARGETARCH
RUN set -eux; \
    curl -fsSL "https://github.com/coder/coder/releases/download/${CODER_CLI_VERSION}/coder_${CODER_CLI_VERSION#v}_linux_${TARGETARCH}.tar.gz" \
        -o /tmp/coder.tar.gz && \
    mkdir -p /tmp/coder-extract && \
    tar -xzf /tmp/coder.tar.gz -C /tmp/coder-extract && \
    find /tmp/coder-extract -type f -name coder -exec install -m 0755 {} /usr/local/bin/coder \; && \
    rm -rf /tmp/coder-extract /tmp/coder.tar.gz && \
    /usr/local/bin/coder version

# The app user (L-22) exists from here on, and everything under /app is written
# as that user rather than written as root and handed over at the end. A closing
# `chown -R app:app /app` reads cheap and is not: changing an owner rewrites every
# file underneath it into a fresh layer, so the image carried a second copy of
# most of node_modules. Measured on arm64: that one layer was 536 MB and the
# image 4.04 GB, against 3.50 GB with it gone. Every build wrote those 536 MB,
# every cache export stored them, and every CI job that materialises the image
# moves them.
RUN addgroup -S app && adduser -S app -G app
RUN mkdir /app && chown app:app /app
WORKDIR /app

FROM base AS build

RUN apk add --no-cache build-base postgresql-dev vips-dev yaml-dev git nodejs npm

# Corepack installs globally, so it has to happen while we are still root. Pinned:
# `corepack@latest` made each build install whatever npm served that day.
RUN npm install -g corepack@0.36.0 && corepack enable

USER app
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0

# The ruby base image leaves GEM_HOME mode 1777 precisely so unprivileged users
# can install into it.
RUN gem install bundler -v 4.0.11

FROM build AS production-build

COPY --chown=app:app Gemfile Gemfile.lock .ruby-version ./
# Precompiled native gems ship one extension per Ruby minor (`lib/<gem>/3.4/x.so`,
# `.../4.0/x.so`) and load only the RUBY_VERSION one. The others were ~130 MB of the
# image — temporalio alone ships a 58 MB bridge for each of 3.3, 3.4 and 4.0.
RUN bundle config set --local frozen true && \
    bundle config set --local without "development test" && \
    bundle install && \
    rm -rf "$GEM_HOME/cache" && \
    ruby_abi="$(ruby -e 'print RUBY_VERSION[/\A\d+\.\d+/]')" && \
    find "$GEM_HOME"/gems/*-linux* -mindepth 1 -type d \( -name '[0-9].[0-9]' -o -name '[0-9].[0-9][0-9]' \) ! -name "$ruby_abi" | \
      while read -r dir; do if ls "$dir"/*.so >/dev/null 2>&1; then rm -rf "$dir"; fi; done

# Yarn is provisioned via Corepack driven by the "packageManager" field in
# package.json — the Yarn release is NOT vendored into the repo.
COPY --chown=app:app package.json yarn.lock .yarnrc.yml ./
RUN corepack install && yarn install --immutable

COPY --chown=app:app . /app

# The placeholders only let `assets:precompile` boot in production mode
# (config/initializers/required_env.rb refuses to boot without them).
# The Sentry token is a BuildKit secret, not an ARG, so it never lands in the image
# history; without it the build makes no source maps (vite.config.ts). `app` has no
# fixed uid to give the mount, hence mode 0444 — the file exists only during this RUN.
ARG ASSET_HOST
ARG APP_VERSION
ARG SENTRY_ORG
ARG SENTRY_PROJECT
RUN --mount=type=secret,id=sentry_auth_token,mode=0444 \
    SENTRY_AUTH_TOKEN="$(cat /run/secrets/sentry_auth_token 2>/dev/null || true)" \
    APP_VERSION="${APP_VERSION}" \
    SENTRY_ORG="${SENTRY_ORG}" \
    SENTRY_PROJECT="${SENTRY_PROJECT}" \
    RAILS_SECRET_KEY_BASE=secret \
    CREDENTIALS_SECRET_KEY=build_placeholder_32bytes_000000 \
    CONFIG_ITEMS_SECRET_KEY=build_placeholder_32bytes_000000 \
    INTEGRATIONS_SECRET_KEY=build_placeholder_32bytes_000000 \
    OAUTH_SECRET_KEY=build_placeholder_32bytes_000000 \
    AWS_S3_BUCKET=build-placeholder \
    RAILS_ENV=production \
    AWS_EC2_METADATA_DISABLED=true \
    ASSET_HOST="${ASSET_HOST}" \
    VITE_RUBY_ASSET_HOST="${ASSET_HOST}" \
    bin/rails assets:precompile && \
    rm -rf node_modules tmp/cache

FROM base AS production

COPY --from=production-build /usr/local/bundle /usr/local/bundle
COPY --from=production-build --chown=app:app /app /app

ENV PATH=/app/bin:$PATH

ARG APP_VERSION
ENV APP_VERSION=${APP_VERSION}
ARG ASSET_HOST
ENV ASSET_HOST=${ASSET_HOST}
# The agent image tag a release launches when the deployment sets none: images.yml
# passes the version it built the agent images under. A deployment's own
# AGENT_IMAGE_TAG still wins, since container env overrides image env.
ARG AGENT_IMAGE_TAG
ENV AGENT_IMAGE_TAG=${AGENT_IMAGE_TAG}

# Runs as `app` even when a Kubernetes `command:` replaces the entrypoint — the
# way the worker, jobs and MCP workloads start — so none of them runs as root.
USER app

ENTRYPOINT ["bin/run-as-app"]
CMD ["bundle", "exec", "puma", "-C", "config/puma.rb"]

FROM build AS development

USER root
RUN apk add --no-cache less vim vips-tools openssh-client chromium ttf-freefont font-noto nss freetype harfbuzz
USER app

COPY --chown=app:app Gemfile Gemfile.lock .ruby-version ./
RUN bundle config set --local frozen true && \
    bundle install && \
    rm -rf "$GEM_HOME/cache"

COPY --chown=app:app package.json yarn.lock .yarnrc.yml ./
RUN corepack install
RUN yarn install --immutable

# The Temporal servers the tests boot (the time-skipping test server and the CLI dev
# server), fetched here once instead of by every test run (see
# bin/seed-temporal-test-server). Their versions follow temporalio's.
# World-writable like GEM_HOME: the dev stack runs as the host's uid, and a temporalio
# bump in the bundle volume downloads its own server version next to the seeded one.
USER root
RUN install -d -m 1777 /opt/temporal-test-server
USER app
ENV TEMPORAL_TEST_SERVER_DIR=/opt/temporal-test-server
COPY --chown=app:app bin/seed-temporal-test-server bin/
RUN bundle exec bin/seed-temporal-test-server

COPY --chown=app:app . /app

ENV PATH=/app/bin:/app/node_modules/.bin:$PATH

ARG APP_VERSION
ENV APP_VERSION=${APP_VERSION}

ARG ASSET_HOST
ENV ASSET_HOST=${ASSET_HOST}
ENV VITE_RUBY_ASSET_HOST=${ASSET_HOST}

# No `assets:precompile` here, unlike the production stage. Compose bind-mounts the source over
# /app, so a precompiled copy never reaches a development container, and CI's test suites use the
# test-mode Vite build that `make` runs first (VITE_RUBY_MODE=test, public/vite-test), not the
# production one. Building it cost every CI job 8 to 17 s for output nothing read.

# Back to root for the entrypoint: bin/run-as-app fixes ownership on the
# bundle_cache and app_home volumes, which are root-owned on first mount, before
# dropping to `app` with su-exec.
USER root

ENTRYPOINT ["bin/run-as-app"]
CMD ["bundle", "exec", "puma", "-C", "config/puma.rb"]
