#!/bin/bash
# =============================================================================
# The services of a session: the MITM proxy, the watcher, the VS Code server,
# the agent's tmux session and the ttyd terminals.
#
# Two callers, one script (docs/design/agent-runtimes/runner-host-mode.md §3.5):
#   - entrypoint.sh sources it in an agent container;
#   - the runner runs it as the command of the support container of a host-mode
#     session, where the agent's CLI runs on the machine and these services stay in
#     the container.
#
# What differs is parameterised, not forked. Unset, every variable below leaves the
# agent container as it has always been.
#
#   AIXLE_BIND_HOST    interface every service listens on. Unset: all interfaces.
#                      The support container shares the machine's network, so it
#                      sets 127.0.0.1: ttyd -W has no password.
#   AIXLE_HOST_ROOT    where the machine's root is mounted (/host). Set: the pane
#                      log and the pasted images are written through it, and the
#                      pane log does not go to /proc/1/fd/1.
#   AIXLE_PANE_SHELL   the pane's shell (default: bash). The support container
#                      sets host-shell, which enters the machine's namespaces.
#   AIXLE_ENV_FILE     the session's environment file on the machine, which
#                      host-shell reads through AIXLE_HOST_ROOT.
#   AIXLE_IDE_UID      run the VS Code server as this uid, not as the script's.
#   AIXLE_HOST_SUPPORT "true": see start-mitm.sh.
#
# Needs TTYD_PORT, VIEW_PORT, WATCHER_PORT, VSCODE_PORT, WORKSPACE, ROUTE_TOKEN
# and VSCODE_TOKEN, as the entrypoint's environment has them.
# =============================================================================

# The entrypoint has set these; run as a command, the script sets them itself.
GREEN="${GREEN-\033[0;32m}"
YELLOW="${YELLOW-\033[1;33m}"
CYAN="${CYAN-\033[0;36m}"
NC="${NC-\033[0m}"
TTYD_PORT="${TTYD_PORT:-7681}"
WATCHER_PORT="${WATCHER_PORT:-4040}"
WORKSPACE="${WORKSPACE:-/workspace}"

# -----------------------------------------------------------------------------
# Start MITM proxy
# -----------------------------------------------------------------------------
source /opt/mitm/start-mitm.sh

# -----------------------------------------------------------------------------
# Start Watcher Service
# -----------------------------------------------------------------------------
cd /opt/watcher
if [ -n "$AIXLE_HOST_ROOT" ]; then
    export UPLOAD_DIR="$AIXLE_HOST_ROOT/tmp/aixle-uploads" UPLOAD_REPORT_DIR="/tmp/aixle-uploads"
fi
WATCHER_PORT="$WATCHER_PORT" WATCHER_HOST="${AIXLE_BIND_HOST:-0.0.0.0}" node index.js > /dev/null 2>&1 &
WATCHER_PID=$!
cd "$WORKSPACE"

sleep 1
if kill -0 $WATCHER_PID 2>/dev/null; then
    echo -e "${GREEN}✅ Watcher ready${NC}"
else
    echo -e "${YELLOW}⚠  Watcher failed${NC}"
fi

# -----------------------------------------------------------------------------
# Start the VS Code server (IDE)
# -----------------------------------------------------------------------------
VSCODE_PORT="${VSCODE_PORT:-8443}"
SERVER_BASE_PATH="/t/${ROUTE_TOKEN}/ide"

IDE_HOME="$HOME/.code-server"
VSCODE_DATA_DIR="$IDE_HOME/data"
mkdir -p "$VSCODE_DATA_DIR/Machine" "$VSCODE_DATA_DIR/User"
# Remote-machine settings outrank the browser's user settings, where the session
# page sets the theme (watcher /preload), so the theme must not be pinned here.
jq 'del(."workbench.colorTheme")' /opt/code-server/default-settings.json > "$VSCODE_DATA_DIR/Machine/settings.json"
cp /opt/code-server/default-settings.json "$VSCODE_DATA_DIR/User/settings.json"

# A host-mode session's IDE terminal is the pane's shell, which enters the machine's
# namespaces and needs root: sudo hands it to the IDE's user, for that one script.
# The script's two settings go in a file because sudo drops the environment.
if [ -n "$AIXLE_PANE_SHELL" ]; then
    printf 'AIXLE_HOST_ROOT=%s\nAIXLE_ENV_FILE=%s\n' "$AIXLE_HOST_ROOT" "$AIXLE_ENV_FILE" > /etc/aixle-host-shell.conf
    for settings in "$VSCODE_DATA_DIR/Machine/settings.json" "$VSCODE_DATA_DIR/User/settings.json"; do
        jq --arg shell "$AIXLE_PANE_SHELL" \
            '. + {"terminal.integrated.profiles.linux": {"host": {"path": "sudo", "args": ["-n", $shell]}}, "terminal.integrated.defaultProfile.linux": "host"}' \
            "$settings" > "$settings.tmp" && mv "$settings.tmp" "$settings"
    done
    if [ -n "$AIXLE_IDE_UID" ]; then
        printf '#%s ALL=(root) NOPASSWD: %s\n' "$AIXLE_IDE_UID" "$AIXLE_PANE_SHELL" > /etc/sudoers.d/aixle-host-shell
        chmod 0440 /etc/sudoers.d/aixle-host-shell
    fi
fi

IDE_AS=()
if [ -n "$AIXLE_IDE_UID" ]; then
    # Files saved from the editor belong to the agent's user on the machine.
    chown -R "$AIXLE_IDE_UID:$AIXLE_IDE_UID" "$IDE_HOME" 2>/dev/null || true
    IDE_AS=(setpriv --reuid "$AIXLE_IDE_UID" --regid "$AIXLE_IDE_UID" --clear-groups)
