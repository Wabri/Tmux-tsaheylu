#!/usr/bin/env bash

source "$(dirname "$0")/helpers.sh"

# This script can also be sourced (e.g. by agent_sessions.sh) to reuse its
# worktree functions: in that case the caller sets workspace_dir,
# worktree_abilitate and template_dir, moves into the worktree to manage and
# can set worktree_window_session (session where new worktree windows are
# opened, default: the current one) and worktree_window_command (command
# started in new worktree windows). add_new_worktree sets
# worktree_window_pane to the pane of the window it opened; when the branch
# already has a worktree and the user moves there, add_action returns 2 with
# its path in worktree_existing_path.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    # move to the current window to do management
    cd "$(tmux display-message -p -F "#{pane_current_path}")" || exit 1

    # check if is a git repository
    if ! git status >/dev/null 2>&1; then
        echo 'Not a git repository'
        exit 1
    fi

    if [[ "${1-}" =~ ^-*h(elp)?$ ]]; then
        echo 'Usage: ./gitworktree_management.sh workspace_dir worktree_abilitate
        '
        exit
    fi

    workspace_dir=$1
    worktree_abilitate=$2
    template_dir=$3
fi

select_in_list() {
    local prompt=$1
    local elements=("${@:2}")
    local selected
    selected=$(for i in "${elements[@]}"; do
        echo "$i"
    done | fzf --prompt="$prompt")
    echo "$selected"
}

available_worktrees() {
    local worktrees=()
    local current_branch
    current_branch=$(git branch --show-current)
    while read -r line; do
        worktree_branch=$(awk '{print($3)}' <<<"$line" | tr -d '[]')
        if [[ $worktree_branch != "$current_branch" ]]; then
            worktrees+=("$worktree_branch")
        fi
    done <<<"$(git worktree list)"
    echo "${worktrees[@]}"
}

available_branches() {
    local branches=()
    local worktrees
    read -r -a worktrees <<<"$(available_worktrees)"
    local current_branch
    current_branch=$(git branch --show-current)
    while read -r line; do
        branch=$(awk '!/^[*+]/ {print $1}' <<<"$line" | sed 's#remotes/[^/]*/##g')
        # Remove the HEAD and current branch for local remotes branches fetched
        if [[ $branch == "$current_branch" || $branch == "HEAD" || $branch == "" ]]; then
            continue
        fi
        # check if the branch variable is already contained in branches array
        for tmp_branch in "${branches[@]}"; do
            if [[ "$tmp_branch" == "$branch" ]]; then
                branch=""
                break
            fi
        done
        if [[ $branch == "" ]]; then
            continue
        fi
        # check if the branch variable is already checkout on a worktree
        for worktree in "${worktrees[@]}"; do
            if [[ "$worktree" == "$branch" ]]; then
                branch=""
                break
            fi
        done
        if [[ $branch == "" ]]; then
            continue
        fi
        branches+=("$branch")
    done <<<"$(git branch --all)"
    echo "${branches[@]}"
}

