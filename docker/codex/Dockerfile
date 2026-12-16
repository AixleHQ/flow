# =============================================================================
# OpenAI Codex CLI Interactive Session Image
#
# Build context: docker/ (parent dir, for access to base/ scripts)
# Build command: docker build -f codex/Dockerfile -t aixle/codex:latest .
# =============================================================================
ARG BASE_IMAGE=aixle/agent-base-core:latest
FROM ${BASE_IMAGE}

# =============================================================================
# Agent-specific layers (CACHED when only shared scripts change)
# =============================================================================
# The cache clean has to be in THIS instruction: a later `npm cache clean` (the
# watcher layer runs one) leaves ~180 MB of /root/.npm in this layer forever.
# Pinned (config/agent_runtimes.json): the registry build cache keys this layer on its
# instruction and build args, so an unpinned install kept shipping whichever release
# first filled the cache. The weekly canary builds the newest release instead.
ARG CLI_VERSION
RUN : "${CLI_VERSION:?pinned in config/agent_runtimes.json; build with make build-agents}" \
    && npm install -g "@openai/codex@${CLI_VERSION}" && npm cache clean --force

# The CLI version this image actually shipped with, recorded where anything can read it:
# `docker run <image> cat /etc/aixle-cli-version`. The canary builds the vendor's newest
# release instead of the pin, so the version is not always the one the registry names.
RUN codex --version > /etc/aixle-cli-version

# -G AGENT_BROWSERS_GROUP: write access to the shared browser tree (Playwright creates
# a server dir inside it on first launch) without a 1 GB-duplicating recursive chown.
RUN useradd -m -d /home/codex -s /bin/bash -G ${AGENT_BROWSERS_GROUP} codex

# =============================================================================
# Shared scripts — ordered by stability (most stable first, entrypoint last)
# =============================================================================
COPY base/tmux.conf /etc/tmux.conf
COPY base/inputrc /etc/inputrc
COPY base/vscode-settings.json /opt/openvscode-server/default-settings.json

WORKDIR /opt/watcher
COPY base/watcher/package.json base/watcher/package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
COPY base/watcher/index.js ./

COPY base/auth-check/index.js /opt/auth-check/index.js
COPY base/logger/ /opt/mitm/
COPY base/host/ /opt/aixle/
COPY codex/kit.manifest /opt/aixle/kit.manifest
RUN chmod +x /opt/aixle/host-support.sh /opt/aixle/kit-build.sh /opt/aixle/host-bin/*
RUN chmod +x /opt/mitm/*.sh

COPY base/entrypoint.sh /app/
RUN chmod +x /app/entrypoint.sh

# =============================================================================
# Final setup
# =============================================================================
RUN chown -R codex:codex /workspace /home/codex

WORKDIR /workspace
ENV HOME=/home/codex \
    AGENT_NAME="Codex" \
    LANG=C.UTF-8

ENTRYPOINT ["/usr/bin/tini", "--", "/app/entrypoint.sh"]
