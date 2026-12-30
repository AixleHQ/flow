# =============================================================================
# OpenCode Interactive Session Image
#
# Build context: docker/ (parent dir, for access to base/ scripts)
# Build command: docker build -f opencode/Dockerfile -t aixle/opencode:latest .
# =============================================================================
ARG BASE_IMAGE=aixle/agent-base-core:latest
FROM ${BASE_IMAGE}

# -G AGENT_BROWSERS_GROUP: write access to the shared browser tree (Playwright creates
# a server dir inside it on first launch) without a 1 GB-duplicating recursive chown.
RUN useradd -m -d /home/opencode -s /bin/bash -G ${AGENT_BROWSERS_GROUP} opencode

# The image pins the release in config/agent_runtimes.json, so updates stay off for every
# process, the login terminal and execs included. With no credential the `opencode` provider
# runs its free models; a session whose credential broke must fail, not send the project's
# code to a model the person never chose (docs/design/opencode-runtime/design.md).
ENV OPENCODE_DISABLE_AUTOUPDATE=1 \
    OPENCODE_DISABLE_FREE_MODELS=1

# One binary per platform from the GitHub release. The checksums are per release, from the
# release's SHA256SUMS: raising the pin in config/agent_runtimes.json without adding its pair
# here fails the build.
ARG TARGETARCH
ARG CLI_VERSION
RUN set -eux; \
    : "${CLI_VERSION:?pinned in config/agent_runtimes.json; build with make build-agents}"; \
    arch="${TARGETARCH:-amd64}"; [ "$arch" = "amd64" ] && arch=x64; \
    case "${CLI_VERSION}/$arch" in \
      2.6.7/x64) sha256="528ca8f31e1260ac12e3a1898227637fec5254fd0286f0b56dbe740b8ba87217" ;; \
      2.6.7/arm64) sha256="0dfa90d9c80b232d017b6d14432306e47ed491eb9e99efdf2a8c2b4e261ee184" ;; \
      *) echo "No checksum for OpenCode ${CLI_VERSION} on $arch: add it to docker/opencode/Dockerfile" >&2; exit 1 ;; \
    esac; \
    archive="opencode-linux-${arch}.tar.gz"; \
    curl -fsSL -o "/tmp/$archive" "https://github.com/anomalyco/opencode/releases/download/v${CLI_VERSION}/$archive"; \
    echo "$sha256  /tmp/$archive" | sha256sum -c -; \
    mkdir -p /tmp/opencode; tar -xzf "/tmp/$archive" -C /tmp/opencode; \
    install -m 0755 /tmp/opencode/opencode /usr/local/bin/opencode; \
    rm -rf "/tmp/$archive" /tmp/opencode; \
    test "$(su opencode -c 'opencode --version')" = "opencode v${CLI_VERSION}"

# The CLI version this image actually shipped with: `docker run <image> cat /etc/aixle-cli-version`.
RUN su opencode -c "opencode --version" | sed 's/^opencode v//' > /etc/aixle-cli-version

# Copies the credential row and the usage totals out of OpenCode's SQLite database
# (Agents::OpencodeAdapter#writeback_file_paths, #collect_usage).
COPY opencode/aixle-opencode-sync.py /opt/aixle/opencode-sync
# The login terminal's command, the session launcher, the credential import both use, and the
# conversation save and load behind suspend and restore (Agents::OpencodeAdapter).
COPY opencode/aixle-opencode-login.sh /opt/aixle/opencode-login
COPY opencode/aixle-opencode-session.sh /opt/aixle/opencode-session
COPY opencode/aixle-opencode-env.sh /opt/aixle/opencode-env
COPY opencode/aixle-opencode-import.sh /opt/aixle/opencode-import
COPY opencode/aixle-opencode-conversation.sh /opt/aixle/opencode-conversation
RUN chmod 0755 /opt/aixle/opencode-sync /opt/aixle/opencode-login /opt/aixle/opencode-session \
      /opt/aixle/opencode-import /opt/aixle/opencode-conversation \
    && chmod 0644 /opt/aixle/opencode-env

