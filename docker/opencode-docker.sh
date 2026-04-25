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
    -v "$PROJECT:/home/opencode/workspace"
    -v "opencode-config:/home/opencode/.config/opencode"
    -v "opencode-data:/home/opencode/.local/share/opencode"
)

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

docker run "${docker_args[@]}" "${PROJECTOR_IMAGE:-opencode}" "${@:2}"

