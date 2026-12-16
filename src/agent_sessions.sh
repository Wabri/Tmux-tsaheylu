#!/usr/bin/env bash

source "$(dirname "$0")/helpers.sh"
# Reuse the worktree creation logic (add_action/add_new_worktree). It must be
# sourced before main is defined below, so that its "do something else?"
# prompts come back to this menu.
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
# when the agent has a flag for it.
launch_command() {
    local agent=$1
    local name=$2
    local command flag
    command=$(agent_cmd "$agent")
    flag=$(agent_name_flag "$agent")
    if [[ -n $name && -n $flag ]]; then
        command="$command $flag $(shell_quote "$name")"
    fi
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
    if has_agent claude; then
        printf '%s\t%s\n' "$ACTION_RESUME" "+ Resume a Claude conversation in a project (ctrl-o)"
        printf '%s\t%s\n' "$ACTION_HISTORY" "+ Search all past Claude conversations (ctrl-f)"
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
        echo "Select a workspace project (and one of its worktrees, if it has"
        echo "more than one) and start a new window there running:"
        echo "$(agent_cmd claude) --resume"
        echo
        echo "Claude then shows its own picker with the conversations of that"
        echo "directory."
        ;;
    "$ACTION_HISTORY")
        echo "Search every Claude Code conversation saved on this machine and"
        echo "resume the selected one in its original directory, inside the"
        echo "tmux session of its project (or jump to it if it is running)."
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

    local new_label
    read -rep "New name for '${label:-$topic}' (empty to cancel)> " -i "${label:-$topic}" new_label
    [[ -z $new_label ]] && return 0

    tmux set-option -p -t "$pane_id" @agent_label "$new_label"
    tmux rename-window -t "$pane_id" \
        "$(labelled_window_name "$(tmux display-message -p -t "$pane_id" '#{window_name}')" "$new_label")"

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

