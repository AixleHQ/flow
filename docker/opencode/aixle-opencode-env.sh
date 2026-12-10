# shellcheck shell=bash
# Sourced by the helpers Flow execs into a session container (/opt/aixle/opencode-import,
# /opt/aixle/opencode-conversation).
#
# Every opencode command starts opencode, which renews every due credential when it starts. A
# command exec'd into the container does not inherit the proxy variables the entrypoint exports
# for the agent pane, so they are set here: without them, a renewal would go straight to the
# vendor and spend a refresh token Flow has already rotated, past the refresh broker
# (docker/base/logger/refresh_broker.py).
proxy_dir="$HOME/.mitmproxy"
if [ -z "${HTTPS_PROXY:-}" ] && [ -r "$proxy_dir/mitmproxy-ca-cert.pem" ]; then
  export HTTP_PROXY="http://localhost:${MITM_PROXY_PORT:-8888}"
  export HTTPS_PROXY="$HTTP_PROXY" NO_PROXY="localhost,127.0.0.1,::1"
  export NODE_EXTRA_CA_CERTS="$proxy_dir/mitmproxy-ca-cert.pem"
  [ -r "$proxy_dir/combined-ca-bundle.pem" ] && export SSL_CERT_FILE="$proxy_dir/combined-ca-bundle.pem"
fi
