#!/usr/bin/env bash

source "$(dirname "$0")/helpers.sh"
# Reuse the worktree creation logic (add_action/add_new_worktree); its other
# functions are prefixed with wt_ so they do not clash with the ones below.
source "$(dirname "$0")/gitworktree_management.sh"

if [[ "${1-}" =~ ^-*h(elp)?$ ]]; then
    echo 'Usage: ./agent_sessions.sh workspace_dir worktree_abilitate template_dir
    '
    exit
fi

self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

ACTION_NEW_PROJECT="+project"
ACTION_NEW_WORKTREE="+worktree"
ACTION_RESUME="+resume"
ACTION_STUDY="+study"
ACTION_HISTORY="+history"
ACTION_CREATE_WORKTREE="+create"
# Field separator for tmux formats: unlike a tab it is not IFS whitespace,
# so empty fields (e.g. no @agent_label) are preserved by read.
SEP=$'\x1f'

# ---------------------------------------------------------------------------
# Agent registry
#
#   @agents                  space-separated agent ids (default "claude")
#   @agent_<id>_cmd          launch command (default: the id)
#   @agent_<id>_match        extended regex matched against the command line
#                            of the pane's foreground process (default: the
#                            program is <id>, possibly run by an interpreter
#                            such as node: see agent_match)
#   @agent_<id>_name_flag    flag setting a session name at launch
#                            (default: "-n" for claude, none otherwise)
#   @agent_<id>_rename_cmd   text sent to the agent, followed by the new name,
#                            to rename its session natively
#                            (default: "/rename" for claude, none otherwise)
#   @agent_<id>_prompt_marker
#                            start of the agent's input line, used to send
#                            the native rename only when the input is empty
#                            (default: "❯" for claude, none otherwise)
#   @agent_<id>_icon         short marker shown in the list (default: the id)
#   @agent_<id>_history      backend of the saved sessions (resume, search,
#                            delete): "claude" or "opencode" (default: the id
#                            for claude and opencode, none otherwise; see
#                            "Saved sessions" below)
#
# Options set to '' are kept empty, e.g. to disable the claude defaults.
# ---------------------------------------------------------------------------

agent_ids() {
    local ids
    read -r -a ids <<<"$(get_tmux_option "@agents" "claude")"
    printf '%s\n' "${ids[@]}"
}

has_agent() {
    local id
    while IFS= read -r id; do
        [[ $id == "$1" ]] && return 0
    done < <(agent_ids)
    return 1
}

agent_cmd() {
    get_tmux_option "@agent_${1}_cmd" "$1"
}

# Default: the program (first word, any directory) is the id, or an
# interpreter (node, bun, deno, python) runs a script named after the id:
# "claude --resume", "/usr/bin/node /usr/local/bin/gemini". Arguments of
# other programs (e.g. "less notes/claude") do not match.
agent_match() {
    local id
    id=$(printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/]/\\&/g')
    get_tmux_option "@agent_${1}_match" \
        "^(([^ ]*/)?(node|nodejs|bun|deno|python[0-9.]*)( +-[^ ]*)* +)?([^ ]*/)?${id}( |\$)"
}

agent_name_flag() {
    local default=""
    [[ $1 == "claude" ]] && default="-n"
    get_tmux_option_allow_empty "@agent_${1}_name_flag" "$default"
}

agent_rename_cmd() {
    local default=""
    [[ $1 == "claude" ]] && default="/rename"
    get_tmux_option_allow_empty "@agent_${1}_rename_cmd" "$default"
}

agent_prompt_marker() {
    local default=""
    [[ $1 == "claude" ]] && default="❯"
    get_tmux_option_allow_empty "@agent_${1}_prompt_marker" "$default"
}

# True when the agent's input line (the last line starting with its prompt
# marker) holds no text, so a typed command is not mixed with a draft.
agent_input_empty() {
    local pane_id=$1
    local marker=$2
    tmux capture-pane -p -t "$pane_id" 2>/dev/null | awk -v m="$marker" -v nbsp=$'\xc2\xa0' '
        { line = $0; sub(/^[ \t]+/, "", line) }
        index(line, m) == 1 { input = substr(line, length(m) + 1); found = 1 }
        END {
            if (!found) exit 1
            gsub(nbsp, "", input); gsub(/[ \t]/, "", input)
            exit input == "" ? 0 : 1
        }'
}

agent_icon() {
    get_tmux_option "@agent_${1}_icon" "$1"
}

