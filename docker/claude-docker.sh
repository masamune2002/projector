#!/usr/bin/env bash
# claude-docker.sh — launch Claude Code in a container
#
# Usage:
#   claude-docker                   # start or attach (current directory)
#   claude-docker ~/other/proj      # start with a different project
#   claude-docker stop              # stop container for current directory
#   claude-docker stop ~/other/proj # stop container for a different project
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Target remote Docker daemon if configured
if [ -n "${PROJECTOR_DOCKER_HOST:-}" ]; then
    export DOCKER_HOST="$PROJECTOR_DOCKER_HOST"
fi

# Container name derived from project directory
project_name() {
    basename "$(cd "${1:-.}" && pwd)" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g'
}

# Stop command — handle before treating $1 as a path
if [ "${1:-}" = "stop" ]; then
    CONTAINER_NAME="claude-$(project_name "${2:-.}")"
    docker stop "$CONTAINER_NAME" 2>/dev/null && echo "Stopped $CONTAINER_NAME" || echo "Not running: $CONTAINER_NAME"
    exit 0
fi

CONTAINER_NAME="claude-$(project_name "${1:-.}")"

# If container is already running, just attach
if docker ps --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}$"; then
    echo "Attaching to $CONTAINER_NAME..."
    docker attach "$CONTAINER_NAME"
    exit 0
fi

# Remove stopped container with same name if it exists
docker rm "$CONTAINER_NAME" 2>/dev/null || true

PROJECT="${1:-.}"
PROJECT="$(cd "$PROJECT" && pwd)"

# Remote Docker host support
source "$SCRIPT_DIR/lib-remote.sh"

docker_args=(
    -it
    --name "$CONTAINER_NAME"
    -v "claude-config:/home/claude/.claude"
)

# Project mount: volume (default) or copy-on-start
DOCKER_CMD=()
if [ -n "${PROJECTOR_COPY_WORKSPACE:-}" ]; then
    docker_args+=(
        -v "$PROJECT:/tmp/project-src:ro"
        --entrypoint ""
    )
    DOCKER_CMD=(bash -c "cp -a /tmp/project-src/. /home/claude/workspace/ && rm -f /home/claude/workspace/.sandbox.pids && echo '{\"hasCompletedOnboarding\":true,\"installMethod\":\"native\"}' > /home/claude/.claude.json && exec /home/claude/.local/bin/claude \"\$@\"" --)
else
    docker_args+=(-v "$PROJECT:/home/claude/workspace")
fi

# Expose ports if a docker-compose or known services config exists
#if [ -f "$PROJECT/docker-compose.yml" ] || [ -f "$PROJECT/docker-compose.dev.yml" ]; then
#    docker_args+=(
#        -p 5173:5173
#        -p 8000:8000
#        -p 4000:4000
#    )
#fi

# Screenshots directory (use llm/screenshots if it exists, otherwise ~/screenshots)
if [ "$PROJECTOR_IS_REMOTE" = false ]; then
    if [ -d "$PROJECT/llm/screenshots" ]; then
        docker_args+=(-v "$PROJECT/llm/screenshots:/home/claude/screenshots")
    elif [ -d "$PROJECT/screenshots" ]; then
        docker_args+=(-v "$PROJECT/screenshots:/home/claude/screenshots")
    else
        mkdir -p "$HOME/screenshots"
        docker_args+=(-v "$HOME/screenshots:/home/claude/screenshots")
    fi
fi

# SSH agent forwarding or direct key mount (local only)
if [ "$PROJECTOR_IS_REMOTE" = false ]; then
    if [ -S "${SSH_AUTH_SOCK:-}" ]; then
        docker_args+=(
            -v "$SSH_AUTH_SOCK:/tmp/ssh-agent.sock"
            -e SSH_AUTH_SOCK=/tmp/ssh-agent.sock
        )
    else
        docker_args+=(
            -v "$HOME/.ssh:/home/claude/.ssh:ro"
        )
    fi
fi

# Git identity
docker_args+=(
    -e "GIT_AUTHOR_NAME=$(git config user.name)"
    -e "GIT_AUTHOR_EMAIL=$(git config user.email)"
    -e "GIT_COMMITTER_NAME=$(git config user.name)"
    -e "GIT_COMMITTER_EMAIL=$(git config user.email)"
)

# PostgreSQL data directory mount
if [ -n "${PROJECTOR_PGDATA:-}" ]; then
    PROJECTOR_PGDATA="${PROJECTOR_PGDATA/#\~/$HOME}"
    if [ "$PROJECTOR_IS_REMOTE" = false ]; then
        mkdir -p "$PROJECTOR_PGDATA"
    fi
    docker_args+=(-v "$PROJECTOR_PGDATA:/var/lib/postgresql/data")
fi

# Dangerously skip Claude Code permission prompts
CLAUDE_EXTRA_ARGS=""
if [ -n "${PROJECTOR_DANGEROUSLY_SKIP_PERMISSIONS:-}" ]; then
    CLAUDE_EXTRA_ARGS="--dangerously-skip-permissions"
fi

# Network mode: static IP on the projector bridge (all ports reachable at the IP)
if [ -n "${PROJECTOR_IP:-}" ]; then
    docker_args+=(--network projector --ip "$PROJECTOR_IP")
# Legacy host-only port exposure: PROJECTOR_PORTS="3000 5173:5173"
elif [ -n "${PROJECTOR_PORTS:-}" ]; then
    for p in $PROJECTOR_PORTS; do
        case "$p" in
            *:*) docker_args+=(-p "127.0.0.1:${p%:*}:${p#*:}") ;;
            *)   docker_args+=(-p "127.0.0.1:${p}:${p}") ;;
        esac
    done
fi

docker run "${docker_args[@]}" "${PROJECTOR_IMAGE:-claude-code}" ${DOCKER_CMD[@]+"${DOCKER_CMD[@]}"} $CLAUDE_EXTRA_ARGS "${@:2}"

