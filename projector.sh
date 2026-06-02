#!/usr/bin/env bash
set -euo pipefail

# ── Projector — Project Session Manager ──────────────────────────────────────

PROJECTOR_VERSION="0.4.0"
PROJECTOR_DIR="$(cd "$(dirname "$(readlink -f "$0" 2>/dev/null || realpath "$0" 2>/dev/null || echo "$0")")" && pwd)"
PROJECTOR_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/projector"
PROJECTOR_CONFIG_FILE="$PROJECTOR_CONFIG_DIR/.projector"
PROJECTOR_DOCKERFILES_DIR="$PROJECTOR_CONFIG_DIR/dockerfiles"

# ── Utility ──────────────────────────────────────────────────────────────────

die() { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }

# Expand ~ at the start of a string
expand_tilde() {
    local path="$1"
    if [[ "$path" == "~/"* ]]; then
        echo "${HOME}${path#\~}"
    elif [[ "$path" == "~" ]]; then
        echo "$HOME"
    else
        echo "$path"
    fi
}

# Collapse $HOME back to ~ for portable YAML output
collapse_home() {
    local path="$1"
    if [[ "$path" == "$HOME/"* ]]; then
        echo "~${path#$HOME}"
    elif [[ "$path" == "$HOME" ]]; then
        echo "~"
    else
        echo "$path"
    fi
}

# Convert a string to a kebab-case slug
to_slug() {
    echo "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g' | sed 's/--*/-/g' | sed 's/^-//;s/-$//'
}

# Convert a slug to a titlecased name
to_title() {
    echo "$1" | sed 's/-/ /g' | awk '{for(i=1;i<=NF;i++) $i=toupper(substr($i,1,1)) tolower(substr($i,2))}1'
}

# ── Config ───────────────────────────────────────────────────────────────────

create_default_config() {
    mkdir -p "$PROJECTOR_CONFIG_DIR"
    cat > "$PROJECTOR_CONFIG_FILE" << 'EOF'
# Projector configuration

# Base directory for new projects
projects_dir=~/Code

# Notes directory template — <project> is replaced with the project slug
notes_dir=~/Documents/Notes/Projects/<project>

# Path to LLM launcher scripts (default: docker/ in the projector repo)
# claude_launcher=~/Code/projector/docker/claude-docker.sh
# opencode_launcher=~/Code/projector/docker/opencode-docker.sh
# shelley_launcher=~/Code/projector/docker/shelley-docker.sh

# Base Docker image names (FROM line in overlay Dockerfiles)
claude_base_image=claude-code
opencode_base_image=opencode
shelley_base_image=shelley

# tmuxp profiles directory
profiles_dir=~/.config/tmuxp

# Ollama host URL for local LLM projects (as seen from inside Docker)
# ollama_host=http://host.docker.internal:11434

# Default host directory to mount as PostgreSQL data directory
# postgres_data_dir=~/docker/postgresql

# Remote Docker host (optional) — format: ssh://user@hostname
# When set, the wizard will offer running containers on this remote host.
# docker_host=ssh://user@moya
EOF
    echo "Created default config at $PROJECTOR_CONFIG_FILE"
}

load_config() {
    if [[ ! -f "$PROJECTOR_CONFIG_FILE" ]]; then
        create_default_config
    fi

    # Defaults
    PROJECTS_DIR="$HOME/Code"
    NOTES_DIR_TEMPLATE="$HOME/Documents/Notes/Projects/<project>"
    CLAUDE_LAUNCHER="$PROJECTOR_DIR/docker/claude-docker.sh"
    OPENCODE_LAUNCHER="$PROJECTOR_DIR/docker/opencode-docker.sh"
    SHELLEY_LAUNCHER="$PROJECTOR_DIR/docker/shelley-docker.sh"
    CLAUDE_BASE_IMAGE="claude-code"
    OPENCODE_BASE_IMAGE="opencode"
    SHELLEY_BASE_IMAGE="shelley"
    PROFILES_DIR="$HOME/.config/tmuxp"
    OLLAMA_HOST="http://host.docker.internal:11434"
    POSTGRES_DATA_DIR=""
    DOCKER_HOST_REMOTE=""

    while IFS='=' read -r key value; do
        # Skip comments and blank lines
        [[ -z "$key" || "$key" == \#* ]] && continue
        # Trim whitespace
        key="$(echo "$key" | xargs)"
        value="$(echo "$value" | xargs)"
        value="$(expand_tilde "$value")"

        case "$key" in
            projects_dir)       PROJECTS_DIR="$value" ;;
            notes_dir)          NOTES_DIR_TEMPLATE="$value" ;;
            claude_launcher)    CLAUDE_LAUNCHER="$value" ;;
            opencode_launcher)  OPENCODE_LAUNCHER="$value" ;;
            claude_base_image)  CLAUDE_BASE_IMAGE="$value" ;;
            opencode_base_image) OPENCODE_BASE_IMAGE="$value" ;;
            shelley_launcher)   SHELLEY_LAUNCHER="$value" ;;
            shelley_base_image) SHELLEY_BASE_IMAGE="$value" ;;
            profiles_dir)       PROFILES_DIR="$value" ;;
            ollama_host)        OLLAMA_HOST="$value" ;;
            postgres_data_dir)  POSTGRES_DATA_DIR="$value" ;;
            docker_host)        DOCKER_HOST_REMOTE="$value" ;;
        esac
    done < "$PROJECTOR_CONFIG_FILE"

    mkdir -p "$PROJECTOR_DOCKERFILES_DIR"
}

# ── Dependency checks ────────────────────────────────────────────────────────