# Integration boundary: the sync script reads OpenCode's internal `credential` and
# `session_v2` tables, and Flow stores what `opencode auth export` prints. Import a fake key
# and a fake OAuth credential, require the script to read back exactly what the export
# prints, and require the usage columns it reads, so a release that changes either table
# fails the BUILD rather than every session's write-back or usage. Then hand it a renewed token
# and a second sign-in as a running session gets them: each must replace the credential its
# provider had. Then import a fake conversation as /opt/aixle/opencode-conversation does on
# restore: it must keep its id, its export must carry the totals the usage baseline reads,
# session_v2 must hold them, and the sync script's usage query (which also reads
# `session_message`) must return them.
# Runs offline: import and export touch only the local database.
RUN set -eux; \
    su opencode -c 'set -eux; \
        mkdir -p /tmp/probe && cd /tmp/probe; \
        printf "%s" "[{\"id\":\"cred_probe_key\",\"integrationID\":\"anthropic\",\"label\":\"probe\",\"active\":true,\"value\":{\"type\":\"key\",\"key\":\"sk-probe\"}},{\"id\":\"cred_probe_oauth\",\"integrationID\":\"xai\",\"label\":\"probe\",\"active\":true,\"value\":{\"type\":\"oauth\",\"methodID\":\"device\",\"access\":\"a\",\"refresh\":\"r\",\"expires\":1}}]" > creds.json; \
        opencode auth import creds.json --standalone </dev/null >/dev/null; \
        opencode auth export --standalone </dev/null > exported.json; \
        /opt/aixle/opencode-sync --once > synced.json; \
        python3 -c "import json,sys; key=lambda e: e[\"id\"]; a=sorted(json.load(open(\"exported.json\")), key=key); b=sorted(json.load(open(\"synced.json\")), key=key); assert len(a) == 2 and a == b, (a, b)"; \
        mkdir -p "$HOME/.aixle"; \
        printf "%s" "[{\"id\":\"cred_probe_oauth\",\"integrationID\":\"xai\",\"label\":\"probe\",\"active\":true,\"value\":{\"type\":\"oauth\",\"methodID\":\"device\",\"access\":\"a2\",\"refresh\":\"r2\",\"expires\":4102444800000}}]" > "$HOME/.aixle/opencode-import.json"; \
        /opt/aixle/opencode-import; \
        printf "%s" "[{\"id\":\"cred_probe_again\",\"integrationID\":\"anthropic\",\"label\":\"probe\",\"active\":true,\"value\":{\"type\":\"key\",\"key\":\"sk-probe-2\"}}]" > "$HOME/.aixle/opencode-import.json"; \
        /opt/aixle/opencode-import; \
        opencode auth export --standalone </dev/null | python3 -c "import json,sys; got = sorted((e[\"id\"], e[\"active\"], e[\"value\"].get(\"access\") or e[\"value\"].get(\"key\")) for e in json.load(sys.stdin)); assert got == [(\"cred_probe_key\", True, \"sk-probe-2\"), (\"cred_probe_oauth\", True, \"a2\")], got"; \
        python3 -c "import sqlite3; db = sqlite3.connect(\"/home/opencode/.local/share/opencode/opencode.db\"); cols = {r[1] for r in db.execute(\"pragma table_info(session_v2)\")}; need = {\"id\", \"parent_id\", \"model\", \"cost\", \"tokens_input\", \"tokens_output\", \"tokens_reasoning\", \"tokens_cache_read\", \"tokens_cache_write\", \"time_created\", \"time_updated\"}; assert need <= cols, need - cols"; \
        printf "%s" "{\"info\":{\"id\":\"ses_probe\",\"projectID\":\"probe\",\"model\":{\"id\":\"m\",\"providerID\":\"anthropic\",\"variant\":\"default\"},\"cost\":0.5,\"tokens\":{\"input\":7,\"output\":3,\"reasoning\":1,\"cache\":{\"read\":2,\"write\":1}},\"outcome\":\"succeeded\",\"time\":{\"created\":1,\"updated\":2},\"title\":\"probe\",\"location\":{\"directory\":\"/tmp/probe\"}},\"messages\":[]}" > session.json; \
        opencode session import --standalone --directory /tmp/probe session.json </dev/null >/dev/null; \
        test "$(opencode session list --standalone --format json -n 1 </dev/null | python3 -c "import json,sys; print(json.load(sys.stdin)[0][\"id\"])")" = ses_probe; \
        opencode session export --standalone ses_probe </dev/null | python3 -c "import json,sys; i = json.load(sys.stdin)[\"info\"]; assert (i[\"tokens\"][\"input\"], i[\"tokens\"][\"cache\"][\"read\"], i[\"cost\"]) == (7, 2, 0.5), i"; \
        python3 -c "import sqlite3; rows = list(sqlite3.connect(\"/home/opencode/.local/share/opencode/opencode.db\").execute(\"select id, tokens_input, tokens_cache_read, cost from session_v2\")); assert rows == [(\"ses_probe\", 7, 2, 0.5)], rows"; \
        python3 -c "import runpy; s = runpy.run_path(\"/opt/aixle/opencode-sync\"); rows = [(e[\"id\"], e[\"model\"][\"id\"], e[\"tokens\"][\"input\"]) for e in s[\"usage\"](s[\"DEFAULT_DB\"])[1]]; assert rows == [(\"ses_probe\", \"m\", 7)], rows"; \
        cd / && rm -rf /tmp/probe /home/opencode/.local/share/opencode /home/opencode/.local/state/opencode /home/opencode/.cache/opencode /home/opencode/.config/opencode'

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
COPY opencode/kit.manifest /opt/aixle/kit.manifest
RUN chmod +x /opt/aixle/host-support.sh /opt/aixle/kit-build.sh /opt/aixle/host-bin/*
RUN chmod +x /opt/mitm/*.sh

COPY base/entrypoint.sh /app/
RUN chmod +x /app/entrypoint.sh

# =============================================================================
# Final setup
# =============================================================================
RUN mkdir -p /home/opencode/.aixle /home/opencode/.config/opencode \
    && chmod 0700 /home/opencode/.aixle \
    && chown -R opencode:opencode /workspace /home/opencode

WORKDIR /workspace
ENV HOME=/home/opencode \
    AGENT_NAME="opencode" \
    LANG=C.UTF-8

ENTRYPOINT ["/usr/bin/tini", "--", "/app/entrypoint.sh"]
