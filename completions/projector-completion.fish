# Fish completion for projector
# Install to: ~/.config/fish/completions/projector.fish

complete -c projector -f
complete -c projector -f -n __fish_use_subcommand -a load -d 'Load a project session'
complete -c projector -f -n __fish_use_subcommand -a list -d 'List all project profiles'
complete -c projector -f -n __fish_use_subcommand -a delete -d 'Delete a project'
complete -c projector -f -n __fish_use_subcommand -a refresh-auth -d 'Refresh Claude credentials in running containers'
complete -c projector -f -n __fish_use_subcommand -a help -d 'Show help'
complete -c projector -f -n __fish_use_subcommand -a version -d 'Show version'
complete -c projector -f -n '__fish_seen_subcommand_from load' -a '(projector list 2>/dev/null | string trim | string replace -r "\\s+.*" "")'
complete -c projector -f -n '__fish_seen_subcommand_from delete' -a '(projector list 2>/dev/null | string trim | string replace -r "\\s+.*" "")'
