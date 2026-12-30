#!/bin/bash
# Hands OpenCode the credential Flow wrote to ~/.aixle/opencode-import.json, then deletes the
# file. Run by /opt/aixle/opencode-session before OpenCode starts, and exec'd into a running
# session to give it a renewed token or a new sign-in (Agents::OpencodeAdapter#deliver_credential).
#
# `opencode auth import` only adds: it skips an id OpenCode already holds, leaves a second
# sign-in to the same provider inactive, and exits 0 for both. So a credential for a provider
# OpenCode already has replaces the value of the row in use, which OpenCode reads again on
# every model request. The row keeps its id, because the running session refers to it by that.
set -u
umask 077

import_file="$HOME/.aixle/opencode-import.json"
nothing_to_replace=3

[ -f "$import_file" ] || exit 1

# Errors are dropped here and below: a schema error quotes the file, tokens included.
python3 - "$import_file" "$nothing_to_replace" 2>/dev/null <<'PY'
import json
import os
import sqlite3
import sys
import time

nothing_to_replace = int(sys.argv[2])
(entry,) = json.load(open(sys.argv[1]))
path = os.environ.get("OPENCODE_DB", os.path.expanduser("~/.local/share/opencode/opencode.db"))
if not os.path.exists(path):
    sys.exit(nothing_to_replace)

db = sqlite3.connect(path, timeout=10)
with db:
    if not db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'credential'").fetchone():
        sys.exit(nothing_to_replace)
    row = db.execute(
        "SELECT id FROM credential WHERE integration_id = ? "
        "ORDER BY active DESC, time_created DESC, id DESC LIMIT 1",
        (entry["integrationID"],),
    ).fetchone()
    if row is None:
        sys.exit(nothing_to_replace)
    db.execute(
        "UPDATE credential SET label = ?, value = ?, time_updated = ? WHERE id = ?",
        (entry.get("label") or entry["integrationID"], json.dumps(entry["value"]), int(time.time() * 1000), row[0]),
    )
PY
status=$?

if [ "$status" -eq "$nothing_to_replace" ]; then
  . /opt/aixle/opencode-env
  opencode auth import "$import_file" --standalone </dev/null >/dev/null 2>&1
  status=$?
fi

rm -f "$import_file"
[ "$status" -eq 0 ] || echo "Aixle Flow could not hand OpenCode its sign-in." >&2
exit "$status"
