#!/bin/bash
# Carries an opencode conversation across a suspend. opencode keeps its conversations in the
# SQLite database that also holds its credentials, so Flow saves an export of the conversation,
# never the database (Agents::OpencodeAdapter#conversation_paths).
#
#   save  exports the newest conversation in /workspace to ~/.aixle/opencode-conversation/<id>.json
#         and prints its id. Sessions::Checkpoint runs it, then archives that directory.
#   load  imports what Sessions::Restore put back there and deletes it. /opt/aixle/opencode-session
#         runs it before opencode starts. An imported conversation brings the token and cost
#         totals of the sessions before, which opencode keeps adding to; they are written to
#         ~/.aixle/opencode-usage-baseline.json, so cleanup does not count them again
#         (Agents::OpencodeAdapter#collect_usage).
set -u
umask 077

dir="$HOME/.aixle/opencode-conversation"
baseline="$HOME/.aixle/opencode-usage-baseline.json"

. /opt/aixle/opencode-env

case "${1:-}" in
  save)
    cd /workspace || exit 1
    id=$(opencode session list --standalone --format json -n 1 </dev/null 2>/dev/null |
      python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["id"])' 2>/dev/null)
    [ -n "$id" ] || exit 0
    mkdir -p "$dir" && rm -f "$dir"/*.json
    if opencode session export --standalone "$id" </dev/null >"$dir/$id.json" 2>/dev/null; then
      echo "$id"
    else
      rm -f "$dir/$id.json"
    fi
    ;;
  load)
    for file in "$dir"/*.json; do
      [ -f "$file" ] || continue
      if opencode session import --standalone --directory "$PWD" "$file" </dev/null >/dev/null 2>&1; then
        python3 - "$file" "$baseline" <<'PY'
import json, os, sys

info = json.load(open(sys.argv[1]))["info"]
tokens = info.get("tokens") or {}
cache = tokens.get("cache") or {}
rows = json.load(open(sys.argv[2])) if os.path.exists(sys.argv[2]) else []
rows.append({
    "id": info["id"],
    "cost": info.get("cost") or 0,
    "tokens": {
        "input": tokens.get("input") or 0,
        "output": tokens.get("output") or 0,
        "reasoning": tokens.get("reasoning") or 0,
        "cacheRead": cache.get("read") or 0,
        "cacheWrite": cache.get("write") or 0,
    },
})
with open(sys.argv[2], "w") as handle:
    json.dump(rows, handle)
PY
      else
        echo "Aixle Flow could not bring back the earlier opencode conversation." >&2
      fi
      rm -f "$file"
    done
    ;;
  *)
    echo "usage: opencode-conversation save|load" >&2
    exit 2
    ;;
esac
