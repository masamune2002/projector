#!/usr/bin/env bash
# opencode-docker.sh — launch OpenCode in a container
#
# Usage:
#   opencode-docker              # start or attach (current directory)
#   opencode-docker ~/other/proj # start with a different project
#   opencode-docker stop         # stop the container
#   opencode-docker stop ~/proj  # stop container for a different project
set -euo pipefail

# Container name derived from project directory
project_name() {
    basename "$(cd "${1:-.}" && pwd)" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g'
}

# Stop command — handle before treating $1 as a path
if [ "${1:-}" = "stop" ]; then
    CONTAINER_NAME="opencode-$(project_name "${2:-.}")"
    docker stop "$CONTAINER_NAME" 2>/dev/null && echo "Stopped $CONTAINER_NAME" || echo "Not running: $CONTAINER_NAME"
    exit 0
fi

CONTAINER_NAME="opencode-$(project_name "${1:-.}")"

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

docker_args=(
    -it
    --name "$CONTAINER_NAME"
    -v "opencode-config:/home/opencode/.config/opencode"
    -v "opencode-data:/home/opencode/.local/share/opencode"
)

# Project mount: volume (default) or copy-on-start
DOCKER_CMD=()
if [ -n "${PROJECTOR_COPY_WORKSPACE:-}" ]; then
    docker_args+=(
        -v "$PROJECT:/tmp/project-src:ro"
        --entrypoint ""
    )
    DOCKER_CMD=(bash -c "cp -a /tmp/project-src/. /home/opencode/workspace/ && exec opencode \"\$@\"" --)
else
    docker_args+=(-v "$PROJECT:/home/opencode/workspace")
fi

# SSH agent forwarding or direct key mount
if [ -S "${SSH_AUTH_SOCK:-}" ]; then
    docker_args+=(
        -v "$SSH_AUTH_SOCK:/tmp/ssh-agent.sock"
        -e SSH_AUTH_SOCK=/tmp/ssh-agent.sock
    )
else
    docker_args+=(
        -v "$HOME/.ssh:/home/opencode/.ssh:ro"
    )
fi

# Git identity
docker_args+=(
    -e "GIT_AUTHOR_NAME=$(git config user.name)"
    -e "GIT_AUTHOR_EMAIL=$(git config user.email)"
    -e "GIT_COMMITTER_NAME=$(git config user.name)"
    -e "GIT_COMMITTER_EMAIL=$(git config user.email)"
)

# OpenCode config (e.g. Ollama provider for local LLM projects)
if [ -n "${OPENCODE_CONFIG_CONTENT:-}" ]; then
    docker_args+=(
        --add-host=host.docker.internal:host-gateway
        -e "OPENCODE_CONFIG_CONTENT=$OPENCODE_CONFIG_CONTENT"
    )
fi

# PostgreSQL data directory mount
if [ -n "${PROJECTOR_PGDATA:-}" ]; then
    PROJECTOR_PGDATA="${PROJECTOR_PGDATA/#\~/$HOME}"
    mkdir -p "$PROJECTOR_PGDATA"
    docker_args+=(-v "$PROJECTOR_PGDATA:/var/lib/postgresql/data")
fi

# Host-only port exposure: PROJECTOR_PORTS="3000 5173:5173"
if [ -n "${PROJECTOR_PORTS:-}" ]; then
    for p in $PROJECTOR_PORTS; do
        case "$p" in
            *:*) docker_args+=(-p "127.0.0.1:${p%:*}:${p#*:}") ;;
            *)   docker_args+=(-p "127.0.0.1:${p}:${p}") ;;
        esac
    done
fi

docker run "${docker_args[@]}" "${PROJECTOR_IMAGE:-opencode}" ${DOCKER_CMD[@]+"${DOCKER_CMD[@]}"} "${@:2}"