add_new_worktree() {
    local branch=$1
    local current_worktree_number
    current_worktree_number=$(basename "$(pwd)" | sed 's/wt//g')
    while read -r line; do
        worktree_path=$(echo "$line" | awk '{print($1)}')
        worktree_number=$(basename "$worktree_path" | sed 's/wt//g')
        if ((worktree_number != current_worktree_number)); then
            continue
        fi
        current_worktree_number=$((current_worktree_number + 1))
    done <<<"$(git worktree list)"
    local absolute_path
    absolute_path=$(pwd)
    # Sibling of the current worktree: a pattern substitution of its name
    # would also hit a parent directory containing it (e.g. ~/wt1-backup/...).
    new_worktree_path="$(dirname "$absolute_path")/wt$current_worktree_number"
    if ! git worktree add "$new_worktree_path" "$branch"; then
        echo "[Error] The worktree for $branch could not be created"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi
    (
        cd "$new_worktree_path" || exit
        while IFS= read -r line; do
            absolute_template_path="$template_dir/$line"
            apply_template "$absolute_template_path"
        done <"$absolute_path/.template.tsaheylu"
        cp "$absolute_path/.template.tsaheylu" .
    )
    local target=()
    [[ -n ${worktree_window_session-} ]] && target=(-t "=$worktree_window_session:")
    local pane_id
    pane_id=$(tmux new-window -P -F '#{pane_id}' "${target[@]}" -n "wt$current_worktree_number:$branch" -c "$new_worktree_path")
    worktree_window_pane=$pane_id
    if [[ -n ${worktree_window_command-} && -n $pane_id ]]; then
        tmux send-keys -t "$pane_id" -l -- "$worktree_window_command"
        tmux send-keys -t "$pane_id" Enter
    fi
    [[ -n ${worktree_window_session-} && -n $pane_id ]] && tmux switch-client -t "$pane_id"
}

move_to_worktree_window() {
    local absolute_path
    absolute_path=$(git worktree list | grep "$1" | awk '{print($1)}')
    local worktree_name
    worktree_name=$(basename "$absolute_path")

    local session_name
    session_name=$(tmux display-message -p '#S')
    # Check if the window exists in the session
    if tmux list-windows -t "$session_name" | grep -q "$worktree_name"; then
        tmux select-window -t "$session_name:$worktree_name"
    else
        tmux new-window -n "$worktree_name:$1" -c "$absolute_path"
    fi
}

