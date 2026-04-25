# Fish completion for projector
# Install to: ~/.config/fish/completions/projector.fish

# Disable file completions by default
complete -c projector -f

# Helper function to list profile slugs
function __projector_profiles
    set -l profiles_dir "$HOME/.config/tmuxp"

    # Try to read from config
    set -l config_file "$HOME/.config/projector/.projector"
    if test -f "$config_file"
        set -l cfg_dir (grep -m1 '^profiles_dir=' "$config_file" 2>/dev/null | string replace 'profiles_dir=' '' | string replace '~' "$HOME" | string trim)
        if test -n "$cfg_dir" -a -d "$cfg_dir"
            set profiles_dir "$cfg_dir"
        end
    end

    if test -d "$profiles_dir"
        for f in $profiles_dir/*.yaml $profiles_dir/*.yml
            test -f "$f"; or continue
            basename "$f" | string replace -r '\.ya?ml$' ''
        end
    end
end

# Subcommands
complete -c projector -n "not __fish_seen_subcommand_from load list delete help version" -a "load" -d "Load a project session"
complete -c projector -n "not __fish_seen_subcommand_from load list delete help version" -a "list" -d "List all project profiles"
complete -c projector -n "not __fish_seen_subcommand_from load list delete help version" -a "delete" -d "Delete a project"
complete -c projector -n "not __fish_seen_subcommand_from load list delete help version" -a "help" -d "Show help"
complete -c projector -n "not __fish_seen_subcommand_from load list delete help version" -a "version" -d "Show version"

# Profile slugs for load and delete
complete -c projector -n "__fish_seen_subcommand_from load" -a "(__projector_profiles)"
complete -c projector -n "__fish_seen_subcommand_from delete" -a "(__projector_profiles)"
