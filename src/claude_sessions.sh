#!/usr/bin/env bash

source "$(dirname "$0")/helpers.sh"
# Reuse the worktree creation logic (add_action/add_new_worktree). It must be
# sourced before main is defined below, so that its "do something else?"
# prompts come back to this menu.
source "$(dirname "$0")/gitworktree_management.sh"

if [[ "${1-}" =~ ^-*h(elp)?$ ]]; then
    echo 'Usage: ./claude_sessions.sh workspace_dir worktree_abilitate template_dir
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
IDLE_GLYPH="✳"
# Field separator for tmux formats: unlike a tab it is not IFS whitespace,
# so empty fields (e.g. no @claude_label) are preserved by read.
SEP=$'\x1f'

# Split a Claude pane title ("✳ Topic") into its status glyph and topic.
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

pad() {
    local text=$1
    local width=$2
    printf '%s%*s' "$text" $((width - ${#text})) ''
}

# One line per Claude pane: "pane_id<TAB>display", followed by the actions.
list_entries() {
    local panes=() line
    while IFS= read -r line; do
        [[ -n $line ]] && panes+=("$line")
    done < <(tmux list-panes -a -f '#{==:#{pane_current_command},claude}' \
        -F "#{pane_id}$SEP#{session_name}:#{window_index}$SEP#{pane_title}$SEP#{@claude_label}$SEP#{pane_current_path}" 2>/dev/null)

    local ids=() locations=() names=() paths=()
    local id location title label path glyph topic
    local location_width=0 name_width=0
    for line in "${panes[@]}"; do
        IFS="$SEP" read -r id location title label path <<<"$line"
        IFS="$SEP" read -r glyph topic <<<"$(split_title "$title")"
        [[ -n $label ]] && topic=$label
        ids+=("$id")
        locations+=("$location")
        names+=("${glyph:- } $topic")
        paths+=("${path/#"$HOME"/\~}")
        ((${#location} > location_width)) && location_width=${#location}
        ((${#topic} + 2 > name_width)) && name_width=$((${#topic} + 2))
    done

    local i
    for i in "${!ids[@]}"; do
        printf '%s\t%s  %s  %s\n' "${ids[$i]}" \
            "$(pad "${locations[$i]}" "$location_width")" \
            "$(pad "${names[$i]}" "$name_width")" \
            "${paths[$i]}"
    done
    printf '%s\t%s\n' "$ACTION_NEW_PROJECT" "+ New Claude session in a workspace project (ctrl-n)"
    printf '%s\t%s\n' "$ACTION_NEW_WORKTREE" "+ New Claude session in a git worktree (ctrl-w)"
    printf '%s\t%s\n' "$ACTION_RESUME" "+ Resume a Claude conversation in a project (ctrl-o)"
    printf '%s\t%s\n' "$ACTION_STUDY" "+ New Claude session on a whole workspace or group (ctrl-s)"
    printf '%s\t%s\n' "$ACTION_HISTORY" "+ Search all past Claude conversations (ctrl-f)"
}

preview() {
    local id=$1
    case "$id" in
    "$ACTION_NEW_PROJECT")
        echo "Select a workspace project, open (or create) its tmux session"
        echo "and start a new window there running: $(claude_command)"
        ;;
    "$ACTION_NEW_WORKTREE")
        echo "Select a workspace project, then one of its git worktrees"
        echo "(or create a new one) and start a new window there running:"
        claude_command
        ;;
    "$ACTION_RESUME")
        echo "Select a workspace project (and one of its worktrees, if it has"
        echo "more than one) and start a new window there running:"
        echo "$(claude_command) --resume"
        echo
        echo "Claude then shows its own picker with the conversations of that"
        echo "directory."
        ;;
    "$ACTION_STUDY")
        echo "Select a workspace (e.g. Github-Org) or a group (e.g. Github-Org/team)"
        echo "and start a new window there running: $(claude_command)"
        echo
        echo "Claude can then read and search every project under that tree,"
        echo "useful to study a ticket that spans several projects."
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

claude_command() {
    get_tmux_option "@claude_command" "claude"
}

# True when the installed Claude Code provides the /rename slash command.
claude_supports_rename() {
    local bin
    bin=$(command -v "$(claude_command | awk '{print $1}')") || return 1
    bin=$(readlink -f "$bin" 2>/dev/null || echo "$bin")
    LC_ALL=C grep -aqF 'Usage: /rename' "$bin" 2>/dev/null
}

switch_to_pane() {
    local pane_id=$1
    tmux switch-client -t "$pane_id"
    tmux select-window -t "$pane_id"
    tmux select-pane -t "$pane_id"
}

rename_session() {
    local pane_id=$1
    local title label glyph topic
    title=$(tmux display-message -p -t "$pane_id" '#{pane_title}')
    label=$(tmux display-message -p -t "$pane_id" '#{@claude_label}')
    IFS="$SEP" read -r glyph topic <<<"$(split_title "$title")"

    local new_label
    read -rep "New name for '${label:-$topic}' (empty to cancel)> " -i "${label:-$topic}" new_label
    [[ -z $new_label ]] && return 0

    tmux set-option -p -t "$pane_id" @claude_label "$new_label"

    local window_name
    window_name=$(tmux display-message -p -t "$pane_id" '#{window_name}')
    if [[ $window_name =~ ^(wt[0-9]+): ]]; then
        tmux rename-window -t "$pane_id" "${BASH_REMATCH[1]}:$new_label"
    else
        tmux rename-window -t "$pane_id" "$new_label"
    fi

    # Rename the conversation itself, only when Claude is idle at its prompt
    # so the command is not mixed with a running turn.
    if [[ $(get_tmux_option "@claude_rename_conversation" "true") == "true" ]] && claude_supports_rename; then
        if [[ $glyph == "$IDLE_GLYPH" ]]; then
            tmux send-keys -t "$pane_id" -l -- "/rename $new_label"
            tmux send-keys -t "$pane_id" Enter
        else
            echo "Claude is busy: conversation not renamed (pane and window renamed)."
            read -rsn1 -p "Press any key to continue"
        fi
    fi
}

new_project_session() {
    local selected_project path session_name pane_id
    selected_project=$(select_project "$workspace_dir")
    [ -z "$selected_project" ] && return 1
    path=$(project_path "$workspace_dir" "$selected_project")
    session_name=$(project_session_name "$selected_project")

    pane_id=$(tmux_open_session_with_command "$session_name" "$path" "$path" \
        "$(worktree_window_name "$path" claude)" "$(claude_command)") || return 1
    switch_to_pane "$pane_id"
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
    local selected_project repo_path session_name
    selected_project=$(select_project "$workspace_dir")
    [ -z "$selected_project" ] && return 1
    repo_path=$(project_path "$workspace_dir" "$selected_project")
    session_name=$(project_session_name "$selected_project")

    if ! git -C "$repo_path" rev-parse --git-dir >/dev/null 2>&1; then
        echo "$selected_project is not a git repository"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi

    local worktree_path
    worktree_path=$(select_worktree "$repo_path" \
        "Start Claude in a worktree of $selected_project" true) || return 1

    if [[ $worktree_path == "$ACTION_CREATE_WORKTREE" ]]; then
        tmux_open_session "$session_name" "$repo_path"
        cd "$repo_path" || return 1
        worktree_window_session=$session_name
        worktree_window_command=$(claude_command)
        add_action
        return
    fi

    local pane_id
    pane_id=$(tmux_open_session_with_command "$session_name" "$repo_path" "$worktree_path" \
        "$(worktree_window_name "$worktree_path" "$(basename "$worktree_path")")" \
        "$(claude_command)") || return 1
    switch_to_pane "$pane_id"
}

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
        "$(worktree_window_name "$path" claude)" "$(claude_command) --resume") || return 1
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

# Running Claude panes, read with a single tmux call into the CLAUDE_PANE_*
# arrays: id, directory, title without its status glyph, @claude_label and
# @claude_session_id (set when this script resumes a conversation).
load_claude_panes() {
    CLAUDE_PANE_IDS=()
    CLAUDE_PANE_PATHS=()
    CLAUDE_PANE_TOPICS=()
    CLAUDE_PANE_LABELS=()
    CLAUDE_PANE_SESSION_IDS=()
    local id path title label session_id glyph topic
    while IFS="$SEP" read -r id path title label session_id; do
        [[ -z $id ]] && continue
        IFS="$SEP" read -r glyph topic <<<"$(split_title "$title")"
        CLAUDE_PANE_IDS+=("$id")
        CLAUDE_PANE_PATHS+=("$path")
        CLAUDE_PANE_TOPICS+=("$topic")
        CLAUDE_PANE_LABELS+=("$label")
        CLAUDE_PANE_SESSION_IDS+=("$session_id")
    done < <(tmux list-panes -a -f '#{==:#{pane_current_command},claude}' \
        -F "#{pane_id}$SEP#{pane_current_path}$SEP#{pane_title}$SEP#{@claude_label}$SEP#{@claude_session_id}" 2>/dev/null)
}

# The list_conversations records with a sixth field: the pane running the
# conversation, if any. tmux does not know which conversation a pane runs:
# - a pane resumed by this script carries the session id and is matched on it;
# - other panes are matched on directory and title, and only to the most
#   recent such conversation (the one being written to), so older
#   conversations with the same title are not taken for running ones.
conversation_records() {
    load_claude_panes
    local -A claimed=()
    local line file cwd stamp branch title id pane i
    while IFS= read -r line; do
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
        printf '%s%s%s\n' "$line" "$SEP" "$pane"
    done < <(list_conversations)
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
        ((${#title} > 100)) && title="${title:0:100}..."
        records+=("$line")
        titles+=("$title")
    done < <(conversation_records)

    local title_width=0
    for title in "${titles[@]}"; do
        ((${#title} > title_width)) && title_width=${#title}
    done
    ((title_width > 60)) && title_width=60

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
        "$(claude_command) --resume $id; tmux set-option -p -u @claude_session_id") || return 1
    tmux set-option -p -t "$pane_id" @claude_session_id "$id"
    switch_to_pane "$pane_id"
}

# Delete a saved conversation: its transcript plus the data Claude Code keeps
# under the same session id (subagent transcripts and tool results, file
# history used to rewind edits, session environment). Asks for confirmation
# and refuses running conversations. Claude Code has no command for this.
delete_conversation() {
    local file=$1
    local projects_dir id
    projects_dir=$(claude_projects_dir)
    id=$(basename "$file" .jsonl)
    # Only act on a conversation file of the projects directory, named after
    # a session id, so the paths built below cannot point anywhere else.
    if [[ $(dirname "$(dirname "$file")") != "$projects_dir" || ! $id =~ ^[0-9a-fA-F-]+$ || ! -f $file ]]; then
        echo "Not a Claude conversation: $file"
        read -rsn1 -p "Press any key to continue"
        return 1
    fi

    local cwd stamp title pane
    IFS="$SEP" read -r _ cwd stamp _ title pane <<<"$(conversation_record "$file")"
    if [[ -n $pane ]]; then
        echo "\"$title\" is running: close it before deleting it."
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

# Start Claude at the workspace or group level, to work across all the
# projects below it.
study_session() {
    local selected path session_name
    selected=$(select_workspace_or_group "$workspace_dir")
    [ -z "$selected" ] && return 1
    path="$workspace_dir/$selected"
    session_name=$(project_session_name "$selected")

    local pane_id
    pane_id=$(tmux_open_session_with_command "$session_name" "$path" "$path" claude "$(claude_command)") || return 1
    switch_to_pane "$pane_id"
}

main() {
    local self_quoted
    self_quoted=$(printf '%q' "$self")
    while true; do
        local entries header output status key selection id
        entries=$(list_entries)
        header="enter/double-click: switch | ctrl-r: rename | ctrl-o: resume"$'\n'"ctrl-n: new in project | ctrl-w: new in worktree | ctrl-s: study"$'\n'"ctrl-f: search all past conversations"
        if [[ $(head -n1 <<<"$entries") != %* ]]; then
            header="No Claude sessions running"$'\n'"$header"
        fi

        output=$(fzf <<<"$entries" \
            --delimiter=$'\t' --with-nth=2.. --layout=reverse \
            --prompt="Claude> " --header="$header" \
            --expect=ctrl-r,ctrl-n,ctrl-w,ctrl-o,ctrl-s,ctrl-f \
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
        ctrl-o) id=$ACTION_RESUME ;;
        ctrl-s) id=$ACTION_STUDY ;;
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
        "$ACTION_RESUME") resume_session && exit 0 ;;
        "$ACTION_STUDY") study_session && exit 0 ;;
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
