# lib-remote.sh — Remote Docker host support (sourced by launcher scripts)
# Expects: PROJECT (local project path), PROJECTOR_DOCKER_HOST, PROJECTOR_COPY_WORKSPACE,
#           PROJECTOR_REMOTE_PROJECT to be set (or empty) before sourcing.

# Export DOCKER_HOST so all docker commands target the remote daemon
if [ -n "${PROJECTOR_DOCKER_HOST:-}" ]; then
    export DOCKER_HOST="$PROJECTOR_DOCKER_HOST"
fi

# Resolve PROJECT path for remote Docker host
if [ -n "${DOCKER_HOST:-}" ]; then
    if [ -n "${PROJECTOR_COPY_WORKSPACE:-}" ]; then
        # Copy mode: rsync local project to remote temp dir, then mount that
        REMOTE_SSH="${DOCKER_HOST#ssh://}"
        REMOTE_TMP="/tmp/projector-$(basename "$PROJECT")"
        echo "Syncing project to remote ($REMOTE_SSH:$REMOTE_TMP)..."
        rsync -az --delete "$PROJECT/" "$REMOTE_SSH:$REMOTE_TMP/"
        PROJECT="$REMOTE_TMP"
    elif [ -n "${PROJECTOR_REMOTE_PROJECT:-}" ]; then
        # Mount mode: use the specified remote path directly
        PROJECT="${PROJECTOR_REMOTE_PROJECT/#\~/$HOME}"
    fi
    PROJECTOR_IS_REMOTE=true
else
    PROJECTOR_IS_REMOTE=false
fi