fi

"${IDE_AS[@]}" /opt/code-server/bin/code-server-oss \
    --server-data-dir "$IDE_HOME" \
    --port "$VSCODE_PORT" \
    --host "${AIXLE_BIND_HOST:-0.0.0.0}" \
    --server-base-path "$SERVER_BASE_PATH" \
    --connection-token "$VSCODE_TOKEN" \
    --default-folder /workspace \
    --disable-workspace-trust \
    --disable-update-check \
    --disable-telemetry \
    > /dev/null 2>&1 &
VSCODE_PID=$!

sleep 1
if kill -0 $VSCODE_PID 2>/dev/null; then
    echo -e "${GREEN}✅ IDE ready on port ${VSCODE_PORT}${NC}"
else
    echo -e "${YELLOW}⚠  IDE failed to start${NC}"
fi

# -----------------------------------------------------------------------------
# Start tmux session + ttyd Web Terminal
#
# TTYD_CMD is set by the container strategy at creation time.
# Start tmux with bash first, then send the command so the shell owns the TTY.
#
# TMUX_TMPDIR ensures tmux socket lives on a tmpfs/ramfs, which is required
# on some K8s overlay filesystems that don't support Unix domain sockets.
# -----------------------------------------------------------------------------
export TMUX_TMPDIR="/dev/shm/tmux"
mkdir -p "$TMUX_TMPDIR" && chmod 777 "$TMUX_TMPDIR"
tmux -u new -d -s agent "${AIXLE_PANE_SHELL:-bash}"
# Single pipe on the agent pane: stream raw PTY output to the container log
# (/proc/1/fd/1) AND capture it (ANSI preserved) to a file the session-cleanup
# collector uploads as the replayable terminal_output.log. tmux allows only one
# pipe per pane, so both sinks must share this one `tee`.
#
# The filter in front of the tee removes the session's own secrets before either
# sink sees them. /proc/1/fd/1 is the container's stdout and therefore the cluster's
# log stack, which nothing scrubbed until now — the collector-side pass could only
# ever clean the copy it pulled out.
#
# It degrades to the bare tee rather than risking the pane: a pipeline whose first
# stage cannot start captures nothing, and a session with no terminal output is one
# the no-output watchdog reaps half an hour later.
#
# On a host-mode session the log is the machine's /tmp/terminal_output.log, which
# the runner's `logs` op and the collectors read by that name, and there is no
# container log to feed.
if [ -n "$AIXLE_HOST_ROOT" ]; then
    : >> "$AIXLE_HOST_ROOT/tmp/terminal_output.log"
    chmod 0666 "$AIXLE_HOST_ROOT/tmp/terminal_output.log" 2>/dev/null || true
    PANE_SINK="tee -a $AIXLE_HOST_ROOT/tmp/terminal_output.log > /dev/null"
else
    PANE_SINK="tee -a /tmp/terminal_output.log > /proc/1/fd/1"
fi
if command -v python3 >/dev/null 2>&1 && python3 -c "import sys; sys.path.insert(0, '/opt/mitm'); import aixle_redact" 2>/dev/null; then
    PANE_SINK="python3 -u /opt/mitm/redact-stream.py | ${PANE_SINK}"
else
    echo -e "${YELLOW}⚠  Secret redaction filter unavailable — pane output is captured unfiltered${NC}"
fi
tmux pipe-pane -t agent "$PANE_SINK"
if [ -n "$TTYD_CMD" ] && [ "$TTYD_CMD" != "bash" ]; then
    tmux send-keys -t agent "$TTYD_CMD" Enter
fi
echo -e "${GREEN}✅ tmux session ready${NC}"

TTYD_BIND=()
if [ -n "$AIXLE_BIND_HOST" ]; then
    TTYD_BIND=(-i "$AIXLE_BIND_HOST")
fi

ttyd -W "${TTYD_BIND[@]}" -p "$TTYD_PORT" tmux -u attach -t agent &
TTYD_PID=$!

# The terminal everyone but the session's owner is routed to: ttyd refuses
# input (-R) and the tmux client is read-only (-r), so watching a shell can
# never become typing into it — the container holds its owner's credentials.
VIEW_PORT="${VIEW_PORT:-7682}"
ttyd -R "${TTYD_BIND[@]}" -p "$VIEW_PORT" tmux -u attach -r -t agent &
VIEW_PID=$!

sleep 1
if kill -0 $TTYD_PID 2>/dev/null; then
    echo -e "${GREEN}✅ Web terminal ready${NC}"
else
    echo -e "${YELLOW}⚠  Web terminal failed to start${NC}"
fi

echo -e "${GREEN}Container ready.${NC}"

# Stops what this script started. The entrypoint's own cleanup calls it.
aixle_stop_services() {
    kill $MITM_PID 2>/dev/null || true
    kill $WATCHER_PID 2>/dev/null || true
    kill $TTYD_PID 2>/dev/null || true
    kill $VIEW_PID 2>/dev/null || true
    kill $VSCODE_PID 2>/dev/null || true
}

# Run as the support container's command (not sourced): wait for the services and
# stop them on SIGTERM, as the entrypoint does. A dead mitmdump ($MITM_PID, empty when
# MITM_DISABLED) ends the container too, so `status` reports it instead of the agent
# failing on a dead proxy port.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    trap 'echo -e "${YELLOW}Shutting down...${NC}"; aixle_stop_services; exit 0' SIGTERM SIGINT
    wait -n $WATCHER_PID $TTYD_PID $VSCODE_PID $MITM_PID 2>/dev/null || true
    aixle_stop_services
fi
