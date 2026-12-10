#!/bin/bash
# Starts opencode for a session (Agents::OpencodeAdapter#session_command); arguments go to
# opencode.
#
# The credential arrives as an export file (Agents::OpencodeAdapter#credential_files). It is
# imported and deleted before the agent starts, and the sidecar copies the stored row back
# out whenever opencode renews it, for the write-back. A restored session's conversation is
# imported the same way, and the launch command names it with `--session`.
set -u

[ -f "$HOME/.aixle/opencode-import.json" ] && /opt/aixle/opencode-import
[ -d "$HOME/.aixle/opencode-conversation" ] && /opt/aixle/opencode-conversation load

# Once per container: an interactive session's person may start opencode again from the shell.
pid_file="$HOME/.aixle/opencode-sync.pid"
if ! { [ -f "$pid_file" ] && kill -0 "$(cat "$pid_file")" 2>/dev/null; }; then
  nohup /opt/aixle/opencode-sync >/dev/null 2>>"$HOME/.aixle/opencode-sync.log" &
  echo $! >"$pid_file"
fi

exec opencode "$@"
