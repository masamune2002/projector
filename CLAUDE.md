# CLAUDE.md

Guidance for Claude Code working in this repo.

## What this is

**Projector** — a single-file Bash CLI (`projector.sh`, ~1100 lines) that fuzzy-finds and manages [tmuxp](https://github.com/tmux-python/tmuxp) project sessions, with an interactive wizard that scaffolds new projects including optional Docker overlay images for LLM dev containers (Claude Code, OpenCode, Shelley).

Not a compiled project. No test suite. No package manager. Ship vehicle is the script itself plus shell completions and Dockerfiles.

## Layout

```
projector.sh                  # The entire CLI
Makefile                      # Just `build-claude|opencode|shelley` docker targets
.projector.example            # Sample user config (lives at ~/.config/projector/.projector)
completions/
  projector-completion.bash
  projector-completion.fish
docker/
  Dockerfile.{claude,opencode,shelley}    # Base images for LLM containers
  {claude,opencode,shelley}-docker.sh     # Per-project launcher scripts
  lib-auth.sh                             # Shared keychain reader (sourced by launchers)
  sand-shelley, sshd_config               # Sandbox/ssh bits for shelley
scripts/
  screenshot.js                           # Aux tooling
```

## Architecture (projector.sh)

Top-level commands dispatched in `main()` (bottom of file):

- `cmd_load [query]`  — fuzzy-pick a tmuxp profile and `tmuxp load` it; on no match, falls through to `wizard`/`create_project`.
- `cmd_list`          — list profiles + show whether the tmux session is currently running.
- `cmd_delete [query]`— remove tmuxp profile, overlay Dockerfile, docker image; optionally project + notes dirs.
- `cmd_refresh_auth`   — nudge `claude -p` on host (skippable via `--no-nudge`), re-read the macOS Keychain `Claude Code-credentials` entry, and broadcast to running `claude-*`/`shelley-*` containers via `docker exec`. Shared keychain helpers live in `docker/lib-auth.sh` and as `read_claude_credentials_json` / `extract_claude_access_token` in `projector.sh`.
- `cmd_interactive`   — entry point when called with no args.
- `usage`, `version`.

Key helpers:

- Config: `create_default_config`, `load_config` — INI-ish file at `$XDG_CONFIG_HOME/projector/.projector`. Keys: `projects_dir`, `notes_dir` (template with `<project>`), `profiles_dir`, `claude_base_image`, `opencode_base_image`, `shelley_base_image`, optional `*_launcher` overrides, `ollama_host`.
- Path utils: `expand_tilde`, `collapse_home` (always collapse `$HOME` → `~` when writing YAML/config so output is portable).
- Slug utils: `to_slug`, `to_title` (project name ↔ kebab slug).
- Discovery: `list_slugs`, `profile_path`, `get_session_name`, `session_running`, `fuzzy_find_profile` (uses `fzf` if present, else exact match).
- Dependency checks: `check_deps` (tmux, tmuxp), `check_docker`, `check_ollama`.
- Wizard / generation: `wizard` → `create_project` → `generate_dockerfile` + `generate_profile`. Wizard collects optional host-only port exposures (`PORT` or `HOST:CONTAINER`, loop until empty/`done`) and threads them through as a single space-separated `PROJECTOR_PORTS` string baked into the tmuxp profile. Launcher scripts parse `PROJECTOR_PORTS` and emit `-p 127.0.0.1:H:C` per entry.

Overlay Dockerfiles for individual projects are stored under `$PROJECTOR_CONFIG_DIR/dockerfiles/`, built `FROM` one of the `*_base_image` configured names (which the Makefile builds from `docker/Dockerfile.*`).

## Conventions

- `set -euo pipefail` at top of every script. Preserve it.
- Errors via `die "msg"`; warnings via `warn "msg"` (both defined near top of `projector.sh`).
- 4-space indent in Bash. Functions are `name() { ... }`. Section dividers use `# ── Title ──...` Unicode box lines — match that style when adding sections.
- User-facing paths: store/print with `~` (use `collapse_home`); expand with `expand_tilde` before filesystem ops.
- All YAML/Dockerfile/config emission uses heredocs — keep them quoted (`<< 'EOF'`) unless variable expansion is needed.
- `fzf` is optional everywhere; always provide a non-fzf fallback path.
- Docker is optional — only required for LLM project flows. Gate with `check_docker`.
- Bump `PROJECTOR_VERSION` (top of `projector.sh`) for user-visible changes.
- When adding a new subcommand: add it to `main()`'s case, `usage()`, **and** both completion files in `completions/`.
- When adding a new LLM backend: new `Dockerfile.<name>`, new `<name>-docker.sh`, new Makefile `build-<name>` target, new `<name>_base_image` / `<name>_launcher` config keys, and wire it into the wizard.

## Validating changes

No tests. Smoke checks:

```bash
bash -n projector.sh                 # syntax
bash -n docker/claude-docker.sh docker/opencode-docker.sh docker/shelley-docker.sh
shellcheck projector.sh              # if available
./projector.sh version
./projector.sh help
./projector.sh list                  # against a real ~/.config/tmuxp
```

Docker image builds (slow, network): `make build-claude|build-opencode|build-shelley`.

## Notes

- `.projector.example` is the canonical sample config — keep it in sync with `create_default_config` in `projector.sh`.
- README.md documents the user-facing surface — update it alongside command/flag/config changes.
- `.claude/settings.local.json` is local Claude permissions; safe to ignore.
