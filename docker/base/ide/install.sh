#!/bin/bash
# Installs the browser IDE from a code-server release: only the VS Code server the
# release bundles, laid out as VS Code's own server is (bin/, node, out/).
#
# Usage: install.sh <code-server tarball> <destination>
set -euo pipefail
tarball="$1"
dest="$2"

unpacked="$(mktemp -d)"
trap 'rm -rf "$unpacked"' EXIT
tar -xzf "$tarball" -C "$unpacked" --strip-components=1
mv "$unpacked/lib/vscode" "$dest"
mv "$unpacked/lib/node" "$dest/node"

# Copilot's native agent is 220 MB and AI features are off in vscode-settings.json.
# Its JavaScript package stays: the server imports it at start.
rm -rf "$dest"/node_modules/@microsoft/copilot-sdk-linux-* "$dest/extensions/copilot"

# code-server moves user settings from the browser to the server's disk, and builds
# their URI without an authority, so an open editor never sees them change. VS Code's
# own location is put back: the watcher's /preload and /theme write there, and a
# person the session is shared with keeps settings of their own.
workbench="$dest/out/vs/code/browser/workbench/workbench.js"
sed -i -E 's/(get userRoamingDataHome\(\)\{return )[A-Za-z0-9_$]+\(([A-Za-z0-9_$]+)\.file\(this\.userDataPath\)\.with\(\{scheme:([A-Za-z0-9_$]+)\.vscodeRemote\}\),"User"\)\}/\1\2.file("\/User").with({scheme:\3.vscodeUserData})}/' "$workbench"
grep -qE 'get userRoamingDataHome\(\)\{return [A-Za-z0-9_$]+\.file\("/User"\)\.with\(\{scheme:[A-Za-z0-9_$]+\.vscodeUserData\}\)\}' "$workbench" || {
    echo "ERROR: code-server's userRoamingDataHome has changed; update the replacement in docker/base/ide/install.sh" >&2
    exit 1
}

chmod -R 755 "$dest"
