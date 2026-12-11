#!/bin/bash
# =============================================================================
# MITM Proxy + HTTP/2 Logger Startup Script
#
# Two complementary logging mechanisms:
#   1. mitmproxy (regular proxy mode) — captures http/https via HTTPS_PROXY
#      Works for api2.cursor.sh calls that use Node http/https modules
#   2. http2-logger.js (NODE_OPTIONS --require) — patches http2.connect()
#      Captures AgentService/Run calls that use HTTP/2 directly
#
# Both write to the same MITM_LOG_PATH file.
#
# Usage:
#   source /opt/mitm/start-mitm.sh
#
# Environment variables (optional):
#   MITM_PROXY_PORT   - proxy port (default: 8888)
#   MITM_LOG_PATH     - log file path (default: /var/log/mitm/http.log)
#   MITM_TRACKED_DOMAINS - hosts to log, suffix match (unset: all; empty: none)
#   MITM_LOG_BODIES   - entries that keep their bodies (unset: all; see mitm_logger.py)
#   MITM_LOG_MAX_BODY - max body size to log (default: 0, unlimited)
#   MITM_DISABLED     - set to "true" to skip starting mitm proxy
#   AIXLE_BIND_HOST   - interface mitmdump listens on (default: 0.0.0.0)
#   MITMPROXY_DIR     - where the CA is kept (default: $HOME/.mitmproxy)
#   AIXLE_HOST_SUPPORT - "true" in the support container of a host-mode session
#                       (host-support.sh): mitmdump runs, but the agent is not
#                       in this container, so no trust store or proxy variable
#                       is set here. The runner installs them on the machine.
# =============================================================================

# Skip if disabled
if [ "$MITM_DISABLED" = "true" ]; then
    echo -e "${YELLOW:-}⏭️  MITM proxy disabled${NC:-}"
    return 0 2>/dev/null || exit 0
fi

# Configuration with defaults
MITM_PROXY_PORT="${MITM_PROXY_PORT:-8888}"
MITM_LOG_PATH="${MITM_LOG_PATH:-/var/log/mitm/http.log}"
MITM_LOG_MAX_BODY="${MITM_LOG_MAX_BODY:-0}"

# Export for mitm_logger.py and http2-logger.js
export MITM_LOG_PATH MITM_LOG_MAX_BODY MITM_TRACKED_DOMAINS

# Ensure log directory exists
mkdir -p "$(dirname "${MITM_LOG_PATH}")" 2>/dev/null || true

echo -e "${CYAN:-}🛡️  Starting MITM proxy on port ${MITM_PROXY_PORT}...${NC:-}"

# This container's own interception CA, made before mitmdump starts so no child
# process can ask for a certificate first. Never baked into the image: that would
# put one private key, trusted for every host, in every copy of a public image.
MITMPROXY_DIR="${MITMPROXY_DIR:-${HOME:-/root}/.mitmproxy}"
mkdir -p "$MITMPROXY_DIR" 2>/dev/null || true
if [ ! -s "$MITMPROXY_DIR/mitmproxy-ca-cert.pem" ]; then
  python3 - "$MITMPROXY_DIR" <<'PY' || echo -e "${YELLOW:-}⚠️  Could not generate the proxy CA${NC:-}"
import sys
from pathlib import Path
from mitmproxy.certs import CertStore
CertStore.from_store(Path(sys.argv[1]), "mitmproxy", 2048)
PY
fi

