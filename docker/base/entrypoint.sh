#!/bin/bash
set -e

# =============================================================================
# Shared Agent Container Entrypoint
#
# Starts:
#   - MITM proxy for API request logging
#   - Watcher service (HTTP: sign-in status, credential write-back, editor state)
#   - OpenVSCode Server (IDE)
#   - ttyd web terminal with tmux session persistence
#
# Configuration (env vars set by each agent Dockerfile):
#   AGENT_NAME      - Display name (default: "Agent")
#   API_KEY_VAR     - Name of API key env var to validate (optional)
#   TTYD_CMD        - CLI command, set at runtime by strategy (default: "bash")
# =============================================================================

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# Configuration
TTYD_PORT="${TTYD_PORT:-7681}"
WATCHER_PORT="${WATCHER_PORT:-4040}"
WORKSPACE="${WORKSPACE:-/workspace}"
AGENT_NAME="${AGENT_NAME:-Agent}"

# Ensure HOME config directories exist (may be tmpfs mounted)
mkdir -p "$HOME/.config" 2>/dev/null || true

# -----------------------------------------------------------------------------
# Setup workspace
# -----------------------------------------------------------------------------
mkdir -p "$WORKSPACE/repo" "$WORKSPACE/outputs"

# Clone repo if URL provided
if [ -n "$REPO_URL" ]; then
    echo -e "${CYAN}📦 Cloning repository...${NC}"
    if [ -n "$REPO_BRANCH" ]; then
        git clone --depth 1 -b "$REPO_BRANCH" "$REPO_URL" "$WORKSPACE/repo" 2>/dev/null || {
            echo -e "${YELLOW}⚠️  Failed to clone repo${NC}"
        }
    else
        git clone --depth 1 "$REPO_URL" "$WORKSPACE/repo" 2>/dev/null || {
            echo -e "${YELLOW}⚠️  Failed to clone repo${NC}"
        }
    fi
fi

# Copy step-specific prompt file if available (e.g. CLAUDE.md for pipeline steps)
if [ -n "$STEP_NAME" ] && [ -f "/prompts/${STEP_NAME}.md" ]; then
    cp "/prompts/${STEP_NAME}.md" "$WORKSPACE/CLAUDE.md"
    echo -e "${GREEN}✅ Loaded prompt: ${STEP_NAME}${NC}"
fi

# -----------------------------------------------------------------------------
# Start the session's services: MITM proxy, watcher, OpenVSCode Server, tmux
# and ttyd. The script ends in "Container ready."; the support container of a
# host-mode session runs the same script.
# -----------------------------------------------------------------------------
source /opt/aixle/host-support.sh

# -----------------------------------------------------------------------------
# Handle shutdown
# -----------------------------------------------------------------------------
cleanup() {
    echo -e "${YELLOW}Shutting down...${NC}"
    aixle_stop_services
    exit 0
}

trap cleanup SIGTERM SIGINT

# Keep container running or execute provided command
if [ $# -gt 0 ]; then
    exec "$@"
else
    wait -n $WATCHER_PID $TTYD_PID $VSCODE_PID 2>/dev/null || true
    cleanup
fi
