# Bash completion for projector
# Source with: source /path/to/projector.bash

_projector_completions() {
    local cur prev commands
    COMPREPLY=()
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"
    commands="load list delete refresh-auth help version"

    # Complete subcommands
    if [[ $COMP_CWORD -eq 1 ]]; then
        COMPREPLY=($(compgen -W "$commands" -- "$cur"))
        return
    fi

    # Complete profile slugs for load and delete
    case "$prev" in
        load|delete)
            local profiles_dir="${XDG_CONFIG_HOME:-$HOME/.config}/tmuxp"
            # Read profiles_dir from config if available
            local config_file="${XDG_CONFIG_HOME:-$HOME/.config}/projector/.projector"
            if [[ -f "$config_file" ]]; then
                local cfg_dir
                cfg_dir="$(grep -m1 '^profiles_dir=' "$config_file" 2>/dev/null | cut -d= -f2 | sed 's/^~/'"$HOME"'/' | xargs)"
                if [[ -n "$cfg_dir" ]] && [[ -d "$cfg_dir" ]]; then
                    profiles_dir="$cfg_dir"
                fi
            fi

            if [[ -d "$profiles_dir" ]]; then
                local slugs=()
                for f in "$profiles_dir"/*.yaml "$profiles_dir"/*.yml; do
                    [[ -f "$f" ]] || continue
                    slugs+=("$(basename "$f" | sed 's/\.ya\?ml$//')")
                done
                COMPREPLY=($(compgen -W "${slugs[*]}" -- "$cur"))
            fi
            ;;
    esac
}

complete -F _projector_completions projector
