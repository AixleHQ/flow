#!/bin/bash
# Imports the credential Flow wrote to ~/.aixle/opencode-import.json into opencode's database,
# then deletes the file. Run by /opt/aixle/opencode-session before opencode starts, and exec'd
# into a running session to hand it a renewed token (Agents::OpencodeAdapter#deliver_credential).
#
# `opencode auth import` starts opencode, which renews every due credential when it starts. A
# command exec'd into the container does not inherit the proxy variables the entrypoint exports
# for the agent pane, so they are set here: without them, renewing the token being replaced would
# go straight to the vendor and spend a refresh token Flow has already rotated, past the refresh
# broker (docker/base/logger/refresh_broker.py).
set -u

import_file="$HOME/.aixle/opencode-import.json"
proxy_dir="$HOME/.mitmproxy"

[ -f "$import_file" ] || exit 1

if [ -z "${HTTPS_PROXY:-}" ] && [ -r "$proxy_dir/mitmproxy-ca-cert.pem" ]; then
  export HTTP_PROXY="http://localhost:${MITM_PROXY_PORT:-8888}"
  export HTTPS_PROXY="$HTTP_PROXY" NO_PROXY="localhost,127.0.0.1,::1"
  export NODE_EXTRA_CA_CERTS="$proxy_dir/mitmproxy-ca-cert.pem"
  [ -r "$proxy_dir/combined-ca-bundle.pem" ] && export SSL_CERT_FILE="$proxy_dir/combined-ca-bundle.pem"
fi

# opencode's own output is dropped: a schema error quotes the file, tokens included.
opencode auth import "$import_file" --standalone </dev/null >/dev/null 2>&1
status=$?
rm -f "$import_file"
[ "$status" -eq 0 ] || echo "Aixle Flow could not hand opencode its sign-in." >&2
exit "$status"
