#!/usr/bin/env bash

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

# This script can also be sourced (e.g. by agent_sessions.sh) to reuse
# add_action and add_new_worktree: in that case the caller sets
# workspace_dir, worktree_abilitate and template_dir, moves into the worktree
# to add the new one next to, and can set worktree_window_session (session
# where new worktree windows are opened, default: the current one) and
# worktree_window_command (command started in new worktree windows).
# add_new_worktree sets worktree_window_pane to the pane of the window it
# opened; when the typed branch already has a worktree, add_action returns
# 2 with its path in worktree_existing_path. The other functions are
# prefixed with wt_ so they do not clash with the ones of the caller.

WT_ACTION_ADD="+add"

# "path<SEP>branch" for each worktree of the current repository, the main
# one first; the branch is "(detached)" for a detached HEAD.
wt_worktrees() {
    local key value path="" branch=""
    while IFS=' ' read -r key value || [[ -n $path ]]; do
        case "$key" in
        worktree) path=$value ;;
        branch) branch=${value#refs/heads/} ;;
        detached) branch="(detached)" ;;
        "")
            [[ -n $path ]] && printf '%s\t%s\n' "$path" "$branch"
            path=""
            branch=""
            ;;
        esac
    done < <(git worktree list --porcelain)
}

# Panes of the current tmux session whose directory is inside a worktree:
# "pane_id<TAB>window_id" lines.
wt_panes_in() {
    local path=$1
    local pane window dir
    while IFS=$'\t' read -r pane window dir; do
        [[ $dir == "$path" || $dir == "$path"/* ]] && printf '%s\t%s\n' "$pane" "$window"
    done < <(tmux list-panes -s -F $'#{pane_id}\t#{window_id}\t#{pane_current_path}' 2>/dev/null)
}

# One line per worktree: "path<TAB>display", followed by the add action.
# The display shows whether a window of this session is in it (●), its
# directory, branch, uncommitted changes (*) and which one is the current.
wt_list_entries() {
    local current path branch marker dirty names=() widths=0 lines=()
    current=$(pwd -P)
    while IFS=$'\t' read -r path branch; do
        names+=("$(basename "$path")")
        ((${#names[-1]} > widths)) && widths=${#names[-1]}
        lines+=("$path"$'\t'"$branch")
    done < <(wt_worktrees)

    local i name
    for i in "${!lines[@]}"; do
        IFS=$'\t' read -r path branch <<<"${lines[$i]}"
        marker=" "
        [[ -n $(wt_panes_in "$path") ]] && marker="●"
        dirty=""
        [[ -n $(git -C "$path" status --porcelain 2>/dev/null | head -n 1) ]] && dirty=" *"
        printf -v name '%s%*s' "${names[$i]}" $((widths - ${#names[$i]})) ''
        printf '%s\t%s %s  %s%s%s\n' "$path" "$marker" "$name" "$branch" "$dirty" \
            "$([[ $path == "$current" ]] && echo "  (current)")"
    done
    printf '%s\t%s\n' "$WT_ACTION_ADD" "+ Add a worktree (ctrl-a)"
}

# Go to a worktree: its window in this session, or a new one.
wt_move() {
    local path=$1
    local window branch
    window=$(wt_panes_in "$path" | head -n 1 | cut -f2)
    if [[ -n $window ]]; then
        tmux select-window -t "$window"
        return
    fi
    branch=$(git -C "$path" branch --show-current 2>/dev/null)
    tmux new-window -n "$(basename "$path")${branch:+:$branch}" -c "$path"
}

# Remove a worktree (forcing it only if confirmed), close the panes still in
# it, and offer to delete its branch.
wt_remove() {
    local path=$1
    local main branch
    main=$(wt_worktrees | head -n 1 | cut -f1)
    branch=$(wt_worktrees | awk -F '\t' -v p="$path" '$1 == p { print $2; exit }')
    if [[ $path == "$(pwd -P)" ]]; then
        pause "This is the worktree you are in: move to another one to remove it."
        return 1
    fi
    if [[ $path == "$main" ]]; then
        pause "$(basename "$path") is the main worktree of the repository: it cannot be removed."
        return 1
    fi

    # Found before the removal: tmux shows the directory of a pane whose
    # directory is deleted as "<path> (deleted)".
    local panes count closing=""
    panes=$(wt_panes_in "$path" | cut -f1)
    count=$(wc -w <<<"$panes")
    ((count > 0)) && closing=" and close the $count pane(s) of this session in it"
    confirm "Remove the worktree $(basename "$path") ($branch)$closing?" || return 1
    if ! git worktree remove "$path"; then
        confirm "git refused (see above): force the removal? Uncommitted changes in it are lost" || return 1
        git worktree remove --force "$path" || {
            pause "The worktree could not be removed."
            return 1
        }
    fi
    local pane
    for pane in $panes; do
        tmux kill-pane -t "$pane"
    done

    [[ -z $branch || $branch == "(detached)" ]] && return 0
    confirm "Also delete the branch $branch?" || return 0
    if ! git branch -d "$branch"; then
        confirm "$branch is not fully merged: delete it anyway?" && git branch -D "$branch"
    fi
    return 0
}

# Branches of the repository: "branch<TAB>ref<TAB>display", local branches
# first (most recently committed first), then the remote ones without a
# local branch. Those with a worktree are marked with it, or left out with
# "available" as argument (the ones a new worktree can be added for).
wt_branch_entries() {
    local available=${1-}
    local -A worktree_of=() seen=()
    local path branch ref name
    while IFS=$'\t' read -r path branch; do
        worktree_of[$branch]=$(basename "$path")
    done < <(wt_worktrees)

    while IFS= read -r ref; do
        name=${ref#refs/heads/}
        seen[$name]=1
        if [[ -n ${worktree_of[$name]-} ]]; then
            [[ $available == "available" ]] && continue
            printf '%s\t%s\t● %s  (%s)\n' "$name" "$name" "$name" "${worktree_of[$name]}"
        else
            printf '%s\t%s\t  %s\n' "$name" "$name" "$name"
        fi
    done < <(git for-each-ref --sort=-committerdate --format='%(refname)' refs/heads)

    while IFS= read -r ref; do
        # refs/remotes/<remote>/<branch>
        name=${ref#refs/remotes/*/}
        [[ $name == "HEAD" || -n ${seen[$name]-} ]] && continue
        seen[$name]=1
        printf '%s\t%s\t  %s  (%s)\n' "$name" "${ref#refs/remotes/}" "$name" \
            "${ref#refs/remotes/}"
    done < <(git for-each-ref --sort=-committerdate --format='%(refname)' refs/remotes)
}

# Pick a branch without a worktree (or type a new one, created from the
# current HEAD) and add a worktree for it next to the current one: picking
# from the list always creates a new worktree, never lands in an existing
# one (e.g. wt1 on the default branch). Returns 0 when it was created, 1
# when cancelled or failed, 2 when the typed name is a branch that already
# has a worktree: its path is then in worktree_existing_path.
add_action() {
    local current output status query key selection branch
    current=$(git branch --show-current)
    output=$(wt_branch_entries available | fzf \
        --delimiter=$'\t' --with-nth=3.. --layout=reverse --ansi \
        --prompt="Branch> " --print-query --expect=ctrl-y \
        --header="enter: add a new worktree for it (branches already in one are hidden)"$'\n'"type a name + ctrl-y (or enter with no match): new branch from ${current:-HEAD}" \
        --with-shell='bash -c' \
        --preview='git log --oneline --graph --decorate --color=always -n 40 {2}' \
        --preview-window='right,50%') && status=0 || status=$?
    ((status == 130)) && return 1
    {
        read -r query
        read -r key
        read -r selection
    } <<<"$output"
    local ref new=""
    branch=${selection%%$'\t'*}
    ref=$(cut -f2 <<<"$selection")

    if [[ $key == "ctrl-y" || -z $branch ]]; then
        branch=$query
        [[ -z $branch ]] && return 1
        if ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
            pause "\"$branch\" is not a valid branch name."
            return 1
        fi
        # The name of an existing branch, local or remote-only, picks it.
        ref=$(wt_branch_entries | awk -F '\t' -v b="$branch" '$1 == b { print $2; exit }')
        # Otherwise it is created with the worktree, so a failure leaves
        # no branch behind.
        if [[ -z $ref ]]; then
            new=true
            ref=$branch
        fi
    fi

    worktree_existing_path=""
    [[ -z $new ]] && worktree_existing_path=$(wt_worktrees | awk -F '\t' -v b="$branch" '$2 == b { print $1; exit }')
    [[ -n $worktree_existing_path ]] && return 2
    if [[ -n $new ]]; then
        add_new_worktree "$branch" HEAD
    elif [[ $ref != "$branch" ]]; then
        # A remote-only branch: create the local one tracking it.
        add_new_worktree "$branch" "$ref"
    else
        add_new_worktree "$branch"
    fi
}

# Add a worktree for a branch in the first free wtN directory next to the
# current one, apply to it the templates of the current one and open a
# window there (see the top of the file for the caller's variables). With a
# second argument the branch is created from it: HEAD for a new branch, or a
# remote branch (e.g. origin/name) that it then tracks.
add_new_worktree() {
    local branch=$1
    local start_ref=${2-}
    local absolute_path parent number=1
    absolute_path=$(pwd)
    if [[ ! $(basename "$absolute_path") =~ ^wt[0-9]+$ ]]; then
        pause "Worktrees are added next to the current one, which must be a wtN directory: ${absolute_path/#"$HOME"/\~} is not."
        return 1
    fi
    # Sibling of the current worktree: a pattern substitution of its name
    # would also hit a parent directory containing it (e.g. ~/wt1-backup/...).
    parent=$(dirname "$absolute_path")
    # Also skip the directories of worktrees git still knows but that were
    # deleted: git refuses to add a worktree there.
    local known
    known=$(wt_worktrees | cut -f1)
    while [ -e "$parent/wt$number" ] || grep -qxF -- "$parent/wt$number" <<<"$known"; do
        ((number += 1))
    done
    new_worktree_path="$parent/wt$number"
    local add=("$new_worktree_path" "$branch")
    if [[ $start_ref == "HEAD" ]]; then
        add=(-b "$branch" "$new_worktree_path")
    elif [[ -n $start_ref ]]; then
        add=(--track -b "$branch" "$new_worktree_path" "$start_ref")
    fi
    if ! git worktree add "${add[@]}"; then
        pause "[Error] The worktree for $branch could not be created"
        return 1
    fi
    if [ -f "$absolute_path/.template.tsaheylu" ]; then
        (
            cd "$new_worktree_path" || exit
            while IFS= read -r line; do
                [[ -n $line ]] && apply_template "$template_dir/$line"
            done <"$absolute_path/.template.tsaheylu"
            cp "$absolute_path/.template.tsaheylu" .
        )
    fi
    local target=()
    [[ -n ${worktree_window_session-} ]] && target=(-t "=$worktree_window_session:")
    local pane_id
    pane_id=$(tmux new-window -P -F '#{pane_id}' "${target[@]}" -n "wt$number:$branch" -c "$new_worktree_path")
    worktree_window_pane=$pane_id
    if [[ -n ${worktree_window_command-} && -n $pane_id ]]; then
        tmux send-keys -t "$pane_id" -l -- "$worktree_window_command"
        tmux send-keys -t "$pane_id" Enter
    fi
    [[ -n ${worktree_window_session-} && -n $pane_id ]] && tmux switch-client -t "$pane_id"
    return 0
}

wt_main() {
    local output status key selection path main project
    # Project name: the directory holding the wtN worktrees, or the repository.
    main=$(wt_worktrees | head -n 1 | cut -f1)
    project=$(basename "$main")
    [[ $project =~ ^wt[0-9]+$ ]] && project=$(basename "$(dirname "$main")")
    while true; do
        output=$(wt_list_entries | fzf \
            --delimiter=$'\t' --with-nth=2.. --layout=reverse --ansi \
            --prompt="Worktree> " \
            --header="Worktrees of $project"$'\n'"enter: go to it (● = window open) | ctrl-a: add | ctrl-d: remove | esc: close" \
            --expect="ctrl-a,ctrl-d" \
            --with-shell='bash -c' \
            --preview='if [[ {1} == "'"$WT_ACTION_ADD"'" ]]; then
                    echo "Pick a branch, or type the name of a new one, and add a"
                    echo "worktree for it in the next free wtN directory, with the"
                    echo "templates of this worktree, then open a window there."
                else
                    git -C {1} -c color.status=always status -sb | head -n 20
                    echo
                    git -C {1} log --oneline --decorate --color=always -n 30
                fi' \
            --preview-window='right,50%') && status=0 || status=$?
        ((status == 130)) && exit 0

        key=$(sed -n 1p <<<"$output")
        selection=$(sed -n 2p <<<"$output")
        path=${selection%%$'\t'*}
        [[ $key == "ctrl-a" ]] && path=$WT_ACTION_ADD

        case "$path" in
        "") exit 0 ;;
        "$WT_ACTION_ADD")
            [[ $key == "ctrl-d" ]] && continue
            add_action && status=0 || status=$?
            ((status == 0)) && exit 0
            ((status == 2)) && wt_move "$worktree_existing_path" && exit 0
            ;;
        *)
            if [[ $key == "ctrl-d" ]]; then
                wt_remove "$path"
            else
                wt_move "$path" && exit 0
            fi
            ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    if [[ "${1-}" =~ ^-*h(elp)?$ ]]; then
        echo 'Usage: ./gitworktree_management.sh workspace_dir worktree_abilitate template_dir
        '
        exit
    fi

    workspace_dir=$1
    worktree_abilitate=$2
    template_dir=$3

    # Manage the worktrees of the current pane's repository, from the root
    # of its worktree (the pane may be in a subdirectory).
    cd "$(tmux display-message -p -F "#{pane_current_path}")" || exit 1
    if ! toplevel=$(git rev-parse --show-toplevel 2>/dev/null); then
        pause "Not a git repository: ${PWD/#"$HOME"/\~}"
        exit 1
    fi
    cd "$toplevel" || exit 1

    wt_main
fi
