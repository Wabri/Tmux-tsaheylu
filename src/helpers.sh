#!/usr/bin/env bash

# Copy from https://github.com/olimorris/tmux-pomodoro-plus/blob/main/scripts/helpers.sh#L3
get_tmux_option() {
	local option=$1
	local default_value=$2
	local option_value
	option_value=$(tmux show-option -gqv "$option")
	if [ -z "$option_value" ]; then
		echo "$default_value"
	else
		echo "$option_value"
	fi
}

# Remove the trailing slashes of a directory ("~/Workspaces/" and
# "~/Workspaces" must behave the same), keeping "/" as is.
normalize_dir() {
    local dir=$1
    while [[ $dir == */ && $dir != / ]]; do
        dir=${dir%/}
    done
    echo "$dir"
}

tmux_open_session() {
    local project_name=$1
    local project_path=$2
    # "=" matches the exact name: tmux would otherwise fall back to a prefix
    # match (e.g. "Org" matching an existing "Org/group/project" session).
    if ! tmux has-session -t "=$project_name" 2>/dev/null; then
        tmux new-session -d -s "$project_name" -c "$project_path"
        local window_name="main"
        (
            cd "$project_path" || exit
            # Only name the window after the worktree for git repositories
            # (e.g. not for a workspace or group directory).
            if [[ $worktree_abilitate == "true" && "$(git rev-parse --show-toplevel 2>/dev/null)" == "$(pwd -P)" ]]; then
                window_name="wt1:$(git branch --show-current)"
            fi
            tmux rename-window -t "=$project_name:" "$window_name"
        )
    fi

    tmux switch-client -t "=$project_name"
}

select_project() {
    local workspace_dir=$1
    # List the workspace/group/project paths relative to the bucket, one per
    # line, so entries containing spaces survive the pipe into fzf.
    ( cd "$workspace_dir" 2>/dev/null && command ls -d -- */*/* 2>/dev/null ) | fzf
}

is_project_exists() {
    local workspace=$1
    local group=$2
    local project=$3
    if [ -d "$workspace/$group/$project" ]; then
        echo true
    else
        echo false
    fi
}

select_template() {
    local template_dir=$1
    ( cd "$template_dir" 2>/dev/null && command ls -d -- * 2>/dev/null ) | fzf
}

apply_template() {
    local absolute_template_path=$1
    local selected_template
    selected_template=$(basename "$absolute_template_path")
    find "$absolute_template_path" -type f | while read -r file
    do
        cat "$file" >> "$(basename "$file")"
    done
    echo "$selected_template" >> .template.tsaheylu
}

# Resolve the directory to open for a project selected with select_project:
# worktree-enabled projects are opened in their first worktree (wt1). Paths
# containing ':' are always treated as non worktree projects (issue #41).
project_path() {
    local workspace_dir=$1
    local selected_project=$2
    local absolute_project_path="$workspace_dir/$selected_project"
    if [[ ! $absolute_project_path =~ ^.*/[^/]*:[^/]*(/.*)?$ ]] && [ -d "$absolute_project_path/wt1" ]; then
        absolute_project_path="$absolute_project_path/wt1"
    fi
    echo "$absolute_project_path"
}

# Name of the tmux session used for a project selected with select_project.
# ':' and '.' are separators in tmux targets (session:window.pane), so a
# session name containing them could never be targeted.
project_session_name() {
    local selected_project=$1
    selected_project=${selected_project//:/_}
    echo "${selected_project//./_}"
}
