#!/usr/bin/env bash

source "$(dirname "$0")/helpers.sh"

if [[ "${1-}" =~ ^-*h(elp)?$ ]]; then
    echo 'Usage: ./apply-template.sh workspace_dir worktree_abilitate template_dir
    '
    exit
fi

# Templates are applied to the directory of the current pane.
cd "$(tmux display-message -p -F "#{pane_current_path}")" || exit 1

workspace_dir=$1
worktree_abilitate=$2
template_dir=$(normalize_dir "$3")

is_applied() {
    [ -f .template.tsaheylu ] && grep -qxF -- "$1" .template.tsaheylu
}

# One line per template: "name<TAB>display", ● when already applied here.
list_entries() {
    local dir name
    for dir in "$template_dir"/*/; do
        [ -d "$dir" ] || continue
        name=$(basename "$dir")
        if is_applied "$name"; then
            printf '%s\t● %s\n' "$name" "$name"
        else
            printf '%s\t  %s\n' "$name" "$name"
        fi
    done
}

main() {
    local entries selection name
    entries=$(list_entries)
    if [[ -z $entries ]]; then
        pause "No templates in ${template_dir/#"$HOME"/\~}"
        exit 1
    fi
    # The preview shows each file with the name it is appended to: the
    # files of a template all go in the current directory.
    selection=$(fzf <<<"$entries" \
        --delimiter=$'\t' --with-nth=2.. --layout=reverse --ansi \
        --prompt="Template> " \
        --header="Apply to ${PWD/#"$HOME"/\~}"$'\n'"enter: apply (● = already applied) | esc: close" \
        --with-shell='bash -c' \
        --preview="cd $(printf '%q' "$template_dir")/{1} && find . -type f | sort | while IFS= read -r f; do
                printf '\033[1m%s\033[0m -> %s\n' \"\${f#./}\" \"\$(basename \"\$f\")\"
                head -n 20 -- \"\$f\"
                echo
            done" \
        --preview-window='right,60%,wrap') || exit 0
    name=${selection%%$'\t'*}
    [[ -z $name ]] && exit 0

    if is_applied "$name"; then
        pause "The template $name is already applied here."
        exit 1
    fi
    apply_template "$template_dir/$name"
}

main "$@"