check_deps() {
    local missing=()
    command -v tmux  >/dev/null || missing+=(tmux)
    command -v tmuxp >/dev/null || missing+=(tmuxp)
    if ! command -v fzf >/dev/null; then
        warn "fzf not found — fuzzy matching disabled, falling back to exact match"
        FZF_AVAILABLE=false
    else
        FZF_AVAILABLE=true
    fi
    if [[ ${#missing[@]} -gt 0 ]]; then
        die "Missing required dependencies: ${missing[*]}
Install them with your package manager, e.g.:
  sudo apt install ${missing[*]}
  # or: pip install tmuxp"
    fi
}

check_docker() {
    if ! command -v docker >/dev/null; then
        die "Docker is required for LLM-based projects but was not found.
Install it from https://docs.docker.com/get-docker/"
    fi
}

check_ollama() {
    if ! command -v ollama >/dev/null; then
        die "Ollama is required for local LLM projects but was not found.
Install it from https://ollama.com"
    fi
    if ! ollama list &>/dev/null; then
        die "Ollama does not appear to be running. Start it with: ollama serve"
    fi
    local model_count
    model_count="$(ollama list 2>/dev/null | tail -n +2 | wc -l)"
    if [[ "$model_count" -eq 0 ]]; then
        die "No Ollama models found. Pull one first, e.g.: ollama pull qwen3:14b"
    fi
}

# ── Network ──────────────────────────────────────────────────────────────────

PROJECTOR_NETWORK="projector"
PROJECTOR_SUBNET="172.20.0.0/16"
PROJECTOR_NETWORK_STATE="$PROJECTOR_CONFIG_DIR/network.state"

# Create the projector Docker network if it doesn't exist
ensure_projector_network() {
    if docker network inspect "$PROJECTOR_NETWORK" &>/dev/null; then
        return
    fi
    echo "Creating Docker network '$PROJECTOR_NETWORK' (subnet $PROJECTOR_SUBNET)..."
    docker network create --subnet "$PROJECTOR_SUBNET" "$PROJECTOR_NETWORK"
}

# Allocate a static IP for a project slug; prints the IP
allocate_ip() {
    local slug="$1"

    # If already allocated, return existing IP
    local existing
    existing="$(get_project_ip "$slug")"
    if [[ -n "$existing" ]]; then
        echo "$existing"
        return
    fi

    # Find the highest IP in use, start at .10 (.1 is the gateway)
    local next=10
    if [[ -f "$PROJECTOR_NETWORK_STATE" ]]; then
        local max
        max="$(awk '{split($2,a,"."); if(a[4]>m) m=a[4]} END{print m+0}' "$PROJECTOR_NETWORK_STATE")"
        if (( max >= next )); then
            next=$(( max + 1 ))
        fi
    fi

    local ip="172.20.0.$next"
    echo "$slug $ip" >> "$PROJECTOR_NETWORK_STATE"
    echo "$ip"
}

# Release a project's IP allocation
release_ip() {
    local slug="$1"
    [[ -f "$PROJECTOR_NETWORK_STATE" ]] || return 0
    local tmp
    tmp="$(grep -v "^${slug} " "$PROJECTOR_NETWORK_STATE" || true)"
    echo "$tmp" > "$PROJECTOR_NETWORK_STATE"
}

# Look up a project's allocated IP (empty if none)
get_project_ip() {
    local slug="$1"
    [[ -f "$PROJECTOR_NETWORK_STATE" ]] || return 0
    awk -v s="$slug" '$1==s {print $2; exit}' "$PROJECTOR_NETWORK_STATE"
}

# Add an /etc/hosts entry for a project (idempotent, requires sudo)
add_hosts_entry() {
    local ip="$1" slug="$2"
    if grep -q "# projector:${slug}$" /etc/hosts 2>/dev/null; then
        return
    fi
    echo "Adding /etc/hosts entry: $ip $slug"
    echo "$ip $slug  # projector:${slug}" | sudo tee -a /etc/hosts >/dev/null
}

# Remove a project's /etc/hosts entry (requires sudo)
remove_hosts_entry() {
    local slug="$1"
    if ! grep -q "# projector:${slug}$" /etc/hosts 2>/dev/null; then
        return
    fi
    echo "Removing /etc/hosts entry for $slug..."
    sudo sed -i.bak "/# projector:${slug}$/d" /etc/hosts
}

# ── Profile helpers ──────────────────────────────────────────────────────────

# List all profile slugs
list_slugs() {
    if [[ ! -d "$PROFILES_DIR" ]]; then
        return
    fi
    for f in "$PROFILES_DIR"/*.yaml "$PROFILES_DIR"/*.yml; do
        [[ -f "$f" ]] || continue
        basename "$f" | sed -E 's/\.ya?ml$//'
    done
}

# Get session_name from a profile YAML (simple grep, no YAML parser needed)
get_session_name() {
    local file="$1"
    grep -m1 '^session_name:' "$file" 2>/dev/null | sed -E 's/^session_name:[[:space:]]*//' | sed -E 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

# Check if a tmux session is running
session_running() {
    tmux has-session -t "=$1" 2>/dev/null
}

# Find profile file for a slug
profile_path() {
    local slug="$1"
    for ext in yaml yml; do
        local f="$PROFILES_DIR/$slug.$ext"
        if [[ -f "$f" ]]; then
            echo "$f"
            return
        fi
    done
}

# Fuzzy-find a profile slug. Returns the selected slug.
fuzzy_find_profile() {
    local query="${1:-}"
    local slugs
    slugs="$(list_slugs)"

    if [[ -z "$slugs" ]]; then
        return 1
    fi

    if [[ "$FZF_AVAILABLE" == true ]]; then
        if [[ -n "$query" ]]; then
            local result
            result="$(echo "$slugs" | fzf --filter="$query" --no-sort 2>/dev/null || true)"
            local count=0
            if [[ -n "$result" ]]; then
                count="$(echo "$result" | grep -c .)"
            fi

            if [[ "$count" -eq 0 ]]; then
                return 1
            elif [[ "$count" -eq 1 ]]; then
                echo "$result"
                return 0
            else
                # Multiple matches — let user pick
                local selected
                selected="$(echo "$result" | fzf --prompt="Select profile: " 2>/dev/null || true)"
                if [[ -n "$selected" ]]; then
                    echo "$selected"
                    return 0
                else
                    return 1
                fi
            fi
        else
            # No query — show all
            local selected
            selected="$(echo "$slugs" | fzf --prompt="Select profile: " 2>/dev/null || true)"
            if [[ -n "$selected" ]]; then
                echo "$selected"
                return 0
            else
                return 1
            fi
        fi
    else
        # No fzf — exact match only
        if [[ -z "$query" ]]; then
            echo "Available profiles:"
            echo "$slugs"
            return 1
        fi
        if echo "$slugs" | grep -qx "$query"; then
            echo "$query"
            return 0
        else
            return 1
        fi
    fi
}

# ── Commands ─────────────────────────────────────────────────────────────────

cmd_load() {
    local query="${1:-}"
    local slug

    if slug="$(fuzzy_find_profile "$query")"; then
        load_profile "$slug"
    elif [[ -n "$query" ]]; then
        echo "No profile found for '$query'. Starting new project wizard..."
        echo
        wizard "$query"
    else
        # No query, user pressed escape in fzf
        exit 0
    fi
}

load_profile() {
    local slug="$1"
    local pfile
    pfile="$(profile_path "$slug")"
    if [[ -z "$pfile" ]]; then
        die "Profile file not found for '$slug'"
    fi

    local session_name
    session_name="$(get_session_name "$pfile")"

    if session_running "$session_name"; then
        echo "Attaching to existing session '$session_name'..."
        tmux attach-session -t "=$session_name"
    else
        echo "Loading profile '$slug'..."
        tmuxp load "$pfile"
    fi
}

cmd_list() {
    local slugs
    slugs="$(list_slugs)"

    if [[ -z "$slugs" ]]; then
        echo "No profiles found in $PROFILES_DIR"
        return
    fi

    # Find the longest slug for alignment
    local max_slug_len=0
    while IFS= read -r slug; do
        [[ ${#slug} -gt $max_slug_len ]] && max_slug_len=${#slug}
    done <<< "$slugs"

    while IFS= read -r slug; do
        local pfile
        pfile="$(profile_path "$slug")"
        local session_name
        session_name="$(get_session_name "$pfile")"
        local status=""
        if session_running "$session_name"; then
            status="  [running]"
        fi
        printf "  %-${max_slug_len}s  %s%s\n" "$slug" "$session_name" "$status"
    done <<< "$slugs"
}

cmd_delete() {
    local query="${1:-}"
    local slug

    if [[ -z "$query" ]] && [[ "$FZF_AVAILABLE" == true ]]; then
        local slugs
        slugs="$(list_slugs)"
        if [[ -z "$slugs" ]]; then
            echo "No profiles to delete."
            return
        fi
        warn "No query specified — showing all profiles"
        slug="$(echo "$slugs" | fzf --prompt="Select profile to delete: " 2>/dev/null || true)"
        if [[ -z "$slug" ]]; then
            exit 0
        fi
    elif slug="$(fuzzy_find_profile "$query")"; then
        : # found it
    else
        die "No profile found for '$query'"
    fi

    local pfile
    pfile="$(profile_path "$slug")"
    local session_name
    session_name="$(get_session_name "$pfile")"

    echo "Will delete the following for '$slug':"
    echo
    echo "  Profile:     $pfile"
    if [[ -d "$PROJECTOR_DOCKERFILES_DIR/$slug" ]]; then
        echo "  Dockerfile:  $PROJECTOR_DOCKERFILES_DIR/$slug/"
    fi
    if docker image inspect "projector-$slug" &>/dev/null; then
        echo "  Docker image: projector-$slug"
    fi
    if session_running "$session_name"; then
        echo "  Tmux session: $session_name (currently running — will be killed)"
    fi

    # Check for running Docker containers using this image
    local containers
    containers="$(docker ps -a --filter "ancestor=projector-$slug" --format '{{.Names}}' 2>/dev/null || true)"
    if [[ -n "$containers" ]]; then
        echo "  Docker containers: $containers (will be stopped and removed)"
    fi
    local project_ip
    project_ip="$(get_project_ip "$slug")"
    if [[ -n "$project_ip" ]]; then
        echo "  Network IP:   $project_ip (will release and remove /etc/hosts entry)"
    fi

    echo
    read -rp "Proceed with deletion? [y/N] " confirm
    if [[ "$confirm" != [yY] ]]; then
        echo "Cancelled."
        return
    fi

    # Kill tmux session if running
    if session_running "$session_name"; then
        echo "Killing tmux session '$session_name'..."
        tmux kill-session -t "=$session_name"
    fi

    # Stop and remove Docker containers
    if [[ -n "$containers" ]]; then
        echo "Stopping Docker containers..."
        echo "$containers" | xargs -r docker stop 2>/dev/null || true
        echo "$containers" | xargs -r docker rm 2>/dev/null || true
    fi

    # Remove Docker image
    if docker image inspect "projector-$slug" &>/dev/null; then
        echo "Removing Docker image projector-$slug..."
        docker rmi "projector-$slug" 2>/dev/null || warn "Could not remove image (may be in use)"
    fi

    # Release network IP and /etc/hosts entry
    if [[ -n "$(get_project_ip "$slug")" ]]; then
        remove_hosts_entry "$slug"
        release_ip "$slug"
    fi

    # Remove profile
    echo "Removing profile..."
    rm -f "$pfile"

    # Remove Dockerfile directory
    if [[ -d "$PROJECTOR_DOCKERFILES_DIR/$slug" ]]; then
        echo "Removing Dockerfile directory..."
        rm -rf "$PROJECTOR_DOCKERFILES_DIR/$slug"
    fi

    # Ask about project directory
    local project_dir="$PROJECTS_DIR/$slug"
    if [[ -d "$project_dir" ]]; then
        echo
        read -rp "Also delete project directory $project_dir? [y/N] " confirm_proj
        if [[ "$confirm_proj" == [yY] ]]; then
            rm -rf "$project_dir"
            echo "Removed $project_dir"
        fi
    fi

    # Ask about notes directory
    local notes_dir="${NOTES_DIR_TEMPLATE//<project>/$slug}"
    if [[ -d "$notes_dir" ]]; then
        echo
        read -rp "Also delete notes directory $notes_dir? [y/N] " confirm_notes
        if [[ "$confirm_notes" == [yY] ]]; then
            rm -rf "$notes_dir"
            echo "Removed $notes_dir"
        fi
    fi

    echo
    echo "Done. Deleted '$slug'."
}

# ── Auth refresh ─────────────────────────────────────────────────────────────

# Read the raw "Claude Code-credentials" JSON from the macOS Keychain.
# Echoes empty string on any failure (no Keychain, no entry, wrong platform).
read_claude_credentials_json() {
    if ! command -v security >/dev/null 2>&1; then
        return 0
    fi
    security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null || true
}

# Extract the OAuth access token from a credentials JSON blob on stdin.
extract_claude_access_token() {
    local json
    json="$(cat)"
    [[ -n "$json" ]] || return 0
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' "$json" | python3 -c "import sys,json
try:
    print(json.load(sys.stdin)['claudeAiOauth']['accessToken'])
except Exception:
    pass" 2>/dev/null || true
    elif command -v jq >/dev/null 2>&1; then
        printf '%s' "$json" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null || true
    fi
}

# Find running containers that look like projector-managed LLM containers.
# Echoes one container name per line.
list_projector_containers() {
    if ! command -v docker >/dev/null 2>&1; then
        return 0
    fi
    docker ps --format '{{.Names}}' 2>/dev/null \
        | grep -E '^(claude|shelley|opencode)-' || true
}

# Push fresh credentials into a single running container.
# $1 = container name, $2 = credentials JSON, $3 = access token.
# Returns 0 on success, non-zero (and prints reason) on failure.
inject_credentials() {
    local container="$1"
    local creds_json="$2"
    local token="$3"

    case "$container" in
        shelley-*)
            # sand-shelley reads /tmp/token.txt at process start; rewriting it
            # makes any new spawn pick up the fresh value. Already-running
            # shelley processes keep their cached token until restart.
            printf '%s' "$token" \
                | docker exec -i "$container" sh -c 'cat > /tmp/token.txt' 2>/dev/null \
                || { echo "  ✗ $container: failed to write /tmp/token.txt"; return 1; }
            echo "  ✓ $container (token written to /tmp/token.txt)"
            ;;
        claude-*)
            # Claude Code reads ~/.claude/.credentials.json on startup.
            # Path inside the official image is /home/claude/.claude/.
            printf '%s' "$creds_json" \
                | docker exec -i "$container" sh -c \
                    'mkdir -p /home/claude/.claude && cat > /home/claude/.claude/.credentials.json && chmod 600 /home/claude/.claude/.credentials.json' \
                    2>/dev/null \
                || { echo "  ✗ $container: failed to write .credentials.json"; return 1; }
            echo "  ✓ $container (.credentials.json updated)"
            ;;
        opencode-*)
            # OpenCode manages its own auth; nothing reliable to inject here.
            # Surface this so users know to re-auth manually if needed.
            echo "  – $container (skipped: opencode manages its own auth)"
            ;;
        *)
            echo "  – $container (skipped: unknown backend)"
            ;;
    esac
}

# Nudge Claude on the host so the macOS Keychain entry refreshes if expired.
# Uses the cheapest non-interactive invocation we have. Best-effort.
nudge_claude() {
    if ! command -v claude >/dev/null 2>&1; then
        warn "'claude' not on PATH; skipping refresh nudge"
        return 1
    fi
    echo "Nudging claude to refresh the host token..."
    # -p prints a one-shot reply and exits. Any auth-needing call will refresh
    # an expired token on startup.
    if claude -p "ok" --output-format text >/dev/null 2>&1; then
        return 0
    fi
    warn "claude nudge failed (network? not logged in?); continuing with whatever is in Keychain"
    return 1
}

cmd_refresh_auth() {
    local do_nudge=1
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --no-nudge) do_nudge=0 ;;
            --nudge)    do_nudge=1 ;;
            -h|--help)
                cat << 'EOF'
Usage: projector refresh-auth [--no-nudge]

Refresh the macOS Keychain Claude credentials and broadcast them to every
running projector-managed container (claude-*, shelley-*).

Options:
  --no-nudge   Skip the headless 'claude -p' call. Use whatever the Keychain
               currently holds. Useful if you just refreshed manually.
EOF
                return 0
                ;;
            *) die "Unknown option: $1" ;;
        esac
        shift
    done

    # 1. Refresh the host's stored credentials.
    if [[ "$do_nudge" -eq 1 ]]; then
        nudge_claude || true
    fi

    # 2. Re-read what's in the Keychain now.
    local creds_json token
    creds_json="$(read_claude_credentials_json)"
    if [[ -z "$creds_json" ]]; then
        die "Could not read 'Claude Code-credentials' from Keychain. Are you on macOS and logged into Claude Code?"
    fi
    token="$(printf '%s' "$creds_json" | extract_claude_access_token)"
    if [[ -z "$token" ]]; then
        die "Found Keychain entry but couldn't extract claudeAiOauth.accessToken. Has the credential format changed?"
    fi

    # 3. Enumerate running containers and broadcast.
    if ! command -v docker >/dev/null 2>&1; then
        die "docker not on PATH; nothing to broadcast to"
    fi

    local containers
    containers="$(list_projector_containers)"
    if [[ -z "$containers" ]]; then
        echo "No running projector containers. Host Keychain is up to date."
        return 0
    fi

    echo "Broadcasting refreshed credentials to:"
    local rc=0
    while IFS= read -r c; do
        [[ -n "$c" ]] || continue
        inject_credentials "$c" "$creds_json" "$token" || rc=1
    done <<< "$containers"

    if [[ "$rc" -ne 0 ]]; then
        warn "one or more containers failed to receive credentials"
    fi
    return "$rc"
}

