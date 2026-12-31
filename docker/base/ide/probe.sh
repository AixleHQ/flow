#!/bin/bash
# Build-time check of what a session relies on. code-server does not document running
# its VS Code server directly, so a bump that ends that fails the image build here
# instead of leaving sessions without an IDE.
#
# Usage: probe.sh <IDE directory>
set -euo pipefail
ide="$1"
port=18443
url="http://127.0.0.1:${port}/t/probe/ide/"

HOME="$(mktemp -d)"
export HOME
"$ide/bin/code-server-oss" --server-data-dir "$HOME/.code-server" --host 127.0.0.1 --port "$port" \
    --server-base-path /t/probe/ide --connection-token probe-token --default-folder /workspace \
    --disable-workspace-trust --disable-update-check --disable-telemetry > "$HOME/log" 2>&1 &
trap 'pkill -f "$ide/out/server-main.js" || true; rm -rf "$HOME"' EXIT

fail() { echo "ERROR: $1" >&2; cat "$HOME/log" >&2; exit 1; }

curl -s -o /dev/null --retry 30 --retry-delay 1 --retry-connrefused "$url" || fail "the IDE did not start"
status() { curl -s -o /dev/null -w '%{http_code}' "$@" "$url"; }
[ "$(status)" = 403 ] || fail "the IDE answers without its connection token"
[ "$(status -H 'Cookie: vscode-tkn=wrong')" = 403 ] || fail "the IDE accepts a wrong connection token"
[ "$(status -H 'Cookie: vscode-tkn=probe-token')" = 200 ] || fail "the IDE refuses its connection token"
page="$(curl -s -H 'Cookie: vscode-tkn=probe-token' "$url")"
[[ "$page" == *'/workspace'* ]] || fail "the IDE does not open the default folder"
echo "IDE probe passed"
