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

# Like get_tmux_option, but an option explicitly set to '' is returned as
# empty instead of falling back to the default (e.g. to disable a feature).
get_tmux_option_allow_empty() {
    local option=$1
    local default_value=$2
    if [[ -n $(tmux show-option -gq "$option") ]]; then
        tmux show-option -gqv "$option"
    else
        # printf: echo would take a default such as "-n" for its own option.
        printf '%s\n' "$default_value"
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

# List the workspaces (first level) and their groups (second level) of the
# workspaces bucket, sorted so each group follows its workspace.
select_workspace_or_group() {
    local workspace_dir=$1
    (
        cd "$workspace_dir" 2>/dev/null || exit
        for dir in */ */*/; do
            [ -d "$dir" ] && echo "${dir%/}"
        done | LC_ALL=C sort
    ) | fzf --prompt="Workspace or group> "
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

# Window name for a directory: "wtN:<branch>" when it is a worktree and
# worktrees are enabled, otherwise the given fallback name.
worktree_window_name() {
    local path=$1
    local fallback=${2:-main}
    local base
    base=$(basename "$path")
    if [[ $worktree_abilitate == "true" && $base =~ ^wt[0-9]+$ ]]; then
        echo "$base:$(git -C "$path" branch --show-current 2>/dev/null)"
    else
        echo "$fallback"
    fi
}

# Open a new window in a session and type a command in its shell, so the
# window falls back to a shell when the command exits. Prints the pane id.
tmux_new_window_with_command() {
    local session_name=$1
    local path=$2
    local window_name=$3
    local command=$4
    local pane_id
    pane_id=$(tmux new-window -P -F '#{pane_id}' -t "=$session_name:" -n "$window_name" -c "$path") || return 1
    if [[ -n $command ]]; then
        tmux send-keys -t "$pane_id" -l -- "$command"
        tmux send-keys -t "$pane_id" Enter
    fi
    echo "$pane_id"
}

# Run a command in a project session (opened like tmux_open_session) and
# switch to it. When the session is created by this call the command runs in
# its first window, moved to path and renamed to window_name, instead of
# leaving an empty shell window next to a new one. Prints the pane id.
tmux_open_session_with_command() {
    local session_name=$1
    local session_root=$2
    local path=$3
    local window_name=$4
    local command=$5
    local pane_id
    if tmux has-session -t "=$session_name" 2>/dev/null; then
        tmux_open_session "$session_name" "$session_root"
        pane_id=$(tmux_new_window_with_command "$session_name" "$path" "$window_name" "$command") || return 1
    else
        tmux_open_session "$session_name" "$session_root"
        pane_id=$(tmux display-message -p -t "=$session_name:" '#{pane_id}') || return 1
        # The shell has just been started: restart it in the right directory.
        [[ $path != "$session_root" ]] && tmux respawn-pane -k -t "$pane_id" -c "$path"
        tmux rename-window -t "$pane_id" "$window_name"
        if [[ -n $command ]]; then
            tmux send-keys -t "$pane_id" -l -- "$command"
            tmux send-keys -t "$pane_id" Enter
        fi
    fi
    tmux switch-client -t "$pane_id"
    echo "$pane_id"
}

# Session for a directory, following the workspace layout: a project (or one
# of its worktrees, or a directory inside them) belongs to the project
# session, a workspace or group directory to its own session, anything else
# to a session named after the directory. Prints two lines: the session name
# and the directory used to create the session when it does not exist.
session_for_path() {
    local workspace_dir path relative physical
    workspace_dir=$(normalize_dir "$1")
    path=$(normalize_dir "$2")
    relative=${path#"$workspace_dir"/}
    # Paths may be recorded with symlinks resolved: also try the physical
    # location of the workspaces bucket.
    if [[ $relative == "$path" ]] && physical=$(cd "$workspace_dir" 2>/dev/null && pwd -P); then
        relative=${path#"$physical"/}
        [[ $relative != "$path" ]] && workspace_dir=$physical
    fi
    if [[ $relative == "$path" ]]; then
        local name
        name=$(basename "$path")
        [[ $name == "/" ]] && name="root"
        project_session_name "$name"
        echo "$path"
        return
    fi
    local parts
    IFS=/ read -r -a parts <<<"$relative"
    if ((${#parts[@]} >= 3)); then
        local project="${parts[0]}/${parts[1]}/${parts[2]}"
        project_session_name "$project"
        project_path "$workspace_dir" "$project"
    else
        project_session_name "$relative"
        echo "$path"
    fi
}

# ---------------------------------------------------------------------------
# Menus
# ---------------------------------------------------------------------------

# Show a message and wait for a key, so it can be read before the popup
# closes or the menu comes back. Writes to stderr, like read's prompts, so
# it also shows from functions whose output is captured.
pause() {
    [[ -n ${1-} ]] && echo "$1" >&2
    read -rsn1 -p "Press any key to continue"
    echo >&2
}

# Ask a yes/no question, "no" by default.
confirm() {
    local answer
    read -rp "$1 [y/N] " answer
    [[ $answer == "y" || $answer == "Y" ]]
}

# Branch checked out in a git directory, read from its HEAD file without
# starting git (the project list shows it for every project). Empty when
# not a git repository; "(detached)" for a detached HEAD.
git_head_branch() {
    local dir=$1
    local git_dir=$dir/.git head
    if [ -f "$git_dir" ]; then
        # A linked worktree: ".git" is a file pointing to its git directory.
        read -r head <"$git_dir" || return 0
        git_dir=${head#gitdir: }
        [[ $git_dir == /* ]] || git_dir=$dir/$git_dir
    fi
    [ -f "$git_dir/HEAD" ] || return 0
    read -r head <"$git_dir/HEAD" || return 0
    if [[ $head == "ref: refs/heads/"* ]]; then
        echo "${head#ref: refs/heads/}"
    else
        echo "(detached)"
    fi
}

# Pick the workspace/group a new project goes in, creating it when the typed
# name does not exist yet (e.g. "Github-Org/new-team"). Prints it.
select_destination() {
    local workspace_dir=$1
    local header=$2
    local output query key selection
    output=$(
        cd "$workspace_dir" 2>/dev/null || exit
        for dir in */*/; do
            [ -d "$dir" ] && echo "${dir%/}"
        done | LC_ALL=C sort |
            fzf --layout=reverse --print-query --expect=ctrl-y \
                --prompt="Workspace/group> " \
                --header="$header"$'\n'"enter: select | type workspace/group + ctrl-y: create it" \
                --preview='command ls -1 -- {}' --preview-window='right,40%'
    )
    # 1: no match (the query may name a new one), 130: cancelled.
    (($? == 130)) && return 1
    {
        read -r query
        read -r key
        read -r selection
    } <<<"$output"
    if [[ $key == "ctrl-y" || -z $selection ]]; then
        selection=$query
        if [[ ! $selection =~ ^[^/.][^/]*/[^/.][^/]*$ ]]; then
            [[ -n $selection ]] && pause "\"$selection\" is not a workspace/group name (e.g. Github-Org/team)."
            return 1
        fi
        if [ ! -d "$workspace_dir/$selection" ]; then
            confirm "Create $selection?" || return 1
            mkdir -p -- "$workspace_dir/$selection" || return 1
        fi
    fi
    echo "$selection"
}
