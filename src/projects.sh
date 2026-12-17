#!/usr/bin/env bash

source "$(dirname "$0")/helpers.sh"

if [[ "${1-}" =~ ^-*h(elp)?$ ]]; then
    echo 'Usage: ./projects.sh workspace_dir worktree_abilitate template_dir [new|clone]
    '
    exit
fi

self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

ACTION_NEW="+new"
ACTION_CLONE="+clone"

# One line per workspace project: "project<TAB>display", followed by the
# actions. The display shows whether its tmux session is open (●), the
# branch checked out and, for worktree projects, the number of worktrees.
list_entries() {
    local projects=() branches=() worktrees=()
    local -A open=()
    local session project path branch count dir
    local project_width=0 branch_width=0
    while IFS= read -r session; do
        open[$session]=1
    done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null)

    while IFS= read -r project; do
        path=$(project_path "$workspace_dir" "$project")
        branch=$(git_head_branch "$path")
        ((${#branch} > 30)) && branch="${branch:0:29}…"
        count=""
        if [[ $path != "$workspace_dir/$project" ]]; then
            count=0
            for dir in "$workspace_dir/$project"/wt[0-9]*/; do
                [ -d "$dir" ] && ((count += 1))
            done
            ((count > 1)) && count="$count worktrees" || count=""
        fi
        projects+=("$project")
        branches+=("$branch")
        worktrees+=("$count")
        ((${#project} > project_width)) && project_width=${#project}
        ((${#branch} > branch_width)) && branch_width=${#branch}
    done < <(cd "$workspace_dir" 2>/dev/null && for dir in */*/*/; do
        [ -d "$dir" ] && echo "${dir%/}"
    done)

    # A long name only overflows its own line instead of widening all.
    ((project_width > 50)) && project_width=50
    local i marker a b
    for i in "${!projects[@]}"; do
        marker=" "
        [[ -n ${open[$(project_session_name "${projects[$i]}")]-} ]] && marker="●"
        printf -v a '%s%*s' "${projects[$i]}" $((project_width - ${#projects[$i]})) ''
        printf -v b '%s%*s' "${branches[$i]}" $((branch_width - ${#branches[$i]})) ''
        printf '%s\t%s %s  %s  %s\n' "${projects[$i]}" "$marker" "$a" "$b" "${worktrees[$i]}"
    done
    printf '%s\t%s\n' "$ACTION_NEW" "+ New project (ctrl-n)"
    printf '%s\t%s\n' "$ACTION_CLONE" "+ Clone a git repository (ctrl-g)"
}

preview() {
    local project=$1
    case "$project" in
    "$ACTION_NEW")
        echo "Type the name of the new project and pick the workspace/group it"
        echo "goes in (type a new one to create it). The project is created"
        echo "with git initialized, no remote, and the default template applied,"
        echo "then opened in its own tmux session."
        return
        ;;
    "$ACTION_CLONE")
        echo "Paste the url of a git repository and pick the workspace/group it"
        echo "goes in (type a new one to create it). The repository is cloned,"
        echo "the default template applied, and the project opened in its own"
        echo "tmux session."
        return
        ;;
    esac

    local path session
    path=$(project_path "$workspace_dir" "$project")
    session=$(project_session_name "$project")
    echo "${path/#"$HOME"/\~}"
    if tmux has-session -t "=$session" 2>/dev/null; then
        echo "Session open: $(tmux list-windows -t "=$session" -F '#{window_name}' | paste -sd ' ')"
    fi
    echo
    if git -C "$path" rev-parse --git-dir >/dev/null 2>&1; then
        git -C "$path" -c color.status=always status -sb 2>/dev/null | head -n 15
        echo
        git -C "$path" log --oneline --decorate --color=always -n 15 2>/dev/null
        if [[ $worktree_abilitate == "true" ]] && (($(git -C "$path" worktree list | wc -l) > 1)); then
            echo
            git -C "$path" worktree list | sed "s#$HOME#~#"
        fi
    else
        command ls -1 -- "$path"
    fi
}

open_project() {
    local project=$1
    local path session
    path=$(project_path "$workspace_dir" "$project")
    session=$(project_session_name "$project")
    if [ -z "${TMUX-}" ]; then
        tmux has-session -t "=$session" 2>/dev/null || tmux new-session -d -s "$session" -c "$path"
        tmux attach-session -t "=$session"
        return
    fi
    tmux_open_session "$session" "$path"
}

# Create (or reuse, when it already exists) workspace/group/name and open it.
# The project is created by running the given function in its group
# directory, with the workspace .envrc loaded: it gets the directory to
# create (name, or name/wt1 for worktree projects) and fails if it could not.
create_and_open() {
    local destination=$1
    local name=$2
    local create=$3
    local project="$destination/$name"
    if [ -e "$workspace_dir/$project" ]; then
        pause "$project already exists: opening it."
    else
        local workspace=${destination%%/*}
        local target=$name
        # Paths with ':' are never worktree projects (issue #41): project_path
        # would not open their wt1.
        [[ $worktree_abilitate == "true" && $project != *:* ]] && target="$name/wt1"
        if ! (
            # shellcheck source=/dev/null
            source "$workspace_dir/$workspace/.envrc" 2>/dev/null
            cd "$workspace_dir/$destination" || exit 1
            "$create" "$target" || exit 1
            cd "$target" || exit 1
            apply_template "$template_dir/default"
        ); then
            # Do not leave a half-created project behind (e.g. a failed clone).
            [ -e "$workspace_dir/$project" ] && rm -rf -- "${workspace_dir:?}/$project"
            pause "Could not create $project."
            return 1
        fi
    fi
    open_project "$project"
}

init_project() {
    mkdir -p -- "$1" && git -C "$1" init -q
}

clone_url=""
clone_project() {
    git clone -- "$clone_url" "$1"
}

new_project() {
    local name destination
    read -rep "Name of the new project (empty to cancel)> " name
    [[ -z $name ]] && return 1
    if [[ $name == */* || $name == .* ]]; then
        pause "\"$name\" is not a valid project name."
        return 1
    fi
    destination=$(select_destination "$workspace_dir" "New project $name: where?") || return 1
    create_and_open "$destination" "$name" init_project
}

clone_repository() {
    local name destination
    read -rep "Git url to clone (empty to cancel)> " clone_url
    [[ -z $clone_url ]] && return 1
    # .../org/repo.git/ -> repo, with dots replaced (they separate tmux
    # targets, so a session could not be named after them).
    name=${clone_url%/}
    name=${name%.git}
    name=${name##*[/:]}
    name=${name//./_}
    if [[ -z $name ]]; then
        pause "Cannot get a project name from $clone_url."
        return 1
    fi
    destination=$(select_destination "$workspace_dir" "Clone $clone_url as $name: where?") || return 1
    create_and_open "$destination" "$name" clone_project
}

main() {
    local start_action=${1-}
    local self_quoted output status key selection project
    self_quoted=$(printf '%q' "$self")

    case "$start_action" in
    new) new_project; exit ;;
    clone) clone_repository; exit ;;
    esac

    while true; do
        output=$(list_entries | fzf \
            --delimiter=$'\t' --with-nth=2.. --layout=reverse --ansi \
            --prompt="Project> " \
            --header="enter: open (● = session open) | esc: close"$'\n'"ctrl-n: new project | ctrl-g: clone a git repository" \
            --expect="ctrl-n,ctrl-g" \
            --with-shell='bash -c' \
            --preview="$self_quoted --preview {1}" \
            --preview-window='right,50%') && status=0 || status=$?
        # Esc / ctrl-c
        ((status == 130)) && exit 0

        key=$(sed -n 1p <<<"$output")
        selection=$(sed -n 2p <<<"$output")
        project=${selection%%$'\t'*}
        case "$key" in
        ctrl-n) project=$ACTION_NEW ;;
        ctrl-g) project=$ACTION_CLONE ;;
        esac

        case "$project" in
        "$ACTION_NEW") new_project && exit 0 ;;
        "$ACTION_CLONE") clone_repository && exit 0 ;;
        "") exit 0 ;;
        *) open_project "$project" && exit 0 ;;
        esac
    done
}

case "${1-}" in
--preview)
    # Called by fzf: the menu arguments come from the environment.
    workspace_dir=${TSAHEYLU_WORKSPACE_DIR-}
    worktree_abilitate=${TSAHEYLU_WORKTREE-}
    preview "${2-}"
    exit 0
    ;;
esac

workspace_dir=$(normalize_dir "$1")
worktree_abilitate=$2
template_dir=$(normalize_dir "$3")
export TSAHEYLU_WORKSPACE_DIR=$workspace_dir TSAHEYLU_WORKTREE=$worktree_abilitate

main "${4-}"
