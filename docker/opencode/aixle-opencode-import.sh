#!/bin/bash
# Imports the credential Flow wrote to ~/.aixle/opencode-import.json into opencode's database,
# then deletes the file. Run by /opt/aixle/opencode-session before opencode starts, and exec'd
# into a running session to hand it a renewed token (Agents::OpencodeAdapter#deliver_credential).
set -u

import_file="$HOME/.aixle/opencode-import.json"

[ -f "$import_file" ] || exit 1

. /opt/aixle/opencode-env

# opencode's own output is dropped: a schema error quotes the file, tokens included.
opencode auth import "$import_file" --standalone </dev/null >/dev/null 2>&1
status=$?
rm -f "$import_file"
[ "$status" -eq 0 ] || echo "Aixle Flow could not hand opencode its sign-in." >&2
exit "$status"
