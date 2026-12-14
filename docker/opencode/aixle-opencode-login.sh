#!/bin/bash
# The login terminal's command (ContainerStrategies::AgentBaseStrategy::AUTH_COMMANDS).
#
# OpenCode asks which provider and which method; this keeps what it stored only when Flow
# can run sessions on it, and only then writes the export the watcher waits for
# (Agents::OpencodeAdapter#auth_file_paths). Agents::OpencodeAdapter#extract_credentials
# applies the same rules to what it reads back.
set -u

export_file="$HOME/.aixle/opencode-auth.json"
mkdir -p "$HOME/.aixle" && chmod 700 "$HOME/.aixle"

while true; do
  rm -f "$HOME/.local/share/opencode/opencode.db" "$HOME/.local/share/opencode/opencode.db-wal" \
    "$HOME/.local/share/opencode/opencode.db-shm"

  if ! opencode auth login --standalone; then
    echo
    echo "Sign-in did not finish. Press Enter to try again."
    read -r _
    continue
  fi

  candidate="$(mktemp "$HOME/.aixle/.opencode-auth.XXXXXX")"
  chmod 600 "$candidate"
  opencode auth export --standalone </dev/null >"$candidate" 2>/dev/null

  if verdict="$(python3 - "$candidate" <<'PY'
import json
import sys

entries = json.load(open(sys.argv[1]))
if len(entries) != 1:
    print(f"OpenCode stored {len(entries)} credentials; sign in to exactly one provider.")
    sys.exit(1)
entry = entries[0]
kind = (entry.get("value") or {}).get("type")
integration = entry.get("integrationID")
if kind == "external":
    print(f"{integration} signs in through a cloud profile on this machine, which Aixle Flow does not support yet. "
          "Use an API key, or another provider.")
    sys.exit(1)
if kind == "oauth" and integration == "litellm":
    print("Aixle Flow runs LiteLLM on an API key for now. Choose \"LiteLLM API key\".")
    sys.exit(1)
if kind not in ("key", "oauth") or integration == "digitalocean":
    print(f"Aixle Flow cannot run sessions on this {integration} sign-in. Use an API key, or another provider.")
    sys.exit(1)
print(entry.get("label") or integration)
PY
  )"; then
    mv "$candidate" "$export_file"
    echo
    echo "Signed in: $verdict. Aixle Flow saves it when you finish."
    exit 0
  fi

  rm -f "$candidate"
  echo
  echo "$verdict"
  echo "Press Enter to choose again."
  read -r _
done