# Agent to start: the only configured one, or picked with fzf.
select_agent() {
    local ids=() id
    while IFS= read -r id; do
        ids+=("$id")
    done < <(agent_ids)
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
# with an optional session name: passed to the agent when it has a name flag,
# and used for the window name and the pane option @agent_label.
start_agent() {
    local session_name=$1
    local session_root=$2
    local path=$3
    local window_name=$4
    local agent=$5
    local name=$6
    local pane_id
    [[ -n $name ]] && window_name=$(labelled_window_name "$window_name" "$name")
    pane_id=$(tmux_open_session_with_command "$session_name" "$session_root" "$path" \
        "$window_name" "$(launch_command "$agent" "$name")") || return 1
    tmux set-option -p -t "$pane_id" @agent_name "$agent"
    [[ -n $name ]] && tmux set-option -p -t "$pane_id" @agent_label "$name"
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
        worktree_window_session=$session_name
        worktree_window_command=$(launch_command "$agent" "$name")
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
# Claude Code only: resume, and search of the saved conversations
# ---------------------------------------------------------------------------

# Open a window in a project (or one of its worktrees) running
# "claude --resume": Claude Code then shows its own picker with the
# conversations started in that directory.
resume_session() {
    local selected_project path session_name
    selected_project=$(select_project "$workspace_dir")
    [ -z "$selected_project" ] && return 1
    path=$(project_path "$workspace_dir" "$selected_project")
    session_name=$(project_session_name "$selected_project")

    # Conversations are stored per directory: ask which worktree when the
    # project has more than one.
    if git -C "$path" rev-parse --git-dir >/dev/null 2>&1 &&
        (($(git -C "$path" worktree list --porcelain | grep -c '^worktree ') > 1)); then
        path=$(select_worktree "$path" "Resume Claude in a worktree of $selected_project") || return 1
    fi

    local pane_id
    pane_id=$(tmux_open_session_with_command "$session_name" \
        "$(project_path "$workspace_dir" "$selected_project")" "$path" \
        "$(worktree_window_name "$path" claude)" "$(agent_cmd claude) --resume") || return 1
    tmux set-option -p -t "$pane_id" @agent_name claude
    switch_to_pane "$pane_id"
}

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

# Running Claude panes into the CLAUDE_PANE_* arrays: id, directory, title
# without its status glyph, @agent_label and @agent_session_id (set when
# this script resumes a conversation).
load_claude_panes() {
    CLAUDE_PANE_IDS=()
    CLAUDE_PANE_PATHS=()
    CLAUDE_PANE_TOPICS=()
    CLAUDE_PANE_LABELS=()
    CLAUDE_PANE_SESSION_IDS=()
    local id agent location title label path session_id glyph topic
    while IFS="$SEP" read -r id agent location title label path session_id; do
        [[ $agent == "claude" ]] || continue
        IFS="$SEP" read -r glyph topic <<<"$(split_title "$title")"
        CLAUDE_PANE_IDS+=("$id")
        CLAUDE_PANE_PATHS+=("$path")
        CLAUDE_PANE_TOPICS+=("$topic")
        CLAUDE_PANE_LABELS+=("$label")
        CLAUDE_PANE_SESSION_IDS+=("$session_id")
    done < <(list_agent_panes)
}

# Fill CONV_LINES with the list_conversations records plus a sixth field,
# the pane running the conversation, if any, and the CLAUDE_PANE_* arrays.
# tmux does not know which conversation a pane runs:
# - a pane resumed by this script carries the session id and is matched on
#   it, but only while that transcript is the most recently written one of
#   its directory: after /clear or /resume inside that Claude another
#   transcript becomes the newest and the pinned id is ignored;
# - other panes are matched on directory and title, and only to the most
#   recent such conversation (the one being written to), so older
#   conversations with the same title are not taken for running ones.
load_conversations() {
    load_claude_panes
    CONV_LINES=()
    local lines=() line file cwd stamp branch title id pane i dir
    local -A newest=() cwd_of=() claimed=()
    while IFS= read -r line; do
        lines+=("$line")
        IFS="$SEP" read -r file cwd _ <<<"$line"
        id=${file##*/}
        id=${id%.jsonl}
        cwd_of[$id]=$cwd
        # Records are sorted newest first.
        [[ -n ${newest[$cwd]-} ]] || newest[$cwd]=$id
    done < <(list_conversations)

    for i in "${!CLAUDE_PANE_IDS[@]}"; do
        id=${CLAUDE_PANE_SESSION_IDS[i]}
        [[ -z $id ]] && continue
        dir=${cwd_of[$id]-}
        if [[ -z $dir || ${newest[$dir]-} != "$id" ]]; then
            CLAUDE_PANE_SESSION_IDS[i]=""
        fi
    done

    for line in "${lines[@]}"; do
        IFS="$SEP" read -r file cwd stamp branch title <<<"$line"
        id=${file##*/}
        id=${id%.jsonl}
        pane=""
        for i in "${!CLAUDE_PANE_IDS[@]}"; do
            if [[ ${CLAUDE_PANE_SESSION_IDS[i]} == "$id" ]]; then
                pane=${CLAUDE_PANE_IDS[i]}
                break
            fi
        done
        if [[ -z $pane ]]; then
            for i in "${!CLAUDE_PANE_IDS[@]}"; do
                [[ -n ${CLAUDE_PANE_SESSION_IDS[i]} || -n ${claimed[${CLAUDE_PANE_IDS[i]}]-} ]] && continue
                if [[ ${CLAUDE_PANE_PATHS[i]} == "$cwd" &&
                    (${CLAUDE_PANE_TOPICS[i]} == "$title" || ${CLAUDE_PANE_LABELS[i]} == "$title") ]]; then
                    pane=${CLAUDE_PANE_IDS[i]}
                    break
                fi
            done
        fi
        [[ -n $pane ]] && claimed[$pane]=1
        CONV_LINES+=("$line$SEP$pane")
    done
}

conversation_records() {
    load_conversations
    ((${#CONV_LINES[@]} > 0)) && printf '%s\n' "${CONV_LINES[@]}"
    return 0
}

# The conversation_records record of one conversation file.
conversation_record() {
    local file=$1
    conversation_records | awk -F "$SEP" -v f="$file" '$1 == f { print; exit }'
}

# "file<TAB>cwd<TAB>display" for each saved conversation.
conversation_entries() {
    local line file cwd stamp branch title pane marker when
    local records=() titles=()
    while IFS= read -r line; do
        IFS="$SEP" read -r file cwd stamp branch title pane <<<"$line"
        ((${#title} > 60)) && title="${title:0:57}..."
        records+=("$line")
        titles+=("$title")
    done < <(conversation_records)

    local title_width=0
    for title in "${titles[@]}"; do
        ((${#title} > title_width)) && title_width=${#title}
    done

    local i padded
    for i in "${!records[@]}"; do
        IFS="$SEP" read -r file cwd stamp branch title pane <<<"${records[$i]}"
        marker=" "
        [[ -n $pane ]] && marker="●"
        when=${stamp:0:16}
        # Padded in place: a subshell per conversation is slow with many.
        printf -v padded '%s%*s' "${titles[$i]}" $((title_width - ${#titles[$i]})) ''
        printf '%s\t%s\t%s %s  %s  %s%s\n' "$file" "$cwd" "$marker" "${when/T/ }" \
            "$padded" "${cwd/#"$HOME"/\~}" "${branch:+  [$branch]}"
    done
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

# Resume a saved conversation in its directory, inside the tmux session it
# belongs to; jump to it instead when it is already running.
resume_conversation() {
    local file=$1
    local id cwd pane_id
    id=$(basename "$file" .jsonl)
    IFS="$SEP" read -r _ cwd _ _ _ pane_id <<<"$(conversation_record "$file")"
    if [[ -n $pane_id ]]; then
        switch_to_pane "$pane_id"
        return
    fi
    if [ ! -d "$cwd" ]; then
        echo "The directory of this conversation does not exist anymore:"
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

    # Name the window after the worktree also when the conversation was
    # started in a subdirectory of it.
    local repo_root
    repo_root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || repo_root=$cwd

    # Record the conversation in the pane so it is recognised exactly while
    # running; the option is cleared when Claude exits, so that a later
    # Claude started in the same pane is not taken for this conversation.
    pane_id=$(tmux_open_session_with_command "$session_name" "$session_root" "$cwd" \
        "$(worktree_window_name "$repo_root" claude)" \
        "$(agent_cmd claude) --resume $id; tmux set-option -p -u @agent_session_id") || return 1
    tmux set-option -p -t "$pane_id" @agent_name claude
    tmux set-option -p -t "$pane_id" @agent_session_id "$id"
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

# Delete a saved conversation: its transcript plus the data Claude Code keeps
# under the same session id (subagent transcripts and tool results, file
# history used to rewind edits, session environment). Asks for confirmation
# and refuses running conversations. Claude Code has no command for this.
delete_conversation() {
    local file=$1
    local projects_dir id
    # fzf's execute leaves the previous output on the terminal.
    printf '\033[H\033[2J'
    projects_dir=$(claude_projects_dir)
    id=$(basename "$file" .jsonl)
    # Only act on a conversation file of the projects directory, named after
    # a session id, so the paths built below cannot point anywhere else.
    if [[ $(dirname "$(dirname "$file")") != "$projects_dir" || ! $id =~ ^[0-9a-fA-F-]+$ || ! -f $file ]]; then
        echo "Not a Claude conversation: $file"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi

    local line cwd="" stamp title pane i live="" sessions session session_pane
    load_conversations
    for line in "${CONV_LINES[@]}"; do
        [[ ${line%%"$SEP"*} == "$file" ]] || continue
        IFS="$SEP" read -r _ cwd stamp _ title pane <<<"$line"
        break
    done
    # Refuse files list_conversations could not read (no cwd yet, or gone
    # since fzf listed them): nothing can be said about them.
    if [[ -z $cwd ]]; then
        echo "Cannot read this conversation (no working directory recorded yet): $file"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi
    # Live: matched to a running pane, or run by a Claude process, anywhere,
    # that reports this session id. A Claude pane with no such process (or
    # all of them, without that information) may run any conversation of
    # its directory it is not known to run another one (its title may not
    # match yet), so those conversations are refused too.
    [[ -n $pane ]] && live=1
    local -A covered=()
    if sessions=$(running_claude_sessions); then
        while IFS="$SEP" read -r session session_pane; do
            [[ $session == "$id" ]] && live=1
            [[ -n $session_pane ]] && covered[$session_pane]=1
        done <<<"$sessions"
    fi
    for i in "${!CLAUDE_PANE_IDS[@]}"; do
        [[ ${CLAUDE_PANE_PATHS[i]} == "$cwd" && -z ${CLAUDE_PANE_SESSION_IDS[i]} &&
            -z ${covered[${CLAUDE_PANE_IDS[i]}]-} ]] && live=1
    done
    if [[ -n $live ]]; then
        echo "\"$title\" may be live: a Claude session is running in ${cwd/#"$HOME"/\~}."
        echo "Live conversations cannot be deleted: close that session first."
        read -rsn1 -p "Press any key to continue"
        return 1
    fi

    echo "Title:     $title"
    echo "Directory: ${cwd/#"$HOME"/\~}"
    stamp=${stamp:0:16}
    echo "Last used: ${stamp/T/ }"
    echo
    local answer
    read -rp "Delete this conversation? It cannot be resumed afterwards [y/N] " answer
    [[ $answer == "y" ]] || return 0

    local config_dir=${projects_dir%/projects}
    rm -rf -- "$file" "${file%.jsonl}" "$config_dir/file-history/$id" "$config_dir/session-env/$id"
}

history_session() {
    local self_quoted entries selection
    self_quoted=$(printf '%q' "$self")
    entries=$(conversation_entries)
    if [[ -z $entries ]]; then
        echo "No saved Claude conversations found in $(claude_projects_dir)"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi
    selection=$(fzf <<<"$entries" \
        --delimiter=$'\t' --with-nth=3.. --layout=reverse \
        --prompt="Conversation> " \
        --header="enter: resume in its directory and session (● = running, jump to it)"$'\n'"ctrl-d: delete | esc: back" \
        --with-shell='bash -c' \
        --bind="ctrl-d:execute($self_quoted --delete-conversation {1})+reload($self_quoted --conversation-entries)" \
        --preview="$self_quoted --preview-conversation {1}" \
        --preview-window='right,50%,follow,wrap') || return 1

    resume_conversation "${selection%%$'\t'*}"
}

# ---------------------------------------------------------------------------

main() {
    local self_quoted claude_keys=""
    self_quoted=$(printf '%q' "$self")
    has_agent claude && claude_keys=",ctrl-o,ctrl-f"
    while true; do
        local entries header output status key selection id
        entries=$(list_entries)
        header="enter/double-click: switch | ctrl-r: rename"$'\n'"ctrl-n: new in project | ctrl-w: new in worktree | ctrl-s: study"
        [[ -n $claude_keys ]] && header+=$'\n'"ctrl-o: resume Claude | ctrl-f: search past Claude conversations"
        if [[ $(head -n1 <<<"$entries") != %* ]]; then
            header="No agent sessions running"$'\n'"$header"
        fi

        output=$(fzf <<<"$entries" \
            --delimiter=$'\t' --with-nth=2.. --layout=reverse \
            --prompt="Agent> " --header="$header" \
            --expect="ctrl-r,ctrl-n,ctrl-w,ctrl-s$claude_keys" \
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
    preview_conversation "${2-}"
    exit 0
    ;;
--conversation-entries)
    conversation_entries
    exit 0
    ;;
--delete-conversation)
    delete_conversation "${2-}"
    exit 0
    ;;
esac

workspace_dir=$(normalize_dir "$1")
worktree_abilitate=$2
template_dir=$(normalize_dir "$3")

main "$@"
