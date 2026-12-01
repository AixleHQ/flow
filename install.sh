#!/bin/sh
# Installs Aixle Flow on this machine with Docker Compose, from the published images.
#
#   curl -fsSL https://raw.githubusercontent.com/AixleHQ/flow/develop/install.sh | sh
#
# Re-running it upgrades to the latest release and keeps the secrets in $FLOW_DIR/.env.
# Settings, all optional:
#   FLOW_DIR      where compose.yml and .env live          (default: ~/aixle-flow)
#   FLOW_VERSION  release to run, e.g. 1.23.0              (default: the latest release)
#   FLOW_PORT     host port                                (default: 8080)
#   FLOW_DOMAIN   host:port people open in the browser     (default: localhost:$FLOW_PORT)
#   FLOW_BIND     address the port listens on              (default: 127.0.0.1)
#   FLOW_YES=1    skip the confirmation
#   FLOW_COMPOSE_URL  where to fetch compose.yml from     (default: the release's copy)
# The guide, TLS and backups: https://github.com/AixleHQ/flow/blob/develop/docs/self-hosting.md
set -eu

REPO="AixleHQ/flow"
FLOW_DIR="${FLOW_DIR:-$HOME/aixle-flow}"
FLOW_PORT="${FLOW_PORT:-8080}"
FLOW_DOMAIN="${FLOW_DOMAIN:-localhost:$FLOW_PORT}"
FLOW_BIND="${FLOW_BIND:-127.0.0.1}"

say() { printf '%s\n' "$*"; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || fail "Docker is not installed: https://docs.docker.com/get-docker/"
docker info >/dev/null 2>&1 || fail "Docker is installed but not running, or this user may not use it."
docker compose version >/dev/null 2>&1 || fail "Docker Compose v2 is missing: https://docs.docker.com/compose/install/"
command -v curl >/dev/null 2>&1 || fail "curl is missing."

# compose.yml ships Traefik's config inline (configs.content), which needs Compose 2.23.1.
compose_version="$(docker compose version --short 2>/dev/null | sed 's/^v//')"
case "$compose_version" in
  1.*|2.[0-9].*|2.1[0-9].*|2.2[0-2].*|2.23.0) fail "Docker Compose $compose_version is too old; 2.23.1 or newer is needed." ;;
esac

if [ -z "${FLOW_VERSION:-}" ]; then
  FLOW_VERSION="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" |
    sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' | head -n 1)"
  [ -n "$FLOW_VERSION" ] || fail "could not find the latest release of $REPO; set FLOW_VERSION."
fi

random() { LC_ALL=C tr -dc "$1" </dev/urandom | head -c "$2"; }

docker_gid() {
  # Docker Desktop (macOS, Windows) hands containers a root-owned socket; on Linux the
  # socket belongs to the host's docker group.
  if [ "$(uname -s)" = "Linux" ] && [ -S /var/run/docker.sock ]; then
    stat -c %g /var/run/docker.sock
  else
    echo 0
  fi
}

mkdir -p "$FLOW_DIR"
cd "$FLOW_DIR"

fresh=1
if [ -f .env ]; then
  fresh=0
  say "Keeping the secrets in $FLOW_DIR/.env; moving to Aixle Flow $FLOW_VERSION."
  sed -i.bak "s/^FLOW_VERSION=.*/FLOW_VERSION=$FLOW_VERSION/" .env && rm -f .env.bak
else
  cat <<EOF

Aixle Flow controls Docker on this machine. Its worker mounts /var/run/docker.sock to
start one container per agent run, and access to that socket is root on this host.
Run it on a machine or VM dedicated to it, and don't expose it to the internet without
TLS in front (docs/self-hosting.md). Agent containers themselves get no socket and no
privileges.

EOF
  if [ "${FLOW_YES:-}" != "1" ]; then
    [ -r /dev/tty ] || fail "no terminal to confirm on; re-run with FLOW_YES=1."
    printf 'Install Aixle Flow %s into %s? [y/N] ' "$FLOW_VERSION" "$FLOW_DIR"
    read -r answer </dev/tty
    case "$answer" in y|Y|yes|YES) ;; *) fail "cancelled." ;; esac
  fi

  umask 077
  cat >.env <<EOF
FLOW_VERSION=$FLOW_VERSION
FLOW_PORT=$FLOW_PORT
FLOW_DOMAIN=$FLOW_DOMAIN
FLOW_BIND=$FLOW_BIND
FLOW_PROTOCOL=http
DOCKER_GID=$(docker_gid)
FLOW_ADMIN_EMAIL=${FLOW_ADMIN_EMAIL:-admin@flow.local}
FLOW_ADMIN_PASSWORD=$(random 'A-Za-z0-9' 20)
POSTGRES_PASSWORD=$(random 'a-f0-9' 32)
RAILS_SECRET_KEY_BASE=$(random 'a-f0-9' 128)
# Losing these four makes every stored agent login, config item and integration token
# unreadable. Back this file up with the database.
CREDENTIALS_SECRET_KEY=$(random 'a-f0-9' 64)
CONFIG_ITEMS_SECRET_KEY=$(random 'a-f0-9' 64)
INTEGRATIONS_SECRET_KEY=$(random 'a-f0-9' 64)
OAUTH_SECRET_KEY=$(random 'a-f0-9' 64)
RUNNERS_SECRET_KEY=$(random 'a-f0-9' 64)
EOF
  umask 022
fi

say "Downloading compose.yml for $FLOW_VERSION..."
compose_url="${FLOW_COMPOSE_URL:-https://raw.githubusercontent.com/$REPO/v$FLOW_VERSION/deploy/compose/compose.yml}"
curl -fsSL "$compose_url" -o compose.yml || fail "could not download $compose_url"

say "Pulling images (about 1 GB the first time)..."
docker compose pull --quiet
# The default agent's image, so the first card does not wait on it.
docker pull --quiet "ghcr.io/aixlehq/flow-claude-code:$FLOW_VERSION" >/dev/null 2>&1 &

docker compose up -d

say "Waiting for Aixle Flow to start..."
tries=0
until curl -fsS "http://127.0.0.1:$FLOW_PORT/up" >/dev/null 2>&1; do
  tries=$((tries + 1))
  [ "$tries" -lt 120 ] || fail "not up after 10 minutes; see: cd $FLOW_DIR && docker compose logs"
  sleep 5
done

say ""
say "Aixle Flow $FLOW_VERSION is running: http://$FLOW_DOMAIN"
if [ "$fresh" = "1" ]; then
  say ""
  say "  Sign in as  $(sed -n 's/^FLOW_ADMIN_EMAIL=//p' .env)"
  say "  Password    $(sed -n 's/^FLOW_ADMIN_PASSWORD=//p' .env)   (also in $FLOW_DIR/.env until you change it)"
  say ""
  say "Next: connect an agent (Claude Code, Codex, ...) in onboarding, then drop a card on the board."
fi
say "Stop: cd $FLOW_DIR && docker compose down     Upgrade: run this script again."
