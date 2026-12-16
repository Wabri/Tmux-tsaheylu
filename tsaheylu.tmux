#!/usr/bin/env bash

source "$(dirname "$0")/src/helpers.sh"

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd )"

workspace_dir=$(get_tmux_option "@workspace_dir" "$HOME/Workspaces")
worktree_abilitate=$(get_tmux_option "@worktree_abilitate" "true")
template_dir=$(get_tmux_option "@template_dir" "$HOME/Templates/Tmux-Tsaheylu")

# Expand a leading tilde: user-provided values are stored in variables and
# passed on to the scripts, where "~" would otherwise be treated as literal.
workspace_dir="${workspace_dir/#\~/$HOME}"
template_dir="${template_dir/#\~/$HOME}"
# A trailing slash would break the path matching done by the scripts.
workspace_dir=$(normalize_dir "$workspace_dir")
template_dir=$(normalize_dir "$template_dir")

# binding options
bind_open_project=$(get_tmux_option "@bind_open_project" "W")
bind_cloning_project=$(get_tmux_option "@bind_cloning_project" "G")
bind_worktree_management=$(get_tmux_option "@bind_worktree_management" "g")
bind_new_project=$(get_tmux_option "@bind_new_project" "N")
bind_template_selection=$(get_tmux_option "@bind_template_selection" "T")
bind_claude_sessions=$(get_tmux_option "@bind_claude_sessions" "a")

# display-popup exists since tmux 3.2: ask tmux instead of comparing version
# strings ("tmux 3.10" sorts before "tmux 3.2").
if tmux list-commands display-popup >/dev/null 2>&1; then
  command=(display-popup -E)
  # Bigger popup for the session list and its live preview
  claude_command=(display-popup -E -w 90% -h 85%)
else
  command=(split-window)
  claude_command=(split-window)
fi

tmux bind-key "$bind_open_project" "${command[@]}" "$CURRENT_DIR/src/open_project.sh $workspace_dir $worktree_abilitate $template_dir"
tmux bind-key "$bind_cloning_project" "${command[@]}" "$CURRENT_DIR/src/cloning_project.sh $workspace_dir $worktree_abilitate $template_dir"
tmux bind-key "$bind_worktree_management" "${command[@]}" "$CURRENT_DIR/src/gitworktree_management.sh $workspace_dir $worktree_abilitate $template_dir"
tmux bind-key "$bind_new_project" "${command[@]}" "$CURRENT_DIR/src/new_project.sh $workspace_dir $worktree_abilitate $template_dir"
tmux bind-key "$bind_template_selection" "${command[@]}" "$CURRENT_DIR/src/apply-template.sh $workspace_dir $worktree_abilitate $template_dir"
tmux bind-key "$bind_claude_sessions" "${claude_command[@]}" "$CURRENT_DIR/src/claude_sessions.sh $workspace_dir $worktree_abilitate $template_dir"