move_action() {
    local worktrees
    read -r -a worktrees <<<"$(available_worktrees)"

    if [ ${#worktrees[@]} -eq 0 ]; then
        echo "---------------Worktree Move---------------------"
        echo "[INFO] This is the only worktree active"
        echo "-------------------------------------------------"
        read -rp "Do you want to do something else? [y/N] " selected
        if [[ $selected == "y" ]]; then
            main "$@"
        fi
        exit 1
    fi

    worktree=$(select_in_list 'Worktree>' "${worktrees[@]}")

    if [ -z "$worktree" ]; then
        echo "No worktree exists or selected"
        exit 1
    fi

    move_to_worktree_window "$worktree"
}

add_action() {
    local branches
    read -r -a branches <<<"$(available_branches)"
    branches+=("-Add-New-Branch-")

    if [ ${#branches[@]} -eq 1 ]; then
        echo "No branch available"
        read -rp "Do you want to do create a new one? [y/N] " selected
        if [[ $selected == "y" ]]; then
            selected=""
            until [[ $selected == "y" ]]; do
                read -rp "Give me the name of the new branch> " branch
                read -rp "Confirm this name of the branch? --> $branch [y/N] " selected
            done
            git branch "$branch"
        else
            read -rp "Do you want to do something else? [y/N] " selected
            if [[ $selected == "y" ]]; then
                main "$@"
            fi
            exit 1
        fi
    else
        branch=$(select_in_list 'Add worktree from>' "${branches[@]}")

        if [ -z "$branch" ] || [[ $branch == "-Add-New-Branch-" ]]; then
            read -rp "Do you want to do create a new one? [y/N] " selected
            if [[ $selected == "y" ]]; then
                selected=""
                until [[ $selected == "y" ]]; do
                    read -rp "Give me the name of the new branch> " branch
                    read -rp "Confirm this name of the branch? --> $branch [y/N] " selected
                done
                git branch "$branch"
            else
                read -rp "Do you want to do something else? [y/N] " selected
                if [[ $selected == "y" ]]; then
                    main "$@"
                fi
                exit 1
            fi
        fi
    fi

    local worktrees
    read -r -a worktrees <<<"$(available_worktrees)"

    for worktree in "${worktrees[@]}"; do
        if [[ $worktree == "$branch" ]]; then
            echo "Already a worktree"
            read -rp "Do you want to move on that worktree? [y/N] " selected
            if [[ $selected == "y" ]]; then
                # Sourced with a window command (e.g. agent_sessions.sh): let
                # the caller start its command in that worktree.
                if [[ -n ${worktree_window_command-} ]]; then
                    worktree_existing_path=$(git worktree list --porcelain | awk -v b="branch refs/heads/$branch" '
                        /^worktree / { path = substr($0, 10) }
                        $0 == b { print path; exit }')
                    return 2
                fi
                move_to_worktree_window "$branch"
                exit 1
            fi
            read -rp "Do you want to do something else? [y/N] " selected
            if [[ $selected == "y" ]]; then
                main "$@"
            fi
            exit 1
        fi
    done

    add_new_worktree "$branch"
}

remove_action() {
    local worktrees
    read -r -a worktrees <<<"$(available_worktrees)"
    if [ ${#worktrees[@]} -eq 0 ]; then
        echo "---------------Worktree Remove-------------------"
        echo "[INFO] This is the only worktree active"
        echo "-------------------------------------------------"
        read -rp "Do you want to do something else? [y/N] " selected
        if [[ $selected == "y" ]]; then
            main "$@"
        fi
        exit 1
    fi
    branch=$(select_in_list 'Remove worktree>' "${worktrees[@]}")
    worktree_path=$(git worktree list | grep "\[$branch\]" | awk '{print($1)}')
    read -rp "Do you really want to remove $branch worktree? [y/N] " selected
    if [[ $selected == "y" ]]; then
        echo "---------------Worktree Remove-------------------"
        removed=false
        if git worktree remove "$worktree_path" 2>/dev/null; then
            echo "[INFO] worktree for branch $branch removed"
            removed=true
        else
            read -rp "In order to remove $branch worktree a force deletion is necessary, are you sure to delete the worktree? [y/N] " selected
            if [[ $selected == "y" ]]; then
                if git worktree remove --force "$worktree_path"; then
                    echo "[INFO] worktree for branch $branch removed"
                    removed=true
                else
                    echo "[Error] Something wrong appened"
                fi
            fi
        fi
        # Only delete the branch and clean up the window if the worktree was
        # actually removed, otherwise we would drop a branch still in use.
        if [[ $removed == "true" ]]; then
            git branch -D "$branch"
            worktree_name=$(basename "$worktree_path")
            session_name=$(tmux display-message -p '#S')
            if tmux has-session -t "$session_name:$worktree_name" 2>/dev/null; then
                tmux kill-window -t "$session_name:$worktree_name"
            fi
        fi
        echo "-------------------------------------------------"
    fi
    read -rp "Do you want to do something else? [y/N] " selected
    if [[ $selected == "y" ]]; then
        main "$@"
    fi
    exit 1
}

list_action() {
    local current_branch
    current_branch=$(git branch --show-current)
    echo "---------------Worktree List---------------------"
    while read -r line; do
        worktree_path=$(basename "$(awk '{print($1)}' <<<"$line")")
        worktree_branch=$(awk '{print($3)}' <<<"$line" | tr -d '[]')
        if [[ $worktree_branch == "$current_branch" ]]; then
            echo "$worktree_branch -> $worktree_path <- Current"
        else
            echo "$worktree_branch -> $worktree_path"
        fi
    done <<<"$(git worktree list)"
    echo "-------------------------------------------------"
    read -rp "Do you want to do something else? [y/N] " selected
    if [[ $selected == "y" ]]; then
        main "$@"
    fi
    exit 1
}

main() {
    local actions=(Move Add List Remove)
    action=$(for i in "${actions[@]}"; do
        echo "$i"
    done | fzf --prompt='What do you want to do>')

    case "$action" in
    "Move")
        move_action
        ;;
    "Add")
        add_action
        ;;
    "List")
        list_action
        ;;
    "Remove")
        remove_action
        ;;
    *)
        echo "TODO: We are leaving"
        ;;
    esac

    exit 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