# Quote a value for the pane's shell (bash, zsh and fish all accept it).
shell_quote() {
    local value=${1//\'/\'\\\'\'}
    printf "'%s'" "$value"
}

# Command typed in a new window to start an agent, with its session name
# when the agent has a flag for it. With a session id (see start_agent) the
# agent opens that session, and the pane option recording it is cleared when
# the agent exits.
launch_command() {
    local agent=$1
    local name=$2
    local session_id=${3-}
    local command flag
    if [[ -n $session_id ]]; then
        command=$(history_call resume_cmd "$agent" "$session_id")
    else
        command=$(agent_cmd "$agent")
    fi
    flag=$(agent_name_flag "$agent")
    if [[ -n $name && -n $flag ]]; then
        command="$command $flag $(shell_quote "$name")"
    fi
    [[ -n $session_id ]] && command="$command; tmux set-option -p -u @agent_session_id"
    printf '%s\n' "$command"
}

# Window name carrying a session name, keeping the worktree prefix of
# worktree windows ("wt2:feature" + "Fix" => "wt2:Fix").
labelled_window_name() {
    local window_name=$1
    local label=$2
    if [[ $window_name =~ ^(wt[0-9]+): ]]; then
        echo "${BASH_REMATCH[1]}:$label"
    else
        echo "$label"
    fi
}

# ---------------------------------------------------------------------------
# Detection
# ---------------------------------------------------------------------------

# Split an agent pane title ("✳ Topic") into its status glyph and topic.
# Prints "glyph<SEP>topic"; the glyph is empty when the title has none.
split_title() {
    local title=$1
    local first=${title%% *}
    if [[ $first != "$title" && -n $first && ! $first =~ [[:alnum:]] && ${#first} -le 4 ]]; then
        printf '%s%s%s\n' "$first" "$SEP" "${title#* }"
    else
        printf '%s%s\n' "$SEP" "$title"
    fi
}

# True when a title glyph is a spinner (braille patterns, U+2800-U+28FF),
# which agents such as Claude Code show while they are working.
is_busy_glyph() {
    printf '%s' "$1" | LC_ALL=C grep -q $'^\xe2[\xa0-\xa3]'
}

# One record per pane running a configured agent:
# pane_id<SEP>agent<SEP>session:window<SEP>title<SEP>@agent_label<SEP>path<SEP>@agent_session_id
# The command line of each pane's foreground process (read with a single ps
# call) is matched against the agents' regexes, first match wins: unlike
# #{pane_current_command} it also identifies CLIs that run as "node".
# The detected agent is recorded in the pane option @agent_name.
list_agent_panes() {
    local agents="" id
    while IFS= read -r id; do
        agents+="$id$SEP$(agent_match "$id")$SEP"
    done < <(agent_ids)

    local records
    records=$(
        {
            ps -A -o tty=,tpgid=,pgid=,pid=,args= 2>/dev/null
            echo "$SEP"
            tmux list-panes -a -F "#{pane_tty}$SEP#{pane_id}$SEP#{session_name}:#{window_index}$SEP#{pane_title}$SEP#{@agent_label}$SEP#{pane_current_path}$SEP#{@agent_session_id}$SEP#{pane_current_command}" 2>/dev/null
        } | AGENTS="$agents" awk -v sep="$SEP" '
            BEGIN {
                n = split(ENVIRON["AGENTS"], a, sep)
                for (i = 1; i + 1 <= n; i += 2) { ids[++count] = a[i]; res[count] = a[i + 1] }
            }
            $0 == sep { panes = 1; next }
            !panes {
                # Foreground process of each tty: in the terminal process
                # group (tpgid == pgid), preferring the group leader.
                if ($2 != $3) next
                args = $0
                sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]*/, "", args)
                if (!($1 in fg) || $3 == $4) fg[$1] = args
                next
            }
            {
                split($0, f, sep)
                tty = f[1]; sub(/^\/dev\//, "", tty)
                line = (tty in fg) ? fg[tty] : f[8]
                for (i = 1; i <= count; i++) {
                    if (line ~ res[i]) {
                        print f[2] sep ids[i] sep f[3] sep f[4] sep f[5] sep f[6] sep f[7]
                        break
                    }
                }
            }'
    )
    [[ -z $records ]] && return 0

    local commands=() pane agent
    while IFS="$SEP" read -r pane agent _; do
        commands+=(set-option -p -t "$pane" @agent_name "$agent" \;)
    done <<<"$records"
    tmux "${commands[@]}" 2>/dev/null
    echo "$records"
}

# ---------------------------------------------------------------------------
# Main list
# ---------------------------------------------------------------------------

# One line per agent pane: "pane_id<TAB>display", followed by the actions.
list_entries() {
    local ids=() locations=() icons=() names=() paths=()
    local id agent location title label path session_id glyph topic icon
    local location_width=0 icon_width=0 name_width=0
    local -A icon_of=()
    while IFS="$SEP" read -r id agent location title label path session_id; do
        [[ -z $id ]] && continue
        IFS="$SEP" read -r glyph topic <<<"$(split_title "$title")"
        [[ -n $label ]] && topic=$label
        [[ -n ${icon_of[$agent]-} ]] || icon_of[$agent]=$(agent_icon "$agent")
        icon=${icon_of[$agent]}
        ids+=("$id")
        locations+=("$location")
        icons+=("$icon")
        names+=("${glyph:- } $topic")
        paths+=("${path/#"$HOME"/\~}")
        ((${#location} > location_width)) && location_width=${#location}
        ((${#icon} > icon_width)) && icon_width=${#icon}
        ((${#names[-1]} > name_width)) && name_width=${#names[-1]}
    done < <(list_agent_panes)

    local i a b c
    for i in "${!ids[@]}"; do
        printf -v a '%s%*s' "${locations[$i]}" $((location_width - ${#locations[$i]})) ''
        printf -v b '%s%*s' "${icons[$i]}" $((icon_width - ${#icons[$i]})) ''
        printf -v c '%s%*s' "${names[$i]}" $((name_width - ${#names[$i]})) ''
        printf '%s\t%s  %s  %s  %s\n' "${ids[$i]}" "$a" "$b" "$c" "${paths[$i]}"
    done
    printf '%s\t%s\n' "$ACTION_NEW_PROJECT" "+ New agent session in a workspace project (ctrl-n)"
    printf '%s\t%s\n' "$ACTION_NEW_WORKTREE" "+ New agent session in a git worktree (ctrl-w)"
    printf '%s\t%s\n' "$ACTION_STUDY" "+ New agent session on a whole workspace or group (ctrl-s)"
    if [[ -n $(history_agents) ]]; then
        printf '%s\t%s\n' "$ACTION_RESUME" "+ Resume an agent session in a project (ctrl-o)"
        printf '%s\t%s\n' "$ACTION_HISTORY" "+ Search all past agent conversations (ctrl-f)"
    fi
}

preview() {
    local id=$1
    case "$id" in
    "$ACTION_NEW_PROJECT")
        echo "Pick an agent (when several are configured) and a workspace"
        echo "project, open (or create) its tmux session and start the agent"
        echo "in a new window there."
        ;;
    "$ACTION_NEW_WORKTREE")
        echo "Pick an agent (when several are configured), a workspace project"
        echo "and one of its git worktrees (or create a new one), and start the"
        echo "agent in a new window there."
        ;;
    "$ACTION_STUDY")
        echo "Pick an agent (when several are configured) and a workspace"
        echo "(e.g. Github-Org) or a group (e.g. Github-Org/team), and start the"
        echo "agent there: it can then read and search every project under that"
        echo "tree, useful to study a ticket that spans several projects."
        ;;
    "$ACTION_RESUME")
        echo "Pick an agent (when several have saved sessions) and a workspace"
        echo "project, then:"
        echo
        echo "- Claude Code: select one of its worktrees, if it has more than"
        echo "  one, and start \"$(agent_cmd claude) --resume\" there: Claude then"
        echo "  shows its own picker with the conversations of that directory."
        echo "- OpenCode: select one of the sessions of the project (shared by"
        echo "  all its worktrees) and resume it in the worktree it was started in."
        ;;
    "$ACTION_HISTORY")
        echo "Search the conversations saved by every agent with saved sessions"
        echo "(Claude Code: all on this machine, OpenCode: all its projects) and"
        echo "resume the selected one in its original directory, inside the tmux"
        echo "session of its project (or jump to it if it is running)."
        ;;
    %*)
        # Drop the trailing empty lines of the screen so follow mode shows
        # the last lines with content.
        tmux capture-pane -ep -S -60 -t "$id" 2>/dev/null | awk '
            { line = $0; gsub(/\033\[[0-9;]*m/, "", line) }
            line ~ /^[[:space:]]*$/ { blank = blank $0 "\n"; next }
            { printf "%s%s\n", blank, $0; blank = "" }'
        ;;
    esac
}

# Ask the running fzf (via its --listen server, which only accepts actions in
# safe mode) to refresh the preview every second, so it follows the pane live.
# Uses bash's /dev/tcp; it stops as soon as fzf exits and closes the port.
refresh_preview_loop() {
    local port=${FZF_PORT-}
    [[ -n $port ]] || return 0
    local body="refresh-preview"
    local auth=""
    [[ -n ${FZF_API_KEY-} ]] && auth="x-api-key: $FZF_API_KEY"$'\r\n'
    while sleep 1; do
        exec 3<>"/dev/tcp/127.0.0.1/$port" 2>/dev/null || break
        printf 'POST / HTTP/1.1\r\nHost: 127.0.0.1\r\n%sContent-Length: %d\r\nConnection: close\r\n\r\n%s' \
            "$auth" "${#body}" "$body" >&3
        read -r -t 1 _ <&3
        exec 3>&-
    done
}

switch_to_pane() {
    local pane_id=$1
    tmux switch-client -t "$pane_id"
    tmux select-window -t "$pane_id"
    tmux select-pane -t "$pane_id"
}

rename_session() {
    local pane_id=$1
    local title label agent glyph topic
    title=$(tmux display-message -p -t "$pane_id" '#{pane_title}')
    label=$(tmux display-message -p -t "$pane_id" '#{@agent_label}')
    agent=$(tmux display-message -p -t "$pane_id" '#{@agent_name}')
    IFS="$SEP" read -r glyph topic <<<"$(split_title "$title")"
    # Without the agent's own prefix ("OC | "), which would end up in the
    # session title when it is renamed natively.
    [[ -n $agent ]] && history_supports pane_topic "$agent" && topic=$(history_call pane_topic "$agent" "$topic")

    local new_label
    read -rep "New name for '${label:-$topic}' (empty to cancel)> " -i "${label:-$topic}" new_label
    [[ -z $new_label ]] && return 0

    tmux set-option -p -t "$pane_id" @agent_label "$new_label"
    tmux rename-window -t "$pane_id" \
        "$(labelled_window_name "$(tmux display-message -p -t "$pane_id" '#{window_name}')" "$new_label")"

    # Agent-native rename through its session backend (e.g. OpenCode's API),
    # which does not interfere with what the agent is doing.
    if [[ -n $agent ]] && history_supports rename "$agent"; then
        rename_saved_session "$pane_id" "$agent" "$new_label"
        return 0
    fi

    # Agent-native rename, only for agents that have one. Checked right
    # before sending (the user may have taken a while to type the name): not
    # while the agent is working, and not over a draft in its input line, so
    # the text is not mixed with a running turn or submitted with the draft.
    local rename_cmd="" marker reason=""
    [[ -n $agent ]] && rename_cmd=$(agent_rename_cmd "$agent")
    [[ -z $rename_cmd ]] && return 0
    IFS="$SEP" read -r glyph topic <<<"$(split_title "$(tmux display-message -p -t "$pane_id" '#{pane_title}')")"
    marker=$(agent_prompt_marker "$agent")
    if is_busy_glyph "$glyph"; then
        reason="$agent is busy"
    elif [[ -n $marker ]] && ! agent_input_empty "$pane_id" "$marker"; then
        reason="$agent's input is not empty"
    fi
    if [[ -n $reason ]]; then
        echo "$reason: its session was not renamed (pane and window renamed)."
        read -rsn1 -p "Press any key to continue"
        return 0
    fi
    tmux send-keys -t "$pane_id" -l -- "$rename_cmd $new_label"
    tmux send-keys -t "$pane_id" Enter
}

# ---------------------------------------------------------------------------
# New sessions
# ---------------------------------------------------------------------------

# Agent to start: the only configured one (or the only one of the given
# ids), or picked with fzf.
select_agent() {
    local ids=("$@") id
    if (($# == 0)); then
        while IFS= read -r id; do
            ids+=("$id")
        done < <(agent_ids)
    fi
    ((${#ids[@]} == 0)) && return 1
    if ((${#ids[@]} == 1)); then
        echo "${ids[0]}"
        return
    fi
    local selection
    selection=$(for id in "${ids[@]}"; do
        printf '%s\t%s  (%s)\n' "$id" "$(agent_icon "$id")" "$(agent_cmd "$id")"
    done | fzf --delimiter=$'\t' --with-nth=2.. --layout=reverse --prompt="Agent> ")
    [ -z "$selection" ] && return 1
    echo "${selection%%$'\t'*}"
}

# Optional name of a new session.
ask_session_name() {
    local name
    read -rep "Session name (empty for none)> " name
    echo "$name"
}

# Start an agent in a project session (see tmux_open_session_with_command),
# with an optional session name: passed to the agent when it has a name flag
# (or given to the session created up front, see new_saved_session), and
# used for the window name and the pane option @agent_label.
start_agent() {
    local session_name=$1
    local session_root=$2
    local path=$3
    local window_name=$4
    local agent=$5
    local name=$6
    local pane_id session_id
    [[ -n $name ]] && window_name=$(labelled_window_name "$window_name" "$name")
    session_id=$(new_saved_session "$agent" "$path" "$name")
    pane_id=$(tmux_open_session_with_command "$session_name" "$session_root" "$path" \
        "$window_name" "$(launch_command "$agent" "$name" "$session_id")") || return 1
    tmux set-option -p -t "$pane_id" @agent_name "$agent"
    [[ -n $name ]] && tmux set-option -p -t "$pane_id" @agent_label "$name"
    [[ -n $session_id ]] && tmux set-option -p -t "$pane_id" @agent_session_id "$session_id"
    switch_to_pane "$pane_id"
}

new_project_session() {
    local agent selected_project path session_name
    agent=$(select_agent) || return 1
    selected_project=$(select_project "$workspace_dir")
    [ -z "$selected_project" ] && return 1
    path=$(project_path "$workspace_dir" "$selected_project")
    session_name=$(project_session_name "$selected_project")

    start_agent "$session_name" "$path" "$path" "$(worktree_window_name "$path" "$agent")" \
        "$agent" "$(ask_session_name)"
}

# "path<TAB>wtN:branch  ~/path" for each worktree of the repository.
list_worktrees() {
    local repo_path=$1
    local key value path="" branch=""
    while IFS=' ' read -r key value || [[ -n $path ]]; do
        case "$key" in
        worktree) path=$value ;;
        branch) branch=${value#refs/heads/} ;;
        detached) branch="(detached)" ;;
        "")
            [[ -n $path ]] && printf '%s\t%s  %s\n' "$path" \
                "$(basename "$path"):$branch" "${path/#"$HOME"/\~}"
            path=""
            branch=""
            ;;
        esac
    done < <(git -C "$repo_path" worktree list --porcelain)
}

# Pick one of the worktrees of a repository and print its path, or
# ACTION_CREATE_WORKTREE when allow_create is "true" and that entry is chosen.
select_worktree() {
    local repo_path=$1
    local header=$2
    local allow_create=${3:-false}
    local selection
    selection=$(
        {
            list_worktrees "$repo_path"
            # The worktree creation logic numbers worktrees from the wtN directory.
            if [[ $allow_create == "true" && $worktree_abilitate == "true" &&
                $(basename "$repo_path") =~ ^wt[0-9]+$ ]]; then
                printf '%s\t%s\n' "$ACTION_CREATE_WORKTREE" "+ Create a new worktree"
            fi
        } | fzf --delimiter=$'\t' --with-nth=2.. --layout=reverse \
            --prompt="Worktree> " --header="$header"
    )
    [ -z "$selection" ] && return 1
    echo "${selection%%$'\t'*}"
}

new_worktree_session() {
    local agent selected_project repo_path session_name
    agent=$(select_agent) || return 1
    selected_project=$(select_project "$workspace_dir")
    [ -z "$selected_project" ] && return 1
    repo_path=$(project_path "$workspace_dir" "$selected_project")
    session_name=$(project_session_name "$selected_project")

    if ! git -C "$repo_path" rev-parse --git-dir >/dev/null 2>&1; then
        echo "$selected_project is not a git repository"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi

    local worktree_path name
    worktree_path=$(select_worktree "$repo_path" \
        "Start $agent in a worktree of $selected_project" true) || return 1
    name=$(ask_session_name)

    if [[ $worktree_path == "$ACTION_CREATE_WORKTREE" ]]; then
        tmux_open_session "$session_name" "$repo_path"
        cd "$repo_path" || return 1
        # The worktree path is known only once it is created: the session
        # gets its name then (new_saved_session would create it elsewhere).
        local session_id=""
        history_supports new_id "$agent" && session_id=$(history_call new_id "$agent")
        worktree_window_session=$session_name
        worktree_window_command=$(launch_command "$agent" "$name" "$session_id")
        worktree_window_pane=""
        worktree_existing_path=""
        local status
        add_action && status=0 || status=$?
        # The branch already has a worktree and the user chose to move there.
        if ((status == 2)) && [[ -n $worktree_existing_path ]]; then
            start_agent "$session_name" "$repo_path" "$worktree_existing_path" \
                "$(worktree_window_name "$worktree_existing_path" "$(basename "$worktree_existing_path")")" \
                "$agent" "$name"
            return
        fi
        ((status == 0)) || return 1
        if [[ -n $worktree_window_pane ]]; then
            tmux set-option -p -t "$worktree_window_pane" @agent_name "$agent"
            if [[ -n $session_id ]]; then
                tmux set-option -p -t "$worktree_window_pane" @agent_session_id "$session_id"
                [[ -n $name && -n ${new_worktree_path-} ]] &&
                    history_call rename "$agent" "$session_id" "$new_worktree_path" "$name"
            fi
            if [[ -n $name ]]; then
                tmux set-option -p -t "$worktree_window_pane" @agent_label "$name"
                tmux rename-window -t "$worktree_window_pane" "$(labelled_window_name \
                    "$(tmux display-message -p -t "$worktree_window_pane" '#{window_name}')" "$name")"
            fi
        fi
        return
    fi

    start_agent "$session_name" "$repo_path" "$worktree_path" \
        "$(worktree_window_name "$worktree_path" "$(basename "$worktree_path")")" \
        "$agent" "$name"
}

# Start an agent at the workspace or group level, to work across all the
# projects below it.
study_session() {
    local agent selected path
    agent=$(select_agent) || return 1
    selected=$(select_workspace_or_group "$workspace_dir")
    [ -z "$selected" ] && return 1
    path="$workspace_dir/$selected"

    start_agent "$(project_session_name "$selected")" "$path" "$path" "$agent" \
        "$agent" "$(ask_session_name)"
}

# ---------------------------------------------------------------------------
# Saved sessions: resume, search, delete
#
# An agent gets these features through a session backend, chosen with
# @agent_<id>_history: a set of functions named <backend>_<operation>, each
# called with the agent id first.
#
#   has_history               true when the saved sessions can be read
#   list_sessions             one record per saved session, in any order:
#                             agent<SEP>id<SEP>cwd<SEP>last timestamp (UTC,
#                             ISO 8601)<SEP>git branch<SEP>title
#   preview <id>              last messages, as plain text
#   resume_cmd <id>           command resuming a session (run in its cwd)
#   resume_picker             ctrl-o: resume a session of a workspace project
#   maybe_live <id> <cwd>     true when the session may be running somewhere
#                             load_conversations cannot see (delete guard)
#   delete <id>               delete a session (checks and confirmation are
#                             done by delete_conversation)
#
# Optional:
#
#   pane_topic <topic>        topic of a pane title, as it would appear in
#                             the session title
#   new_id                    id to start a new session with, so that its
#                             pane is known to run it from the start
#   create <id> <dir> <name>  create a named session with that id
#   rename <id> <dir> <name>  rename a session natively
#   scope <dir>               key of the sessions an agent started in that
#                             directory can switch to (default: the
#                             directory), see load_conversations
# ---------------------------------------------------------------------------

agent_history() {
    local default=""
    [[ $1 == "claude" || $1 == "opencode" ]] && default=$1
    get_tmux_option_allow_empty "@agent_${1}_history" "$default"
}

# Backend of each agent, "" for none, filled by history_backend.
declare -A HISTORY_BACKENDS=()

# Set REPLY to the backend of an agent. Fails when it has none (or an
# unknown one), or its saved sessions cannot be read.
history_backend() {
    local agent=$1 backend
    if [[ -z ${HISTORY_BACKENDS[$agent]+set} ]]; then
        backend=$(agent_history "$agent")
        if [[ $backend == "claude" || $backend == "opencode" ]] && "${backend}_has_history" "$agent"; then
            HISTORY_BACKENDS[$agent]=$backend
        else
            HISTORY_BACKENDS[$agent]=""
        fi
    fi
    REPLY=${HISTORY_BACKENDS[$agent]}
    [[ -n $REPLY ]]
}

# True when the backend of an agent has an operation:
# history_supports <operation> <agent>
history_supports() {
    history_backend "$2" && declare -F "${REPLY}_$1" >/dev/null
}

# Run an operation of the backend of an agent:
# history_call <operation> <agent> [arguments...]
history_call() {
    local operation=$1 agent=$2 backend
    history_backend "$agent" || return 1
    backend=$REPLY
    declare -F "${backend}_$operation" >/dev/null || return 1
    "${backend}_$operation" "$agent" "${@:3}"
}

# The configured agents that have saved sessions, one per line.
history_agents() {
    local id
    while IFS= read -r id; do
        history_backend "$id" && echo "$id"
    done < <(agent_ids)
    return 0
}

# Scope of each agent<SEP>directory, filled by session_scope.
declare -A SESSION_SCOPES=()

# Set REPLY to the scope of a directory for an agent (see the backend
# operation scope).
session_scope() {
    local agent=$1 dir=$2 key
    key=$agent$SEP$dir
    if [[ -z ${SESSION_SCOPES[$key]+set} ]]; then
        if history_supports scope "$agent"; then
            SESSION_SCOPES[$key]=$(history_call scope "$agent" "$dir")
        else
            SESSION_SCOPES[$key]=$dir
        fi
    fi
    REPLY=${SESSION_SCOPES[$key]}
}

# Id of a new session of an agent started in a directory, when its backend
# can pick one (empty otherwise). With a name, the session is created with
# it right away, for agents that have no flag to name a session at launch.
new_saved_session() {
    local agent=$1
    local dir=$2
    local name=$3
    local session_id
    history_supports new_id "$agent" || return 0
    session_id=$(history_call new_id "$agent") || return 0
    [[ -n $name ]] && history_call create "$agent" "$session_id" "$dir" "$name"
    echo "$session_id"
}

# ---------------------------------------------------------------------------
# Claude Code backend
# ---------------------------------------------------------------------------

# Directory where Claude Code stores the conversations, one *.jsonl file
# per conversation (named after its session id) in a directory per project.
# NB: this is Claude Code's internal format, not a documented interface.
claude_projects_dir() {
    echo "$(normalize_dir "${CLAUDE_CONFIG_DIR:-$HOME/.claude}")/projects"
}

# One record per saved conversation, newest first:
# file<SEP>cwd<SEP>last timestamp<SEP>git branch<SEP>title
# The title is the /rename name, else Claude's generated title, else the
# first prompt. Only a few fields are extracted, without parsing the JSON.
list_conversations() {
    local files=()
    local file
    for file in "$(claude_projects_dir)"/*/*.jsonl; do
        [ -f "$file" ] && files+=("$file")
    done
    ((${#files[@]} == 0)) && return 0
    awk -v sep="$SEP" '
        function unescape(s) {
            gsub(/\\[nrt]/, " ", s)
            gsub(/\\"/, "\"", s)
            gsub(/\\\\/, "\\", s)
            gsub(sep, " ", s)
            return s
        }
        # Value of the first "key":"value" string field of the line
        function field(key,   prefix, rest) {
            prefix = "\"" key "\":\""
            if (!index($0, prefix)) return ""
            if (!match($0, "\"" key "\":\"([^\"\\\\]|\\\\.)*\"")) return ""
            return unescape(substr($0, RSTART + length(prefix), RLENGTH - length(prefix) - 1))
        }
        function flush() {
            if (file != "" && cwd != "") {
                title = custom != "" ? custom : (ai != "" ? ai : prompt)
                if (title == "") title = "(no prompt)"
                print file sep cwd sep stamp sep branch sep title
            }
        }
        FNR == 1 {
            flush()
            file = FILENAME; cwd = ""; stamp = ""; branch = ""
            custom = ""; ai = ""; prompt = ""
        }
        {
            if (cwd == "") cwd = field("cwd")
            v = field("timestamp"); if (v != "") stamp = v
            v = field("gitBranch"); if (v != "") branch = v
        }
        index($0, "\"type\":\"custom-title\"") { v = field("customTitle"); if (v != "") custom = v }
        index($0, "\"type\":\"ai-title\"") { v = field("aiTitle"); if (v != "") ai = v }
        prompt == "" && index($0, "\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"") {
            v = field("content")
            if (v != "" && substr(v, 1, 1) != "<") prompt = v
        }
        END { flush() }
    ' "${files[@]}" | LC_ALL=C sort -t "$SEP" -k3,3r
}

# Always available, as before backends existed: "claude --resume" works
# without saved conversations, and the search then says there are none.
claude_has_history() {
    return 0
}

claude_list_sessions() {
    list_conversations | awk -F "$SEP" -v OFS="$SEP" -v agent="$1" '{
        n = split($1, parts, "/"); id = parts[n]; sub(/\.jsonl$/, "", id)
        $1 = id
        print agent, $0
    }'
}

# Transcript of a conversation. Only session ids are accepted, so the path
# cannot point outside the projects directory.
claude_file() {
    local id=$1 file
    [[ $id =~ ^[0-9a-fA-F-]+$ ]] || return 1
    for file in "$(claude_projects_dir)"/*/"$id".jsonl; do
        [ -f "$file" ] && echo "$file" && return 0
    done
    return 1
}

# Last messages of a saved conversation, as plain text.
preview_conversation() {
    local file=$1
    [ -f "$file" ] || return 0
    echo "Conversation $(basename "$file" .jsonl)"
    echo
    tail -n 400 "$file" | awk '
        function text(s) {
            gsub(/\\n/, "\n", s); gsub(/\\t/, "  ", s)
            gsub(/\\"/, "\"", s); gsub(/\\\\/, "\\", s)
            return s
        }
        index($0, "\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"") {
            if (match($0, /"content":"([^"\\]|\\.)*"/)) {
                s = substr($0, RSTART + 11, RLENGTH - 12)
                if (substr(s, 1, 1) != "<") print "\033[1m> " text(s) "\033[0m\n"
            }
        }
        index($0, "\"type\":\"assistant\"") {
            line = $0
            while (match(line, /"type":"text","text":"([^"\\]|\\.)*"/)) {
                print text(substr(line, RSTART + 22, RLENGTH - 23)) "\n"
                line = substr(line, RSTART + RLENGTH)
            }
        }' | tail -n 80
}

claude_preview() {
    local file
    file=$(claude_file "$2") || return 0
    preview_conversation "$file"
}

claude_resume_cmd() {
    printf '%s --resume %s\n' "$(agent_cmd "$1")" "$2"
}

# Open a window in a project (or one of its worktrees) running
# "claude --resume": Claude Code then shows its own picker with the
# conversations started in that directory.
claude_resume_picker() {
    local agent=$1
    local selected_project path session_name
    selected_project=$(select_project "$workspace_dir")
    [ -z "$selected_project" ] && return 1
    path=$(project_path "$workspace_dir" "$selected_project")
    session_name=$(project_session_name "$selected_project")

    # Conversations are stored per directory: ask which worktree when the
    # project has more than one.
    if git -C "$path" rev-parse --git-dir >/dev/null 2>&1 &&
        (($(git -C "$path" worktree list --porcelain | grep -c '^worktree ') > 1)); then
        path=$(select_worktree "$path" "Resume $agent in a worktree of $selected_project") || return 1
    fi

    local pane_id
    pane_id=$(tmux_open_session_with_command "$session_name" \
        "$(project_path "$workspace_dir" "$selected_project")" "$path" \
        "$(worktree_window_name "$path" "$agent")" "$(agent_cmd "$agent") --resume") || return 1
    tmux set-option -p -t "$pane_id" @agent_name "$agent"
    switch_to_pane "$pane_id"
}

# The running Claude Code processes, read from the sessions/<pid>.json files
# Claude Code keeps while running (removed on exit): one "session id<SEP>
# tmux pane id" line each, the pane empty when not run in tmux. A file is
# trusted only while its process is alive and, where /proc is available,
# started at the recorded procStart, so a leftover file whose pid was reused
# is ignored. Fails, so that callers fall back to a coarser check, when the
# directory does not exist (Claude Code too old to write it) or the file of
# a running process has no readable session id (being rewritten, or its
# format changed).
# NB: this is Claude Code's internal format, not a documented interface.
running_claude_sessions() {
    local dir file pid json start stat session pane
    local q='"[[:space:]]*:[[:space:]]*"'
    dir="$(dirname "$(claude_projects_dir)")/sessions"
    [ -d "$dir" ] || return 1
    for file in "$dir"/*.json; do
        [ -f "$file" ] || continue
        pid=${file##*/}
        pid=${pid%.json}
        [[ $pid =~ ^[0-9]+$ ]] || continue
        kill -0 "$pid" 2>/dev/null || continue
        json=$(cat -- "$file" 2>/dev/null) || continue
        if [[ $json =~ \"procStart${q}([0-9]+)\" ]] && start=${BASH_REMATCH[1]} &&
            stat=$(cat "/proc/$pid/stat" 2>/dev/null); then
            read -ra stat <<<"${stat##*) }"
            [[ ${stat[19]} == "$start" ]] || continue
        fi
        [[ $json =~ \"sessionId${q}([0-9a-fA-F-]+)\" ]] || return 1
        session=${BASH_REMATCH[1]}
        pane=""
        [[ $json =~ \"tmux${q}[^\"]*(%[0-9]+)\" ]] && pane=${BASH_REMATCH[1]}
        printf '%s%s%s\n' "$session" "$SEP" "$pane"
    done
    return 0
}

# Run by a Claude process, anywhere, that reports this session id. A Claude
# pane with no such process (or all of them, without that information) may
# run any conversation of its directory it is not known to run another one
# (its title may not match yet), so those conversations count as live too.
claude_maybe_live() {
    local agent=$1 id=$2 cwd=$3
    local sessions session session_pane i
    local -A covered=()
    if sessions=$(running_claude_sessions); then
        while IFS="$SEP" read -r session session_pane; do
            [[ -n $session && $session == "$id" ]] && return 0
            [[ -n $session_pane ]] && covered[$session_pane]=1
        done <<<"$sessions"
    fi
    for i in "${!PANE_IDS[@]}"; do
        [[ ${PANE_AGENTS[i]} == "$agent" && ${PANE_PATHS[i]} == "$cwd" &&
            -z ${PANE_SESSION_IDS[i]} && -z ${covered[${PANE_IDS[i]}]-} ]] && return 0
    done
    return 1
}

# Delete a conversation: its transcript plus the data Claude Code keeps
# under the same session id (subagent transcripts and tool results, file
# history used to rewind edits, session environment). Claude Code has no
# command for this.
claude_delete() {
    local id=$2 file config_dir
    file=$(claude_file "$id") || return 1
    config_dir=$(dirname "$(claude_projects_dir)")
    rm -rf -- "$file" "${file%.jsonl}" "$config_dir/file-history/$id" "$config_dir/session-env/$id"
}

# ---------------------------------------------------------------------------
# OpenCode backend
#
# OpenCode keeps its sessions in its background service, reached through
# its CLI: "opencode session" for export and delete, "opencode api" (the
# service's HTTP API) for what the CLI cannot do: list the sessions of every
# project (the CLI lists one project), create a session with a chosen id and
# title, rename a session, list the sessions running a turn. The JSON is
# read with jq. The program is the first word of @agent_<id>_cmd.
# ---------------------------------------------------------------------------

opencode_bin() {
    local bin
    read -r bin _ <<<"$(agent_cmd "$1")"
    printf '%s\n' "$bin"
}

opencode_has_history() {
    command -v "$(opencode_bin "$1")" >/dev/null 2>&1 && command -v jq >/dev/null 2>&1
}

# Session ids are "ses_..."; anything else is refused before reaching the
# CLI (e.g. an id starting with "-" taken for an option).
opencode_valid_id() {
    [[ $1 =~ ^ses[0-9A-Za-z_]+$ ]]
}

# Top-level sessions of every project (child sessions belong to subagents).
opencode_list_sessions() {
    "$(opencode_bin "$1")" api session.list --param parentID=null --param limit=1000 2>/dev/null |
        jq -r --arg agent "$1" --arg sep "$SEP" '
            def clean: gsub("[\\t\\n\\r\u001f]"; " ");
            .data[]? | select((.location.directory // "") != "")
            | [$agent, .id, (.location.directory | clean),
               ((.time.updated // .time.created // 0) / 1000 | floor
                | strftime("%Y-%m-%dT%H:%M:%S.000Z")),
               "",
               ((.title // "") | clean | if . == "" then "(untitled)" else . end)]
            | join($sep)' 2>/dev/null
}

opencode_preview() {
    opencode_valid_id "$2" || return 0
    echo "Session $2"
    echo
    "$(opencode_bin "$1")" session export "$2" 2>/dev/null | jq -r '
        .messages[]?
        | if .type == "user" then "\u001b[1m> " + (.text // "") + "\u001b[0m\n"
          elif .type == "assistant" then (.content[]? | select(.type == "text") | .text + "\n")
          else empty end' 2>/dev/null | tail -n 80
}

# "opencode -s <id>" works in the directory the session was started in,
# wherever it is run; resume_conversation runs it there anyway, so that the
# pane and its window match the session.
opencode_resume_cmd() {
    printf '%s -s %s\n' "$(agent_cmd "$1")" "$2"
}

# A session id in OpenCode's format: "ses_", 12 hex digits of the creation
# time in ms (inverted, so newer sessions sort first) and 14 random base62
# characters. "opencode -s <id>" creates the session when it does not exist.
opencode_new_id() {
    local now=${EPOCHREALTIME-} ms suffix="" i
    local chars=0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz
    if [[ -n $now ]]; then
        now=${now/[.,]/}
        ms=$((10#$now / 1000))
    else
        ms=$(($(date +%s) * 1000))
    fi
    for ((i = 0; i < 14; i++)); do
        suffix+=${chars:RANDOM % 62:1}
    done
    printf 'ses_%012x%s\n' $((~(ms * 4096) & 0xffffffffffff)) "$suffix"
}

# Create a session with a chosen id and title; does nothing when a session
# with that id exists already.
opencode_create() {
    local body
    opencode_valid_id "$2" || return 1
    body=$(jq -cn --arg id "$2" --arg dir "$3" --arg title "$4" \
        '{id: $id, title: $title, location: {directory: $dir}}') || return 1
    "$(opencode_bin "$1")" api session.create -d "$body" >/dev/null 2>&1
}

# Rename a session, creating it first when its pane has not saved it yet
# (a new session is saved with its first message; creating an existing
# session does nothing).
opencode_rename() {
    local body
    # Its status does not matter: session.update fails when there is no
    # session to rename.
    opencode_create "$@"
    body=$(jq -cn --arg title "$4" '{title: $title}') || return 1
    "$(opencode_bin "$1")" api session.update --param sessionID="$2" -d "$body" >/dev/null 2>&1
}

# Pane title: "OC | <session title>", "OpenCode" before a session is open.
opencode_pane_topic() {
    local topic=$2
    [[ $topic == "OpenCode" ]] && topic=""
    printf '%s\n' "${topic#OC | }"
}

# Git common directory and origin URL of a directory, on two lines; fails
# outside a repository.
repo_identity() {
    local common
    common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    echo "$common"
    git -C "$1" config --get remote.origin.url 2>/dev/null
    return 0
}

# Running a turn (in any client), or possibly open in an OpenCode pane of
# the session's directory or of the same repository: the TUI lists (and can
# switch to) the sessions of the whole project, which spans all the
# worktrees of a repository, so a pane pinned to another session may run
# this one too. OpenCode's project id is not derived from anything git
# shows (it is the root commit only for repositories without a remote), so
# repositories are compared with git: same common directory (a worktree),
# or same origin URL (a clone, which may share the project). Fails closed:
# when OpenCode cannot answer, or the session's directory is gone, any
# OpenCode pane counts.
opencode_maybe_live() {
    local agent=$1 id=$2 cwd=$3
    local bin active i path session_repo="" pane_repo session_common session_origin
    local pane_common pane_origin
    bin=$(opencode_bin "$agent")
    active=$("$bin" api session.active 2>/dev/null) || return 0
    jq -e '.data | type == "object"' >/dev/null 2>&1 <<<"$active" || return 0
    jq -e --arg id "$id" '.data | has($id)' >/dev/null 2>&1 <<<"$active" && return 0
    local gone=""
    [ -d "$cwd" ] || gone=1
    [[ -z $gone ]] && session_repo=$(repo_identity "$cwd")
    {
        read -r session_common
        read -r session_origin
    } <<<"$session_repo"
    for i in "${!PANE_IDS[@]}"; do
        [[ ${PANE_AGENTS[i]} == "$agent" ]] || continue
        [[ -n $gone ]] && return 0
        path=${PANE_PATHS[i]}
        [[ $path == "$cwd" ]] && return 0
        [[ -n $session_common ]] || continue
        pane_repo=$(repo_identity "$path") || continue
        {
            read -r pane_common
            read -r pane_origin
        } <<<"$pane_repo"
        [[ $pane_common == "$session_common" ]] && return 0
        [[ -n $session_origin && $pane_origin == "$session_origin" ]] && return 0
    done
    return 1
}

opencode_delete() {
    opencode_valid_id "$2" || return 1
    "$(opencode_bin "$1")" session delete "$2" >/dev/null
}

# The TUI can switch to any session of its project, which spans all the
# worktrees of a repository: the repository's git common directory, else the
# directory itself.
opencode_scope() {
    local common
    if common=$(git -C "$2" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
        printf 'git:%s\n' "$common"
    else
        printf 'dir:%s\n' "$2"
    fi
}

# Pick one of the sessions of a project (shared by all its worktrees) in the
# conversation list and resume it in the directory it was started in. The
# project's sessions are the ones of the same scope ("opencode session list"
# can disagree with the project the API records a session in).
opencode_resume_picker() {
    local agent=$1
    local selected_project path project_scope line id cwd filter=""
    selected_project=$(select_project "$workspace_dir")
    [ -z "$selected_project" ] && return 1
    path=$(project_path "$workspace_dir" "$selected_project")
    session_scope "$agent" "$path"
    project_scope=$REPLY
    while IFS= read -r line; do
        IFS="$SEP" read -r _ id cwd _ <<<"$line"
        session_scope "$agent" "$cwd"
        [[ $REPLY == "$project_scope" || $cwd == "$path"/* ]] && filter+="$agent$SEP$id "
    done < <(list_sessions "$agent")
    if [[ -z $filter ]]; then
        pause "No $agent sessions saved in $selected_project."
        return 1
    fi
    CONV_FILTER=$filter CONV_AGENT=$agent history_session "$agent sessions of $selected_project"
}

# ---------------------------------------------------------------------------
# Saved sessions, for every agent with a backend
# ---------------------------------------------------------------------------

# The list_sessions records of the agents with saved sessions (or of one
# agent), newest first.
list_sessions() {
    local only=${1-} agent
    while IFS= read -r agent; do
        [[ -z $only || $agent == "$only" ]] && history_call list_sessions "$agent"
    done < <(history_agents) | LC_ALL=C sort -t "$SEP" -k4,4r
}

# The panes running an agent with saved sessions into the PANE_* arrays: id,
# agent, directory, title without its status glyph (see pane_topic),
# @agent_label and @agent_session_id (set when this script starts or resumes
# a session that it knows the id of).
load_agent_panes() {
    PANE_IDS=()
    PANE_AGENTS=()
    PANE_PATHS=()
    PANE_TOPICS=()
    PANE_LABELS=()
    PANE_SESSION_IDS=()
    local id agent location title label path session_id glyph topic
    while IFS="$SEP" read -r id agent location title label path session_id; do
        history_backend "$agent" || continue
        IFS="$SEP" read -r glyph topic <<<"$(split_title "$title")"
        history_supports pane_topic "$agent" && topic=$(history_call pane_topic "$agent" "$topic")
        PANE_IDS+=("$id")
        PANE_AGENTS+=("$agent")
        PANE_PATHS+=("$path")
        PANE_TOPICS+=("$topic")
        PANE_LABELS+=("$label")
        PANE_SESSION_IDS+=("$session_id")
    done < <(list_agent_panes)
}

# Fill CONV_LINES with the list_sessions records (of all agents, or of one)
# plus a seventh field, the pane running the session, if any, and the PANE_*
# arrays. tmux does not know which session a pane runs:
# - a pane started or resumed by this script carries the session id and is
#   matched on it, but only while that session is the most recently used
#   one of its directory (of its scope, for backends that have one): after
#   the agent switches to another session (e.g. Claude's /clear or /resume,
#   or OpenCode's session list, which spans the worktrees of a repository)
#   and uses it, that one becomes the newest and the pinned id is ignored
#   (also while a new session is not saved yet);
# - other panes are matched on agent, directory and title, and only to the
#   most recent such session (the one being written to), so older sessions
#   with the same title are not taken for running ones.
load_conversations() {
    local only=${1-}
    load_agent_panes
    CONV_LINES=()
    local lines=() line agent id cwd stamp branch title pane i dir scope
    local line_agent line_id line_cwd
    local -A newest=() cwd_of=() claimed=()
    while IFS= read -r line; do
        [[ -z $line ]] && continue
        lines+=("$line")
        IFS="$SEP" read -r agent id cwd _ <<<"$line"
        cwd_of[$agent$SEP$id]=$cwd
        # Records are sorted newest first.
        [[ -n ${newest[$agent$SEP$cwd]-} ]] || newest[$agent$SEP$cwd]=$id
    done < <(list_sessions "$only")

    # Pins before validation: pane per agent<SEP>id.
    local -A pinned_by=()
    for i in "${!PANE_IDS[@]}"; do
        [[ -n ${PANE_SESSION_IDS[i]} ]] && pinned_by[${PANE_AGENTS[i]}$SEP${PANE_SESSION_IDS[i]}]=${PANE_IDS[i]}
    done

    for i in "${!PANE_IDS[@]}"; do
        id=${PANE_SESSION_IDS[i]}
        agent=${PANE_AGENTS[i]}
        [[ -z $id ]] && continue
        [[ -n $only && $agent != "$only" ]] && continue
        dir=${cwd_of[$agent$SEP$id]-}
        if [[ -z $dir ]]; then
            PANE_SESSION_IDS[i]=""
        elif history_supports scope "$agent"; then
            # The agent can switch to sessions of other directories of the
            # same scope: the pin holds while no session of that scope was
            # used after it, except sessions other panes are pinned to (e.g.
            # an agent in each worktree of a repository). Limit: a pane that
            # switches to a session another pane is pinned to keeps its pin.
            session_scope "$agent" "$dir"
            scope=$REPLY
            for line in "${lines[@]}"; do
                IFS="$SEP" read -r line_agent line_id line_cwd _ <<<"$line"
                [[ $line_agent == "$agent" ]] || continue
                [[ $line_id == "$id" ]] && break
                [[ -n ${pinned_by[$agent$SEP$line_id]-} ]] && continue
                session_scope "$agent" "$line_cwd"
                if [[ $REPLY == "$scope" ]]; then
                    PANE_SESSION_IDS[i]=""
                    break
                fi
            done
        elif [[ ${newest[$agent$SEP$dir]-} != "$id" ]]; then
            PANE_SESSION_IDS[i]=""
        fi
    done

    for line in "${lines[@]}"; do
        IFS="$SEP" read -r agent id cwd stamp branch title <<<"$line"
        pane=""
        for i in "${!PANE_IDS[@]}"; do
            if [[ ${PANE_AGENTS[i]} == "$agent" && ${PANE_SESSION_IDS[i]} == "$id" ]]; then
                pane=${PANE_IDS[i]}
                break
            fi
        done
        if [[ -z $pane ]]; then
            for i in "${!PANE_IDS[@]}"; do
                [[ ${PANE_AGENTS[i]} == "$agent" ]] || continue
                [[ -n ${PANE_SESSION_IDS[i]} || -n ${claimed[${PANE_IDS[i]}]-} ]] && continue
                if [[ ${PANE_PATHS[i]} == "$cwd" &&
                    (${PANE_TOPICS[i]} == "$title" || ${PANE_LABELS[i]} == "$title") ]]; then
                    pane=${PANE_IDS[i]}
                    break
                fi
            done
        fi
        [[ -n $pane ]] && claimed[$pane]=1
        CONV_LINES+=("$line$SEP$pane")
    done
}

conversation_records() {
    load_conversations "${1-}"
    ((${#CONV_LINES[@]} > 0)) && printf '%s\n' "${CONV_LINES[@]}"
    return 0
}

# The conversation_records record of one session.
conversation_record() {
    local agent=$1 id=$2
    conversation_records "$agent" | awk -F "$SEP" -v a="$agent" -v i="$id" \
        '$1 == a && $2 == i { print; exit }'
}

# Whether the conversation search shows sessions whose recorded directory no
# longer exists: hidden by default, remembered between popups in the tmux
# option @agent_sessions_show_missing.
show_missing_sessions() {
    [[ $(get_tmux_option "@agent_sessions_show_missing" "false") == "true" ]]
}

toggle_missing_sessions() {
    if show_missing_sessions; then
        tmux set-option -g @agent_sessions_show_missing "false"
    else
        tmux set-option -g @agent_sessions_show_missing "true"
    fi
}

# Directory existence, checked once per distinct directory: the list is
# rebuilt on every fzf reload and many sessions share a directory.
declare -A DIR_EXISTS=()
dir_exists() {
    local dir=$1
    [[ -n $dir ]] || return 1
    if [[ -z ${DIR_EXISTS["$dir"]+set} ]]; then
        if [ -d "$dir" ]; then
            DIR_EXISTS["$dir"]=1
        else
            DIR_EXISTS["$dir"]=0
        fi
    fi
    [[ ${DIR_EXISTS["$dir"]} == 1 ]]
}

# True when there is at least one saved session (respecting CONV_AGENT and
# CONV_FILTER), even when all of them are hidden for a missing directory.
has_saved_sessions() {
    local line agent id
    local filter=" ${CONV_FILTER-} "
    while IFS= read -r line; do
        [[ -z $line ]] && continue
        IFS="$SEP" read -r agent id _ <<<"$line"
        [[ -n ${CONV_FILTER-} && $filter != *" $agent$SEP$id "* ]] && continue
        return 0
    done < <(conversation_records "${CONV_AGENT-}")
    return 1
}

# "agent<TAB>id<TAB>display" for each saved session (of the agent CONV_AGENT
# when set), or only for the "agent<SEP>id" pairs listed in CONV_FILTER
# (space-separated) when set. Sessions whose recorded directory no longer
# exists are hidden unless show_missing_sessions is true, in which case they
# are marked with ✗.
# The agent icon is shown when the sessions of several agents are listed.
conversation_entries() {
    local line agent id cwd stamp branch title pane marker when
    local records=() titles=() icons=()
    local -A icon_of=()
    local filter=" ${CONV_FILTER-} "
    local show_missing=""
    show_missing_sessions && show_missing=1
    while IFS= read -r line; do
        IFS="$SEP" read -r agent id cwd stamp branch title pane <<<"$line"
        [[ -n ${CONV_FILTER-} && $filter != *" $agent$SEP$id "* ]] && continue
        if ! dir_exists "$cwd" && [[ -z $show_missing ]]; then
            continue
        fi
        ((${#title} > 60)) && title="${title:0:57}..."
        [[ -n ${icon_of[$agent]-} ]] || icon_of[$agent]=$(agent_icon "$agent")
        records+=("$line")
        titles+=("$title")
        icons+=("${icon_of[$agent]}")
    done < <(conversation_records "${CONV_AGENT-}")

    local title_width=0 icon_width=0 icon
    for title in "${titles[@]}"; do
        ((${#title} > title_width)) && title_width=${#title}
    done
    if ((${#icon_of[@]} > 1)); then
        for icon in "${icons[@]}"; do
            ((${#icon} > icon_width)) && icon_width=${#icon}
        done
    fi

    local i padded icon_column mark
    for i in "${!records[@]}"; do
        IFS="$SEP" read -r agent id cwd stamp branch title pane <<<"${records[$i]}"
        marker=" "
        [[ -n $pane ]] && marker="●"
        mark=""
        dir_exists "$cwd" || mark="✗ "
        when=${stamp:0:16}
        # Padded in place: a subshell per conversation is slow with many.
        printf -v padded '%s%*s' "${titles[$i]}" $((title_width - ${#titles[$i]})) ''
        icon_column=""
        ((icon_width > 0)) &&
            printf -v icon_column '%s%*s  ' "${icons[$i]}" $((icon_width - ${#icons[$i]})) ''
        printf '%s\t%s\t%s %s  %s%s  %s%s%s\n' "$agent" "$id" "$marker" "${when/T/ }" \
            "$icon_column" "$padded" "$mark" "${cwd/#"$HOME"/\~}" "${branch:+  [$branch]}"
    done
}

preview_saved_session() {
    history_call preview "$1" "$2"
    return 0
}

# Resume a saved session in its directory, inside the tmux session it
# belongs to; jump to it instead when it is already running.
resume_conversation() {
    local agent=$1
    local id=$2
    local cwd pane_id
    IFS="$SEP" read -r _ _ cwd _ _ _ pane_id <<<"$(conversation_record "$agent" "$id")"
    if [[ -n $pane_id ]]; then
        switch_to_pane "$pane_id"
        return
    fi
    if [[ -z $cwd ]]; then
        pause "This session does not exist anymore."
        return 1
    fi
    if [ ! -d "$cwd" ]; then
        echo "The directory of this session does not exist anymore:"
        echo "$cwd"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi

    local session_name session_root
    {
        read -r session_name
        read -r session_root
    } < <(session_for_path "$workspace_dir" "$cwd")
    [ -d "$session_root" ] || session_root=$cwd

    # Name the window after the worktree also when the session was started
    # in a subdirectory of it.
    local repo_root
    repo_root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || repo_root=$cwd

    # Record the session in the pane so it is recognised exactly while
    # running; the option is cleared when the agent exits, so that a later
    # agent started in the same pane is not taken for this session.
    pane_id=$(tmux_open_session_with_command "$session_name" "$session_root" "$cwd" \
        "$(worktree_window_name "$repo_root" "$agent")" \
        "$(history_call resume_cmd "$agent" "$id"); tmux set-option -p -u @agent_session_id") || return 1
    tmux set-option -p -t "$pane_id" @agent_name "$agent"
    tmux set-option -p -t "$pane_id" @agent_session_id "$id"
    switch_to_pane "$pane_id"
}

# Delete a saved session after confirmation. Running sessions are refused:
# the ones matched to a pane, and the ones the backend says may be live.
delete_conversation() {
    local agent=$1
    local id=$2
    # fzf's execute leaves the previous output on the terminal.
    printf '\033[H\033[2J'
    if ! history_supports delete "$agent"; then
        pause "$agent sessions cannot be deleted."
        return 1
    fi

    local line line_id cwd="" stamp title pane
    load_conversations "$agent"
    for line in "${CONV_LINES[@]}"; do
        [[ ${line%%"$SEP"*} == "$agent" ]] || continue
        IFS="$SEP" read -r _ line_id cwd stamp _ title pane <<<"$line"
        [[ $line_id == "$id" ]] && break
        cwd=""
    done
    # Refuse sessions list_sessions did not return (e.g. no working directory
    # recorded yet, or gone since fzf listed them): nothing can be said about
    # them.
    if [[ -z $cwd ]]; then
        pause "Cannot read this $agent session (gone, or no working directory recorded yet): $id"
        return 1
    fi
    if [[ -n $pane ]] || history_call maybe_live "$agent" "$id" "$cwd"; then
        echo "\"$title\" may be live: $agent is running in ${cwd/#"$HOME"/\~} or in its project."
        echo "Live sessions cannot be deleted: close that session first."
        read -rsn1 -p "Press any key to continue"
        return 1
    fi

    echo "Agent:     $agent"
    echo "Title:     $title"
    echo "Directory: ${cwd/#"$HOME"/\~}"
    stamp=${stamp:0:16}
    echo "Last used: ${stamp/T/ } UTC"
    echo
    local answer
    read -rp "Delete this session? It cannot be resumed afterwards [y/N] " answer
    [[ $answer == "y" ]] || return 0
    history_call delete "$agent" "$id" || pause "$agent could not delete the session."
}

# Rename the session a pane runs through the backend of its agent: the one
# it is matched to, or the session id pinned on it when that session is not
# saved yet (a new session is saved with its first message).
rename_saved_session() {
    local pane_id=$1
    local agent=$2
    local name=$3
    local line id="" cwd="" pane pinned record_id record_cwd
    load_conversations "$agent"
    for line in "${CONV_LINES[@]}"; do
        IFS="$SEP" read -r _ record_id record_cwd _ _ _ pane <<<"$line"
        if [[ $pane == "$pane_id" ]]; then
            id=$record_id
            cwd=$record_cwd
            break
        fi
    done
    if [[ -z $id ]]; then
        pinned=$(tmux display-message -p -t "$pane_id" '#{@agent_session_id}')
        if [[ -n $pinned ]] && ! printf '%s\n' "${CONV_LINES[@]}" |
            awk -F "$SEP" -v i="$pinned" '$2 == i { found = 1 } END { exit !found }'; then
            id=$pinned
            cwd=$(tmux display-message -p -t "$pane_id" '#{pane_current_path}')
        fi
    fi
    if [[ -z $id ]]; then
        pause "The $agent session of this pane is not known: its session was not renamed (pane and window renamed)."
        return 0
    fi
    history_call rename "$agent" "$id" "$cwd" "$name" ||
        pause "$agent could not rename its session (pane and window renamed)."
}

# Open a window in a workspace project to resume one of its sessions, with
# the agent's own picker.
resume_session() {
    local agents=() agent
    mapfile -t agents < <(history_agents)
    ((${#agents[@]} > 0)) || return 1
    agent=$(select_agent "${agents[@]}") || return 1
    history_call resume_picker "$agent"
}

history_session() {
    local header=${1:-Conversation}
    local self_quoted entries selection agent id
    self_quoted=$(printf '%q' "$self")
    entries=$(conversation_entries)
    # Open the popup even when everything is hidden, so ctrl-t can show it.
    if [[ -z $entries ]] && ! has_saved_sessions; then
        pause "No saved sessions found (agents with saved sessions: $(history_agents | paste -sd ' ' -))."
        return 1
    fi
    # CONV_FILTER and CONV_AGENT are in the environment of the reload too.
    selection=$( { [[ -n $entries ]] && printf '%s\n' "$entries"; } |
        CONV_FILTER=${CONV_FILTER-} CONV_AGENT=${CONV_AGENT-} fzf \
            --delimiter=$'\t' --with-nth=3.. --layout=reverse \
            --prompt="Conversation> " \
            --header="$header"$'\n'"enter: resume in its directory and session (● = running, jump to it)"$'\n'"ctrl-t: show/hide missing directories (✗) | ctrl-d: delete | esc: back" \
            --with-shell='bash -c' \
            --bind="ctrl-t:execute-silent($self_quoted --toggle-missing)+reload($self_quoted --conversation-entries)" \
            --bind="ctrl-d:execute($self_quoted --delete-conversation {1} {2})+reload($self_quoted --conversation-entries)" \
            --preview="$self_quoted --preview-conversation {1} {2}" \
            --preview-window='right,50%,follow,wrap') || return 1

    IFS=$'\t' read -r agent id _ <<<"$selection"
    resume_conversation "$agent" "$id"
}

# ---------------------------------------------------------------------------

main() {
    local self_quoted history_keys=""
    self_quoted=$(printf '%q' "$self")
    [[ -n $(history_agents) ]] && history_keys=",ctrl-o,ctrl-f"
    while true; do
        local entries header output status key selection id
        entries=$(list_entries)
        header="enter/double-click: switch | ctrl-r: rename"$'\n'"ctrl-n: new in project | ctrl-w: new in worktree | ctrl-s: study"
        [[ -n $history_keys ]] && header+=$'\n'"ctrl-o: resume | ctrl-f: search past conversations"
        if [[ $(head -n1 <<<"$entries") != %* ]]; then
            header="No agent sessions running"$'\n'"$header"
        fi

        output=$(fzf <<<"$entries" \
            --delimiter=$'\t' --with-nth=2.. --layout=reverse \
            --prompt="Agent> " --header="$header" \
            --expect="ctrl-r,ctrl-n,ctrl-w,ctrl-s$history_keys" \
            --with-shell='bash -c' \
            --preview="$self_quoted --preview {1}" \
            --preview-window='right,40%,follow' \
            --listen \
            --bind="start:execute-silent:$self_quoted --refresh-preview >/dev/null 2>&1 &") && status=0 || status=$?
        # Esc / ctrl-c
        [[ $status -eq 130 ]] && exit 0

        key=$(sed -n 1p <<<"$output")
        selection=$(sed -n 2p <<<"$output")
        id=${selection%%$'\t'*}

        case "$key" in
        ctrl-n) id=$ACTION_NEW_PROJECT ;;
        ctrl-w) id=$ACTION_NEW_WORKTREE ;;
        ctrl-s) id=$ACTION_STUDY ;;
        ctrl-o) id=$ACTION_RESUME ;;
        ctrl-f) id=$ACTION_HISTORY ;;
        ctrl-r)
            [[ $id == %* ]] && rename_session "$id"
            continue
            ;;
        esac

        case "$id" in
        %*) switch_to_pane "$id" && exit 0 ;;
        "$ACTION_NEW_PROJECT") new_project_session && exit 0 ;;
        "$ACTION_NEW_WORKTREE") new_worktree_session && exit 0 ;;
        "$ACTION_STUDY") study_session && exit 0 ;;
        "$ACTION_RESUME") resume_session && exit 0 ;;
        "$ACTION_HISTORY") history_session && exit 0 ;;
        *) exit 0 ;;
        esac
    done
}

case "${1-}" in
--preview)
    preview "${2-}"
    exit 0
    ;;
--refresh-preview)
    refresh_preview_loop
    exit 0
    ;;
--preview-conversation)
    preview_saved_session "${2-}" "${3-}"
    exit 0
    ;;
--conversation-entries)
    conversation_entries
    exit 0
    ;;
--delete-conversation)
    delete_conversation "${2-}" "${3-}"
    exit 0
    ;;
--toggle-missing)
    toggle_missing_sessions
    exit 0
    ;;
esac

workspace_dir=$(normalize_dir "$1")
worktree_abilitate=$2
template_dir=$(normalize_dir "$3")

main "$@"