if [ "$AIXLE_HOST_SUPPORT" != "true" ]; then
  # TLS trust (MITM TLS to the proxy uses a cert signed by mitm CA):
  # - Node: use built-in Mozilla roots for real sites + NODE_EXTRA_CA_CERTS for mitm only.
  #   Do NOT use --use-system-ca here: it makes Node rely mostly on SSL_CERT_FILE; a bad/missing
  #   bundle then breaks all HTTPS (e.g. "unable to get local issuer certificate", upstream 502).
  # - OpenSSL/curl/git/Python: single bundle = Debian CA store + mitm CA (rebuilt every start).
  SYSTEM_CA_BUNDLE="/etc/ssl/certs/ca-certificates.crt"
  MITM_CA_PEM="$MITMPROXY_DIR/mitmproxy-ca-cert.pem"
  COMBINED_CA_PEM="$MITMPROXY_DIR/combined-ca-bundle.pem"
  if [ -r "$MITM_CA_PEM" ] && [ -r "$SYSTEM_CA_BUNDLE" ]; then
    cat "$SYSTEM_CA_BUNDLE" "$MITM_CA_PEM" >"$COMBINED_CA_PEM"
    chmod 644 "$COMBINED_CA_PEM" 2>/dev/null || true
    # Programs that read the system store and no environment variable (apt, for
    # one) trust it too. The image leaves the bundle appendable for this.
    if [ -w "$SYSTEM_CA_BUNDLE" ] && ! grep -qF "$(sed -n 2p "$MITM_CA_PEM")" "$SYSTEM_CA_BUNDLE"; then
      cat "$MITM_CA_PEM" >>"$SYSTEM_CA_BUNDLE"
    fi
  fi

  # The variable list is shared with the host-mode runner (mitm-env.sh).
  # shellcheck source=mitm-env.sh
  source "$(dirname "${BASH_SOURCE[0]}")/mitm-env.sh"
  if [ ! -r "$COMBINED_CA_PEM" ]; then COMBINED_CA_PEM=""; fi
  while IFS= read -r _mitm_var; do export "$_mitm_var"; done < <(
    mitm_env_vars "$MITM_CA_PEM" "$COMBINED_CA_PEM" "$SYSTEM_CA_BUNDLE" localhost "$MITM_PROXY_PORT" /opt/mitm/http2-logger.js)
  unset _mitm_var

  # Chromium/Playwright: trust MITM CA via NSS (~/.pki/nssdb), not only NODE_EXTRA_CA_CERTS.
  if command -v certutil >/dev/null 2>&1 && [ -r /opt/mitm/nss-trust-mitm-ca.sh ]; then
    bash /opt/mitm/nss-trust-mitm-ca.sh "$MITM_CA_PEM" || echo -e "${YELLOW:-}⚠️  NSS mitm CA import failed (HTTPS via proxy may fail)${NC:-}"
  fi
fi

# Start mitmdump in background with the logging addon, and the addon that hands OAuth
# refreshes to the platform (refresh_broker.py; inert without CREDENTIAL_REFRESH_URL)
# confdir is where the CA above is: mitmdump's default is $HOME/.mitmproxy, which a
# host-mode support container (root, with the image's HOME) does not use.
mitmdump --listen-host "${AIXLE_BIND_HOST:-0.0.0.0}" --listen-port "${MITM_PROXY_PORT}" \
    --set confdir="$MITMPROXY_DIR" --set block_global=false \
    -q -s /opt/mitm/refresh_broker.py -s /opt/mitm/mitm_logger.py &
MITM_PID=$!

# Wait until mitmdump is accepting connections (up to 5 s)
for _ in {1..50}; do
    if bash -c "echo >/dev/tcp/127.0.0.1/${MITM_PROXY_PORT}" 2>/dev/null; then
        break
    fi
    sleep 0.1
done

# HTTP/2 logger (NODE_OPTIONS --require, set above by mitm-env.sh): patches
# http2.connect() to log request headers (trust via NODE_EXTRA_CA_CERTS + built-in roots)

# Verify startup
if kill -0 $MITM_PID 2>/dev/null; then
    echo -e "${GREEN:-}✅ MITM proxy started (PID: $MITM_PID) - logging to ${MITM_LOG_PATH}${NC:-}"
    if [ "$AIXLE_HOST_SUPPORT" != "true" ]; then
        echo -e "${GREEN:-}✅ HTTP/2 logger enabled via NODE_OPTIONS${NC:-}"
    fi
else
    echo -e "${YELLOW:-}⚠️  MITM proxy failed to start${NC:-}"
fi