# ── New Project Wizard ───────────────────────────────────────────────────────

wizard() {
    local query_slug
    query_slug="$(to_slug "$1")"
    local default_name
    default_name="$(to_title "$query_slug")"

    # Collected wizard state — nothing is created until the end
    local project_name=""
    local project_dir=""
    local llm_choice=""
    local opencode_model=""
    local ollama_source=""
    local mount_mode="mount"
    local skip_permissions=false
    local docker_host=""
    local remote_project_path=""
    local -a selected_deps=()
    local postgres_data_dir=""

    echo "── New Project Wizard ──"
    echo

    # Step 1: Project name
    read -rp "Human-readable project name [$default_name]: " project_name
    project_name="${project_name:-$default_name}"
    # Slug is always derived from the query, not the name
    local slug="$query_slug"
    echo "  Slug: $slug"
    echo

    # Step 1b: Project directory
    local default_dir="$PROJECTS_DIR/$slug"
    local cwd
    cwd="$(pwd)"
    if [[ "$cwd" != "$HOME" ]] && [[ "$cwd" != "/" ]] && [[ "$cwd" != "$PROJECTS_DIR" ]]; then
        echo "Project directory?"
        echo "  1) Create new ($default_dir)"
        echo "  2) Use current directory ($cwd)"
        echo
        while true; do
            read -rp "Choice [1-2]: " dir_input
            case "$dir_input" in
                1) project_dir="$default_dir"; break ;;
                2) project_dir="$cwd"; break ;;
                *) echo "Please enter 1 or 2." ;;
            esac
        done
    else
        project_dir="$default_dir"
    fi
    echo

    # Step 2: LLM choice
    echo "Which LLM assistant?"
    echo "  1) Claude"
    echo "  2) OpenCode"
    echo "  3) OpenCode (local via Ollama)"
    echo "  4) Shelley"
    echo "  5) None"
    echo
    while true; do
        read -rp "Choice [1-5]: " llm_input
        case "$llm_input" in
            1) llm_choice="claude"; break ;;
            2) llm_choice="opencode"; break ;;
            3) llm_choice="opencode-local"; break ;;
            4) llm_choice="shelley"; break ;;
            5) llm_choice="none"; break ;;
            *) echo "Please enter 1, 2, 3, 4, or 5." ;;
        esac
    done
    echo

    # Step 2b: Ollama source and model selection
    if [[ "$llm_choice" == "opencode-local" ]]; then
        check_docker

        local ollama_source=""
        echo "Where are Ollama models running?"
        echo "  1) Local (this machine)"
        echo "  2) Remote ($OLLAMA_HOST)"
        echo
        while true; do
            read -rp "Choice [1-2]: " ollama_source_input
            case "$ollama_source_input" in
                1) ollama_source="local"; break ;;
                2) ollama_source="remote"; break ;;
                *) echo "Please enter 1 or 2." ;;
            esac
        done
        echo

        # Fetch available models
        local -a ollama_models=()
        if [[ "$ollama_source" == "local" ]]; then
            check_ollama
            while IFS= read -r line; do
                local model_name
                model_name="$(echo "$line" | awk '{print $1}')"
                ollama_models+=("$model_name")
            done < <(ollama list 2>/dev/null | tail -n +2)
        else
            echo "Fetching models from $OLLAMA_HOST..."
            local api_response
            api_response="$(curl -sf "$OLLAMA_HOST/api/tags" 2>/dev/null)" || \
                die "Could not connect to Ollama at $OLLAMA_HOST. Is it running and accessible?"
            while IFS= read -r model_name; do
                [[ -n "$model_name" ]] && ollama_models+=("$model_name")
            done < <(echo "$api_response" | grep -o '"name":"[^"]*"' | sed 's/"name":"//;s/"//')
        fi

        if [[ ${#ollama_models[@]} -eq 0 ]]; then
            die "No models found. Pull one first, e.g.: ollama pull qwen3:14b"
        fi

        echo "Available Ollama models:"
        echo
        for i in "${!ollama_models[@]}"; do
            echo "  $((i + 1))) ${ollama_models[$i]}"
        done
        echo

        while true; do
            read -rp "Choose default model [1-${#ollama_models[@]}]: " model_input
            if [[ "$model_input" =~ ^[0-9]+$ ]] && \
               [[ "$model_input" -ge 1 ]] && \
               [[ "$model_input" -le "${#ollama_models[@]}" ]]; then
                opencode_model="${ollama_models[$((model_input - 1))]}"
                break
            else
                echo "Please enter a number 1-${#ollama_models[@]}."
            fi
        done
        echo "  Model: $opencode_model"
        echo
    fi

    # Step 3: Mount or copy
    if [[ "$llm_choice" != "none" ]]; then
        echo "Mount or copy project code into container?"
        echo "  1) Mount (changes sync to host)"
        echo "  2) Copy (ephemeral — changes stay in container)"
        echo
        while true; do
            read -rp "Choice [1-2]: " mount_input
            case "$mount_input" in
                1) mount_mode="mount"; break ;;
                2) mount_mode="copy"; break ;;
                *) echo "Please enter 1 or 2." ;;
            esac
        done
        echo
    fi

    # Step 3b: Docker host (local vs remote)
    if [[ -n "$DOCKER_HOST_REMOTE" ]] && [[ "$llm_choice" != "none" ]]; then
        echo "Where should the Docker container run?"
        echo "  1) Local"
        echo "  2) Remote ($DOCKER_HOST_REMOTE)"
        echo
        while true; do
            read -rp "Choice [1-2]: " docker_host_input
            case "$docker_host_input" in
                1) docker_host=""; break ;;
                2) docker_host="$DOCKER_HOST_REMOTE"; break ;;
                *) echo "Please enter 1 or 2." ;;
            esac
        done
        echo

        # If remote + mount mode, ask for the remote project path
        if [[ -n "$docker_host" ]] && [[ "$mount_mode" == "mount" ]]; then
            local project_dir_display
            project_dir_display="$(collapse_home "$project_dir")"
            echo "Mount mode on remote requires the project to exist on the remote host."
            read -rp "Remote project path [$project_dir_display]: " remote_path_input
            if [[ -n "$remote_path_input" ]]; then
                remote_project_path="$(expand_tilde "$remote_path_input")"
            else
                remote_project_path="$project_dir"
            fi
            echo
        fi
    fi

    # Step 3c: Ports to expose to the host
    local -a selected_ports=()
    if [[ "$llm_choice" != "none" ]]; then
        echo "Expose ports to the host?"
        echo "  Each project gets its own IP — no port conflicts between projects."
        echo "  Enter a port (e.g. 3000) or HOST:CONTAINER (e.g. 8080:80)."
        echo "  Press enter to finish."
        echo
        while true; do
            local port_input
            read -rp "Port: " port_input
            if [[ -z "$port_input" || "$port_input" == "done" ]]; then
                break
            fi
            # Accept N or H:C, all 1-65535
            local host_port="" container_port=""
            if [[ "$port_input" =~ ^([0-9]+):([0-9]+)$ ]]; then
                host_port="${BASH_REMATCH[1]}"
                container_port="${BASH_REMATCH[2]}"
            elif [[ "$port_input" =~ ^([0-9]+)$ ]]; then
                host_port="${BASH_REMATCH[1]}"
                container_port="$host_port"
            else
                echo "  Invalid. Use PORT or HOST:CONTAINER."
                continue
            fi
            if (( host_port < 1 || host_port > 65535 || container_port < 1 || container_port > 65535 )); then
                echo "  Ports must be 1-65535."
                continue
            fi
            selected_ports+=("$host_port:$container_port")
            echo "  Added port $container_port"
        done
        echo
    fi

    # Step 3c: Dangerously skip permissions (Claude only)
    if [[ "$llm_choice" == "claude" ]]; then
        echo "Dangerously skip Claude Code permission prompts?"
        echo "  This passes --dangerously-skip-permissions to Claude Code,"
        echo "  allowing it to run tools without asking for confirmation."
        echo
        while true; do
            read -rp "Skip permission prompts? [y/N] " skip_perms_input
            case "${skip_perms_input:-n}" in
                [yY]) skip_permissions=true; break ;;
                [nN]) skip_permissions=false; break ;;
                *) echo "Please enter y or n." ;;
            esac
        done
        echo
    fi

    # Step 4: Software dependencies (only if LLM != none)
    if [[ "$llm_choice" != "none" ]]; then
        check_docker

        local -a dep_names=(
            "Python3"
            "GDAL"
            "Playwright + Chromium"
            "Elixir"
            "Godot"
            "PostgreSQL"
            "Flyway"
            "FFmpeg"
        )
        local -a dep_selected=(false false false false false false false false)
        local dep_count=${#dep_names[@]}

        echo "Software dependencies (toggle selections, press enter to continue):"
        echo

        while true; do
            for i in $(seq 0 $((dep_count - 1))); do
                local marker="[ ]"
                if [[ "${dep_selected[$i]}" == true ]]; then
                    marker="[x]"
                fi
                echo "  $((i + 1))) $marker ${dep_names[$i]}"
            done
            echo
            read -rp "Toggle [1-$dep_count] or enter to continue: " dep_input

            if [[ -z "$dep_input" || "$dep_input" == "done" ]]; then
                break
            elif [[ "$dep_input" =~ ^[0-9]+$ ]] && [[ "$dep_input" -ge 1 ]] && [[ "$dep_input" -le "$dep_count" ]]; then
                local idx=$((dep_input - 1))
                if [[ "${dep_selected[$idx]}" == true ]]; then
                    dep_selected[$idx]=false
                else
                    dep_selected[$idx]=true
                fi
            else
                echo "Please enter a number 1-$dep_count or press enter to continue."
            fi
            echo
        done

        # Collect selected dependencies
        for i in $(seq 0 $((dep_count - 1))); do
            if [[ "${dep_selected[$i]}" == true ]]; then
                selected_deps+=("${dep_names[$i]}")
            fi
        done

        # If PostgreSQL was selected, ask about mounting a data directory
        for dep in ${selected_deps[@]+"${selected_deps[@]}"}; do
            if [[ "$dep" == "PostgreSQL" ]]; then
                echo
                local pg_default=""
                if [[ -n "$POSTGRES_DATA_DIR" ]]; then
                    pg_default="$POSTGRES_DATA_DIR"
                    local pg_default_display
                    pg_default_display="$(collapse_home "$pg_default")"
                    read -rp "Mount a host directory as PostgreSQL data? [$pg_default_display]: " pg_input
                    if [[ -z "$pg_input" ]]; then
                        postgres_data_dir="$pg_default"
                    elif [[ "$pg_input" == "none" ]]; then
                        postgres_data_dir=""
                    else
                        postgres_data_dir="$(expand_tilde "$pg_input")"
                    fi
                else
                    read -rp "Mount a host directory as PostgreSQL data? (path or empty to skip): " pg_input
                    if [[ -n "$pg_input" ]]; then
                        postgres_data_dir="$(expand_tilde "$pg_input")"
                    fi
                fi
                break
            fi
        done
    fi

    # ── Summary ──
    echo
    echo "── Summary ──"
    echo "  Name:    $project_name"
    echo "  Slug:    $slug"
    echo "  Dir:     $project_dir"
    echo "  LLM:     $llm_choice"
    if [[ -n "$opencode_model" ]]; then
        echo "  Model:   $opencode_model"
    fi
    if [[ "$mount_mode" == "copy" ]]; then
        echo "  Code:    copy (ephemeral)"
    fi
    if [[ -n "$docker_host" ]]; then
        echo "  Host:    $docker_host"
        if [[ -n "$remote_project_path" ]]; then
            echo "  Remote:  $(collapse_home "$remote_project_path")"
        fi
    fi
    if [[ "$skip_permissions" == true ]]; then
        echo "  Perms:   DANGEROUSLY SKIPPED"
    fi
    if [[ ${#selected_deps[@]} -gt 0 ]]; then
        echo "  Deps:    ${selected_deps[*]}"
    fi
    if [[ ${#selected_ports[@]} -gt 0 ]]; then
        echo "  Ports:   ${selected_ports[*]}"
    fi
    if [[ -n "$postgres_data_dir" ]]; then
        echo "  PG data: $(collapse_home "$postgres_data_dir")"
    fi
    echo
    read -rp "Create this project? [Y/n] " confirm
    if [[ "$confirm" == [nN] ]]; then
        echo "Cancelled."
        return
    fi

    # ── Create everything ──
    echo
    local ports_str="${selected_ports[*]:-}"
    create_project "$slug" "$project_name" "$project_dir" "$llm_choice" "$opencode_model" "$mount_mode" "$ollama_source" "$ports_str" "$postgres_data_dir" "$skip_permissions" "$docker_host" "$remote_project_path" "${selected_deps[@]+"${selected_deps[@]}"}"
}

create_project() {
    local slug="$1"
    local project_name="$2"
    local project_dir="$3"
    local llm_choice="$4"
    local opencode_model="${5:-}"
    local mount_mode="${6:-mount}"
    local ollama_source="${7:-}"
    local ports_str="${8:-}"
    local postgres_data_dir="${9:-}"
    local skip_permissions="${10:-false}"
    local docker_host="${11:-}"
    local remote_project_path="${12:-}"
    shift 12
    local -a deps=("$@")

    # Track what we've created for rollback
    local -a rollback_dirs=()
    local -a rollback_files=()

    rollback() {
        echo
        warn "Rolling back..."
        for f in "${rollback_files[@]}"; do
            [[ -f "$f" ]] && rm -f "$f" && echo "  Removed $f"
        done
        for d in "${rollback_dirs[@]}"; do
            [[ -d "$d" ]] && rm -rf "$d" && echo "  Removed $d"
        done
        # Remove Docker image if it was built
        if docker image inspect "projector-$slug" &>/dev/null 2>&1; then
            docker rmi "projector-$slug" 2>/dev/null || true
            echo "  Removed Docker image projector-$slug"
        fi
        die "Project creation failed."
    }

    trap rollback ERR

    # 1. Create project directory (skip if using an existing directory)
    if [[ ! -d "$project_dir" ]]; then
        echo "Creating project directory: $project_dir"
        mkdir -p "$project_dir"
        rollback_dirs+=("$project_dir")
    else
        echo "Using existing directory: $project_dir"
    fi

    # 2. Create notes directory
    local notes_dir="${NOTES_DIR_TEMPLATE//<project>/$slug}"
    echo "Creating notes directory: $notes_dir"
    mkdir -p "$notes_dir"
    rollback_dirs+=("$notes_dir")

    # 3. Create To Do.md
    local todo_file="$notes_dir/To Do.md"
    echo "# To Do" > "$todo_file"
    rollback_files+=("$todo_file")

    # 4. Generate overlay Dockerfile (if needed)
    local needs_dockerfile=false
    local image_tag=""
    if [[ "$llm_choice" != "none" ]] && [[ ${#deps[@]} -gt 0 ]]; then
        needs_dockerfile=true
        image_tag="projector-$slug"
        generate_dockerfile "$slug" "$llm_choice" "${deps[@]}"
        rollback_dirs+=("$PROJECTOR_DOCKERFILES_DIR/$slug")
    fi

    # 5. Build Docker image
    if [[ "$needs_dockerfile" == true ]]; then
        local base_image
        if [[ "$llm_choice" == "claude" ]]; then
            base_image="$CLAUDE_BASE_IMAGE"
        elif [[ "$llm_choice" == "shelley" ]]; then
            base_image="$SHELLEY_BASE_IMAGE"
        else
            base_image="$OPENCODE_BASE_IMAGE"
        fi

        # Check that the base image exists
        if ! docker image inspect "$base_image" &>/dev/null; then
            die "Base Docker image '$base_image' not found. Build it first before creating this project."
        fi

        echo
        echo "Building Docker image: $image_tag"
        docker build -t "$image_tag" "$PROJECTOR_DOCKERFILES_DIR/$slug/"
        echo
    fi

    # 6. Allocate a network IP for Docker-backed projects
    local projector_ip=""
    if [[ "$llm_choice" != "none" ]]; then
        ensure_projector_network
        projector_ip="$(allocate_ip "$slug")"
        add_hosts_entry "$projector_ip" "$slug"
    fi

    # 7. Generate tmuxp profile
    generate_profile "$slug" "$project_name" "$project_dir" "$llm_choice" "$needs_dockerfile" "$opencode_model" "$mount_mode" "$ollama_source" "$ports_str" "$postgres_data_dir" "$skip_permissions" "$docker_host" "$remote_project_path" "$projector_ip"
    rollback_files+=("$PROFILES_DIR/$slug.yaml")

    trap - ERR

    echo
    echo "Project '$project_name' created successfully!"
    echo

    # 8. Load the profile
    load_profile "$slug"
}

# ── Dockerfile Generation ────────────────────────────────────────────────────

generate_dockerfile() {
    local slug="$1"
    local llm_choice="$2"
    shift 2
    local -a deps=("$@")

    local base_image base_user
    if [[ "$llm_choice" == "claude" ]]; then
        base_image="$CLAUDE_BASE_IMAGE"
        base_user="claude"
    elif [[ "$llm_choice" == "shelley" ]]; then
        base_image="$SHELLEY_BASE_IMAGE"
        base_user="root"
    else
        base_image="$OPENCODE_BASE_IMAGE"
        base_user="opencode"
    fi

    local dockerfile_dir="$PROJECTOR_DOCKERFILES_DIR/$slug"
    mkdir -p "$dockerfile_dir"

    local -a apt_packages=()
    local -a root_commands=()
    local -a user_commands=()

    for dep in "${deps[@]}"; do
        case "$dep" in
            "Python3")
                apt_packages+=(python3 python3-pip python3-venv python3-dev)
                ;;
            "GDAL")
                apt_packages+=(gdal-bin libgdal-dev)
                ;;
            "Playwright + Chromium")
                # nodejs might be needed
                root_commands+=("RUN npm install -g playwright")
                root_commands+=("RUN npx playwright install-deps chromium")
                user_commands+=("RUN npx playwright install chromium")
                ;;
            "Elixir")
                apt_packages+=(elixir)
                ;;
            "Godot")
                # Custom install — download from official release (arch-aware)
                root_commands+=("RUN GODOT_VERSION=4.4.1 \\")
                root_commands+=("    && ARCH=\$(uname -m) \\")
                root_commands+=("    && if [ \"\$ARCH\" = \"aarch64\" ]; then GODOT_ARCH=linux.arm64; else GODOT_ARCH=linux.x86_64; fi \\")
                root_commands+=("    && curl -fsSL https://github.com/godotengine/godot/releases/download/\${GODOT_VERSION}-stable/Godot_v\${GODOT_VERSION}-stable_\${GODOT_ARCH}.zip -o /tmp/godot.zip \\")
                root_commands+=("    && unzip /tmp/godot.zip -d /usr/local/bin/ \\")
                root_commands+=("    && mv /usr/local/bin/Godot_v\${GODOT_VERSION}-stable_\${GODOT_ARCH} /usr/local/bin/godot \\")
                root_commands+=("    && chmod +x /usr/local/bin/godot \\")
                root_commands+=("    && rm /tmp/godot.zip")
                apt_packages+=(unzip)
                ;;
            "PostgreSQL")
                root_commands+=("RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates gnupg \\")
                root_commands+=("    && curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor -o /usr/share/keyrings/pgdg.gpg \\")
                root_commands+=("    && . /etc/os-release \\")
                root_commands+=("    && echo \"deb [signed-by=/usr/share/keyrings/pgdg.gpg] https://apt.postgresql.org/pub/repos/apt \${VERSION_CODENAME}-pgdg main\" > /etc/apt/sources.list.d/pgdg.list \\")
                root_commands+=("    && apt-get update && apt-get install -y --no-install-recommends postgresql-18 postgresql-client-18 postgresql-18-postgis-3 libpq-dev \\")
                root_commands+=("    && rm -rf /var/lib/apt/lists/*")
                ;;
            "Flyway")
                root_commands+=("RUN FLYWAY_ARCH=\$(case \$(uname -m) in aarch64|arm64) echo linux-aarch64 ;; *) echo linux-x64 ;; esac) \\")
                root_commands+=("    && curl -fsSL \"https://download.red-gate.com/maven/release/com/redgate/flyway/flyway-commandline/11.9.1/flyway-commandline-11.9.1-\${FLYWAY_ARCH}.tar.gz\" -o /tmp/flyway.tar.gz \\")
                root_commands+=("    && tar -xzf /tmp/flyway.tar.gz -C /usr/local \\")
                root_commands+=("    && ln -s /usr/local/flyway-11.9.1/flyway /usr/local/bin/flyway \\")
                root_commands+=("    && rm /tmp/flyway.tar.gz")
                ;;
            "FFmpeg")
                apt_packages+=(ffmpeg)
                ;;
        esac
    done

    {
        echo "FROM $base_image"
        echo
        echo "USER root"
        echo

        if [[ ${#apt_packages[@]} -gt 0 ]]; then
            echo "RUN apt-get update && apt-get install -y --no-install-recommends \\"
            for i in "${!apt_packages[@]}"; do
                echo "    ${apt_packages[$i]} \\"
            done
            echo "    && rm -rf /var/lib/apt/lists/*"
            echo
        fi

        for cmd in ${root_commands[@]+"${root_commands[@]}"}; do
            echo "$cmd"
        done
        if [[ ${#root_commands[@]} -gt 0 ]]; then
            echo
        fi

        echo "USER $base_user"

        for cmd in ${user_commands[@]+"${user_commands[@]}"}; do
            echo "$cmd"
        done

    } > "$dockerfile_dir/Dockerfile"

    echo "Generated Dockerfile: $dockerfile_dir/Dockerfile"
}

# ── Profile Generation ───────────────────────────────────────────────────────

generate_profile() {
    local slug="$1"
    local project_name="$2"
    local project_dir="$3"
    local llm_choice="$4"
    local has_custom_image="$5"
    local opencode_model="${6:-}"
    local mount_mode="${7:-mount}"
    local ollama_source="${8:-}"
    local ports_str="${9:-}"
    local postgres_data_dir="${10:-}"
    local skip_permissions="${11:-false}"
    local docker_host="${12:-}"
    local remote_project_path="${13:-}"
    local projector_ip="${14:-}"

    mkdir -p "$PROFILES_DIR"

    local profile_file="$PROFILES_DIR/$slug.yaml"
    local project_tilde
    project_tilde="$(collapse_home "$project_dir")"
    local notes_dir="${NOTES_DIR_TEMPLATE//<project>/$slug}"
    local notes_tilde
    notes_tilde="$(collapse_home "$notes_dir")"

    # Build the LLM pane command
    local llm_pane=""
    if [[ "$llm_choice" != "none" ]]; then
        local launcher_tilde
        if [[ "$llm_choice" == "claude" ]]; then
            launcher_tilde="$(collapse_home "$CLAUDE_LAUNCHER")"
        elif [[ "$llm_choice" == "shelley" ]]; then
            launcher_tilde="$(collapse_home "$SHELLEY_LAUNCHER")"
        else
            launcher_tilde="$(collapse_home "$OPENCODE_LAUNCHER")"
        fi

        # Build env var prefix for the launcher command
        local env_prefix=""
        if [[ "$has_custom_image" == true ]]; then
            env_prefix="PROJECTOR_IMAGE=projector-$slug "
        fi
        if [[ "$llm_choice" == "opencode-local" ]]; then
            # Build OpenCode config JSON for Ollama provider
            local ollama_url
            if [[ "$ollama_source" == "local" ]]; then
                ollama_url="http://host.docker.internal:11434"
            else
                ollama_url="$OLLAMA_HOST"
            fi
            local opencode_config
            opencode_config="{\"provider\":{\"ollama\":{\"npm\":\"@ai-sdk/openai-compatible\",\"name\":\"Ollama\",\"options\":{\"baseURL\":\"${ollama_url}/v1\"},\"models\":{\"${opencode_model}\":{\"name\":\"${opencode_model}\",\"tools\":true}}}},\"model\":\"ollama/${opencode_model}\"}"
            env_prefix="${env_prefix}OPENCODE_CONFIG_CONTENT='${opencode_config}' "
        fi
        if [[ "$llm_choice" == "shelley" ]]; then
            # Assign a deterministic port from the slug (range 8080-8999)
            local port_hash
            port_hash=$(echo -n "$slug" | cksum | awk '{print $1}')
            local shelley_port=$(( (port_hash % 919) + 8081 ))
            env_prefix="${env_prefix}SHELLEY_PORT=$shelley_port "
        fi
        if [[ "$mount_mode" == "copy" ]]; then
            env_prefix="${env_prefix}PROJECTOR_COPY_WORKSPACE=1 "
        fi
        if [[ -n "$ports_str" ]]; then
            env_prefix="${env_prefix}PROJECTOR_PORTS='${ports_str}' "
        fi
        if [[ -n "$postgres_data_dir" ]]; then
            local pgdata_tilde
            pgdata_tilde="$(collapse_home "$postgres_data_dir")"
            env_prefix="${env_prefix}PROJECTOR_PGDATA='${pgdata_tilde}' "
        fi
        if [[ "$skip_permissions" == true ]]; then
            env_prefix="${env_prefix}PROJECTOR_DANGEROUSLY_SKIP_PERMISSIONS=1 "
        fi
        if [[ -n "$docker_host" ]]; then
            env_prefix="${env_prefix}PROJECTOR_DOCKER_HOST='${docker_host}' "
        fi
        if [[ -n "$remote_project_path" ]]; then
            local remote_tilde
            remote_tilde="$(collapse_home "$remote_project_path")"
            env_prefix="${env_prefix}PROJECTOR_REMOTE_PROJECT='${remote_tilde}' "
        fi
        if [[ -n "$projector_ip" ]]; then
            env_prefix="${env_prefix}PROJECTOR_IP='${projector_ip}' "
        fi
        env_prefix="${env_prefix% }"

        if [[ -n "$env_prefix" ]]; then
            llm_pane="      - shell_command:
          - cd $project_tilde/
          - $env_prefix $launcher_tilde
        focus: true"
        else
            llm_pane="      - shell_command:
          - cd $project_tilde/
          - $launcher_tilde
        focus: true"
        fi
    fi

    {
        echo "session_name: $project_name"
        echo "start_directory: $project_tilde/"
        echo
        echo "windows:"
        echo "  - window_name: work"
        echo "    layout: main-vertical"
        echo "    options:"
        echo "      main-pane-width: 50%"
        echo "    panes:"

        if [[ -n "$llm_pane" ]]; then
            echo "$llm_pane"
        fi

        echo "      - shell_command:"
        echo "          - cd $notes_tilde"
        echo "          - nvim To\\ Do.md"

        if [[ -z "$llm_pane" ]]; then
            echo "        focus: true"
        fi

        echo "      - shell_command:"
        echo "          - cd $project_tilde"

        echo "  - window_name: nvim"
        echo "    layout: main-vertical"
        echo "    options:"
        echo "      main-pane-width: 100%"
        echo "    panes:"
        echo "      - shell_command:"
        echo "          - cd $project_tilde/"
        echo "          - nvim +Startify +NERDTree"
        echo "        focus: true"
    } > "$profile_file"

    echo "Generated profile: $profile_file"
}

# ── Usage ────────────────────────────────────────────────────────────────────

usage() {
    cat << 'EOF'
projector — Project Session Manager

Usage:
  projector load [query]    Load a project session (or create a new one)
  projector list            List all project profiles
  projector delete [query]  Delete a project and its resources
  projector refresh-auth    Refresh Claude credentials and broadcast to running containers
  projector help            Show this help message
  projector version         Show version

EOF
}

# ── Main ─────────────────────────────────────────────────────────────────────

cmd_interactive() {
    local slugs
    slugs="$(list_slugs)"

    if [[ -z "$slugs" ]]; then
        echo "No projects yet. Create one with: projector load <name>"
        return
    fi

    # Build arrays of slugs and session names
    local -a slug_arr=()
    local -a name_arr=()
    local -a status_arr=()
    local max_slug_len=0

    while IFS= read -r slug; do
        slug_arr+=("$slug")
        local pfile
        pfile="$(profile_path "$slug")"
        local session_name
        session_name="$(get_session_name "$pfile")"
        name_arr+=("$session_name")
        if session_running "$session_name"; then
            status_arr+=("  [running]")
        else
            status_arr+=("")
        fi
        [[ ${#slug} -gt $max_slug_len ]] && max_slug_len=${#slug}
    done <<< "$slugs"

    local total=${#slug_arr[@]}

    echo "projector — select a project:"
    echo
    for i in $(seq 0 $((total - 1))); do
        printf "  %d) %-${max_slug_len}s  %s%s\n" "$((i + 1))" "${slug_arr[$i]}" "${name_arr[$i]}" "${status_arr[$i]}"
    done
    echo
    read -rp "Enter number (1-$total), or 'q' to quit: " choice

    if [[ "$choice" == "q" || -z "$choice" ]]; then
        return
    fi

    if [[ "$choice" =~ ^[0-9]+$ ]] && [[ "$choice" -ge 1 ]] && [[ "$choice" -le "$total" ]]; then
        load_profile "${slug_arr[$((choice - 1))]}"
    else
        echo "Invalid selection."
    fi
}

main() {
    if [[ $# -eq 0 ]]; then
        load_config
        check_deps
        cmd_interactive
        exit 0
    fi

    load_config

    local command="$1"
    shift

    # Most commands need tmux/tmuxp; refresh-auth/version/help don't.
    case "$command" in
        refresh-auth|help|version) ;;
        *) check_deps ;;
    esac

    case "$command" in
        load)         cmd_load "${1:-}" ;;
        list)         cmd_list ;;
        delete)       cmd_delete "${1:-}" ;;
        refresh-auth) cmd_refresh_auth "$@" ;;
        help)         usage ;;
        version)      echo "projector $PROJECTOR_VERSION" ;;
        *)       die "Unknown command: $command. Run 'projector help' for usage." ;;
    esac
}

main "$@"
