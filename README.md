# Projector

Fuzzy-find and manage tmuxp-based project sessions. Load existing profiles, or create new ones interactively with Docker overlay support for LLM dev containers.

## Dependencies

- `tmux`
- `tmuxp`
- `fzf` (optional — falls back to exact matching)
- `docker` (only needed for LLM-based projects)

## Install

```bash
# Symlink the script onto your PATH
mkdir -p ~/.local/bin
ln -s "$(pwd)/projector.sh" ~/.local/bin/projector

# Bash completions — add to your .bashrc
echo 'source /path/to/projector/completions/projector-completion.bash' >> ~/.bashrc

# Fish completions — symlink into fish's completions dir
ln -s "$(pwd)/completions/projector-completion.fish" ~/.config/fish/completions/projector.fish
```

## Usage

```
projector load [query]    Load a project session (or create a new one)
projector list            List all project profiles
projector delete [query]  Delete a project and its resources
projector refresh-auth    Refresh Claude credentials in running containers
projector help            Show help
projector version         Show version
```

### Loading a project

```bash
# Fuzzy-find across all profiles
projector load

# Load a specific project (fuzzy matched)
projector load my-app
```

If no matching profile is found, Projector walks you through creating a new project — picking an LLM assistant, software dependencies, and generating the tmuxp profile and Docker overlay automatically.

### Listing projects

```bash
projector list
```

Shows all profiles with their session names and whether a tmux session is currently running.

### Deleting a project

```bash
projector delete my-app
```

Removes the tmuxp profile, overlay Dockerfile, and Docker image. Optionally removes the project and notes directories (asks for confirmation).

### Refreshing Claude credentials

```bash
projector refresh-auth            # nudge claude on the host, then broadcast
projector refresh-auth --no-nudge # broadcast whatever is in Keychain now
```

Reads the `Claude Code-credentials` entry from the macOS Keychain and pushes it
into every running `claude-*` and `shelley-*` container projector knows about.
By default it first runs `claude -p ok` headlessly so the host token gets
refreshed if it had expired. Use `--no-nudge` to skip that and just broadcast
the current Keychain value.

OpenCode containers are skipped — OpenCode manages its own auth.

macOS only (uses the `security` command).

## Configuration

Config lives at `~/.config/projector/.projector` and is auto-created on first run. Edit to change defaults:

```ini
projects_dir=~/Code
notes_dir=~/Documents/Notes/Projects/<project>
claude_base_image=claude-code
opencode_base_image=opencode
profiles_dir=~/.config/tmuxp
```

The LLM launcher scripts (`claude_launcher`, `opencode_launcher`) default to the `docker/` directory in this repo. Override them in the config if your launchers live elsewhere.

## Repository Layout

```
projector.sh                        # Main script
docker/
  claude-docker.sh                  # Claude Code container launcher
  opencode-docker.sh                # OpenCode container launcher
  Dockerfile.claude                 # Base Claude Code image
  Dockerfile.opencode               # Base OpenCode image
completions/
  projector-completion.bash         # Bash completions
  projector-completion.fish         # Fish completions
```
