<h1 align="center">Tmux Tsaheylu</h1>

<p align="center">
<a href="https://github.com/wabri/tmux-tsaheylu/stargazers"><img src="https://img.shields.io/github/stars/wabri/tmux-tsaheylu?color=c678dd&logoColor=e06c75&style=for-the-badge"></a>
<a href="https://github.com/wabri/tmux-tsaheylu/issues"><img src="https://img.shields.io/github/issues/wabri/tmux-tsaheylu?color=%23d19a66&style=for-the-badge"></a>
<a href="https://github.com/wabri/tmux-tsaheylu/blob/main/LICENSE.md"><img src="https://img.shields.io/github/license/wabri/tmux-tsaheylu?style=for-the-badge"></a>
</p>

<p align="center">
You can find the explanation of the name in the foot of this readme => <a href="https://github.com/Wabri/Tmux-tsaheylu/tree/main#page_with_curl-the-name">here</a>
</p>

## :sparkles: Features

Every menu opens in a popup with the list on the left and a preview of the selected entry on the right; the keys are shown in its header. Type to fuzzy search, `esc` to close.

### :rocket: Projects

- `prefix`–`W` => open the projects menu

Each project of the workspaces bucket (`workspace/group/project`) is listed with:

- `●` when its tmux session is already open
- the branch checked out and, for worktree projects, how many worktrees it has

The preview shows its `git status`, last commits and worktrees.

| Key | Action |
| --- | --- |
| `enter` | open the project: switch to its session, creating it if needed |
| `ctrl-n` (or `+ New project`) | create a project: type its name, pick the workspace/group |
| `ctrl-g` (or `+ Clone a git repository`) | clone a project: paste the url, pick the workspace/group |

The session of a project is named `workspace/group/project` and starts in the project directory (in its `wt1` worktree when [worktrees](#rocket-worktrees) are enabled).

When picking the workspace/group of a new or cloned project, type a name that does not exist yet (e.g. `Github-Org/new-team`) and press `ctrl-y` (or `enter` when nothing matches) to create it. A new project has git initialized without any remote; both new and cloned projects get the `default` [template](#rocket-templates). If the clone fails nothing is left behind.

`prefix`–`G` runs the clone action directly, without the list.

***Note: after the issue [#41](https://github.com/Wabri/Tmux-tsaheylu/issues/41) all the path containing : will be threated as a non worktree project***

### :rocket: Worktrees

- `prefix`–`g` => open the worktrees menu of the repository of the current pane

Each worktree is listed with its directory (`wtN`) and branch, `●` when a window of the session is in it, `*` when it has uncommitted changes and `(current)` for the one of the current pane. The preview shows its `git status` and last commits.

| Key | Action |
| --- | --- |
| `enter` | go to the worktree: its window, or a new one named `wtN:branch` |
| `ctrl-a` (or `+ Add a worktree`) | add a worktree: pick a branch, local or remote (the preview shows its log), or type the name of a new one and press `ctrl-y` (or `enter` when nothing matches) to create it from the current branch |
| `ctrl-d` | remove the worktree, then close the panes still in it and optionally delete its branch |

A new worktree goes in the first free `wtN` directory next to the current one, gets the templates of the current worktree and opens in a new window. The branch list only shows branches without a worktree, so adding always creates a new one (`wt1`, usually on the default branch, is never reused); typing the exact name of a branch that already has a worktree and pressing `ctrl-y` goes there instead.

Removing asks for confirmation, and again before forcing the removal of a worktree with uncommitted changes (they are lost) or deleting a branch that is not fully merged. The current worktree and the main one cannot be removed.

### :rocket: Templates

A template is a directory with files that are needed to be apply.

- `prefix`–`T` => open the templates menu for the directory of the current pane

Templates already applied there are marked with `●`; the preview shows the files of the selected template and the file each one is appended to. `enter` applies it: every file is appended to the file with the same name in the current directory (created if missing), below the extended example:

![template.gif](resources/template2.gif)

By default the directory where the template must be is `~/Templates/Tmux-Tsaheylu`, for example in my case I have those:

```
.
└── Tmux-Tsaheylu
    ├── Bash
    ├── default
    ├── GitCredentials
    ├── Golang
    └── Python3
```

When a template is added the file `.template.tsaheylu` is update with the name of the template in order to keep track of every template used in the project.

NB: When a new [worktree](#rocket-worktrees) is created all the template found in the worktree will be apply to the new one.

NB2: Whenever a new project is [created or cloned](#rocket-projects) the default template is apply.

### :rocket: Manage AI agent sessions

Find, jump to, rename and start sessions of AI coding CLIs ([Claude Code](https://docs.claude.com/en/docs/claude-code), Gemini CLI, OpenCode, …) running in any tmux session.

NB: the plugin only launches the CLIs and tracks their panes: installing them, logging in and subscriptions are handled by each CLI.

#### Agents

The agents are configured with tmux options, by default only `claude`:

```tmux
set -g @agents 'claude gemini opencode'
set -g @agent_gemini_cmd 'gemini'
set -g @agent_opencode_cmd 'opencode'
```

For each agent id listed in `@agents`:

| Option | Default | Description |
|---|---|---|
| `@agent_<id>_cmd` | the id | Command started in new windows |
| `@agent_<id>_match` | the program is `<id>` (also run by `node`, `bun`, `deno` or `python`) | Extended regex matched against the command line of the pane's foreground process |
| `@agent_<id>_name_flag` | `-n` for `claude`, none otherwise | Flag that sets the session name at launch |
| `@agent_<id>_rename_cmd` | `/rename` for `claude`, none otherwise | Text sent to the agent, followed by the new name, to rename its session natively |
| `@agent_<id>_prompt_marker` | `❯` for `claude`, none otherwise | Start of the agent's input line: the native rename is sent only when the input is empty |
| `@agent_<id>_icon` | the id | Short marker shown in the list |
| `@agent_<id>_history` | `claude` for `claude`, `opencode` for `opencode`, none otherwise | Backend of the saved sessions (`claude` or `opencode`), used to [resume](#resume-a-session-in-a-project), [search, delete](#search-all-past-conversations) and natively rename them; `''` disables those features for the agent |

Set an option to `''` to disable a default (e.g. `set -g @agent_claude_rename_cmd ''`).

A pane is an agent session when the command line of its foreground process matches an agent's `match` regex (the first one wins), so CLIs running as `node` (e.g. `node /usr/local/bin/gemini`) are detected too, while a program that only has the id in its arguments (e.g. `less notes/claude`) is not. The regex is a POSIX extended regex, matched with `awk`: `\b` and similar shortcuts are not supported, use `( |$)` instead. The agent is recorded in the pane option `@agent_name`.

#### Search and switch

Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Type to fuzzy search across session:window, agent, title (or custom name) and path: e.g. type `gemini` to list only the Gemini sessions
- The preview on the right follows the selected pane live
- `enter` or double-click => switch to that pane

When no agent session is running the popup shows only the new session entries.

#### Rename

Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Move on a session and press `ctrl-r`
- Type the new name

The name is stored in the pane option `@agent_label` and shown in the list instead of the title.
The window is renamed too, keeping the worktree prefix for worktree windows (`wt2:feature` => `wt2:<name>`).
When the agent has a `rename_cmd` (Claude Code: `/rename`), is not busy and has nothing typed in its input line, its session is renamed as well.
OpenCode sessions are renamed through OpenCode's API instead, at any time, when the session of the pane is known (see [running sessions](#search-all-past-conversations)).

#### New session in a project

Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-n` (or select `+ New agent session in a workspace project`)
- Select the agent (skipped when only one is configured)
- Select a project in the workspaces
- Type a session name, or leave it empty

The project session is opened (or created) with the same rules used for [open a project](#rocket-projects) and the agent is started there: in the first window when the session is new, otherwise in a new window.
The session name is passed to the agent with its `name_flag` (e.g. `claude -n '<name>'`) and used for the window name and `@agent_label`.
OpenCode has no such flag: the session is created with that name through its API and started with `opencode -s <id>` (also without a name, so that the pane is known to run that session).

#### New session in a worktree

Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-w` (or select `+ New agent session in a git worktree`)
- Select the agent (skipped when only one is configured)
- Select a project in the workspaces
- Select one of its worktrees, or `+ Create a new worktree` to create one as with `ctrl-a` in the [worktrees menu](#rocket-worktrees): the agent then works in that worktree, on its branch
- Type a session name, or leave it empty

The agent is started in the worktree, in a window named `wtN:<branch>` (`wtN:<name>` with a session name).

#### Study a whole workspace or group

Useful to study a ticket that spans several projects: the agent runs above the projects and can read and search all of them.

Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-s` (or select `+ New agent session on a whole workspace or group`)
- Select the agent (skipped when only one is configured)
- Select a workspace (e.g. `Github-Org`) or a group (e.g. `Github-Org/team`)
- Type a session name, or leave it empty

A session with the name of the workspace or group is opened (or created) and the agent is started in it.

NB: a group is often enough and keeps the agent faster and more focused than a whole workspace. Worktree projects contain the same code once per worktree (`wt1`, `wt2`, …), so you may want to tell the agent to look only at `wt1`.

#### Resume a session in a project

Available when an agent of `@agents` has saved sessions (see `@agent_<id>_history`). Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-o` (or select `+ Resume an agent session in a project`)
- Select the agent (skipped when only one has saved sessions)
- Select a project in the workspaces
- Claude Code: if the project has more than one worktree, select the worktree (Claude Code stores conversations per directory). Claude is started with `--resume` there and shows its own picker with the conversations of that directory.
- OpenCode: select one of the sessions of the project, in the same list as [search all past conversations](#search-all-past-conversations). OpenCode shares them across all the worktrees of a repository, and each one is resumed in the worktree it was started in.

#### Search all past conversations

Available when an agent of `@agents` has saved sessions. Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-f` (or select `+ Search all past agent conversations`)
- Type to fuzzy search across date, agent, title, directory and branch of every saved conversation, newest first (the preview shows its last messages). The agent column is shown when several agents have conversations: type e.g. `opencode` to list only those.
- Sessions whose recorded directory no longer exists (e.g. deleted worktrees) are hidden; press `ctrl-t` to show them, marked with `✗` (resuming one is refused with a message, but it can still be deleted). The toggle is remembered between popups in the `@agent_sessions_show_missing` tmux option (default `false`).
- `enter` => resume it
- `ctrl-d` => delete it (asks for confirmation; live conversations cannot be deleted, see below)

The conversation is resumed in its original directory (Claude Code: `claude --resume <id>`, OpenCode: `opencode -s <id>`), inside the session it belongs to: the project session for a project or worktree (window `wtN:<branch>`), the workspace or group session for a [study](#study-a-whole-workspace-or-group) conversation, otherwise a session named after the directory. Conversations marked with `●` are already running: `enter` jumps to them instead.

Running conversations: a pane started or resumed from the popup records its session id in the pane option `@agent_session_id` (cleared when the agent exits) and is matched on it, as long as that session is the most recently used one of its directory (for OpenCode: of its repository, since the TUI can switch to the sessions of any worktree). Other agent panes are matched on directory and title. A conversation is refused for deletion when it is matched to a pane, or when it may be live:

- Claude Code: a running Claude Code process reports it as its session, or a Claude pane runs in the conversation's directory without such a record (e.g. with older Claude Code versions).
- OpenCode: it is running a turn, or any OpenCode pane runs in the conversation's directory or in any worktree (or clone) of its repository, even one known to run another session: the TUI lists, and can switch to, the sessions of the whole repository. Clones count as the same repository when they have the same `origin` URL. When OpenCode cannot be asked, or the conversation's directory is gone, deleting is refused while any OpenCode pane runs.

Times are in UTC.

##### Claude Code

Conversations are read from `~/.claude/projects` (or `$CLAUDE_CONFIG_DIR/projects`): all the conversations saved on this machine are listed. The title is the `/rename` name, otherwise the one generated by Claude, otherwise the first prompt.

Deleting removes the conversation file and the data Claude Code keeps under the same session id (subagent transcripts and tool results, `file-history`, `session-env`): it cannot be resumed afterwards.

NB: this reads Claude Code's internal conversation files, which are not a documented interface, so a Claude Code update could break the list (resuming uses the documented `--resume` option).

##### OpenCode

Requires `jq`. Sessions are read from OpenCode's background service, through `opencode session` (preview, delete) and `opencode api` (list, create, rename): its database is never read directly. The program is the first word of `@agent_opencode_cmd`.

- The top-level sessions of all the projects are listed (subagent sessions are not), including the ones started outside the workspaces.
- All the worktrees (`wt1`, `wt2`, …) of a repository share one list of sessions: an OpenCode started in `wt1` can open a session of `wt2`, which then works in `wt2`.
- A new session is saved with its first message: until then, it is not listed. A session named at launch is saved right away, empty until its first message.
- Deleting runs `opencode session delete`, which also deletes the session's child sessions.

NB: `opencode api` is OpenCode's experimental HTTP API, so an OpenCode update could break the list, launch names or rename (resuming uses the documented `-s` option).

## :wrench: Configuration

The default configuration:

```bash
set -g @workspace_dir '~/Workspaces'                # Set the workspaces bucket
set -g @template_dir '~/Templates/Tmux-Tsaheylu'    # Set the templates bucket
set -g @worktree_abilitate 'true'                   # Abilitate or not the worktree (true|false)
set -g @bind_open_project 'W'                       # Change binding of the [projects menu](#rocket-projects)
set -g @bind_cloning_project 'G'                    # Change binding of the projects menu on its clone action
set -g @bind_worktree_management 'g'                # Change binding of the [worktrees menu](#rocket-worktrees)
set -g @bind_template_selection 'T'                 # Change binding of the [templates menu](#rocket-templates)
set -g @bind_agent_sessions 'a'                     # Change binding of [manage AI agent sessions](#rocket-manage-ai-agent-sessions)
set -g @agents 'claude'                             # Agents managed by the sessions popup (see [agents](#agents))
set -g @agent_sessions_show_missing 'false'         # Show sessions whose directory no longer exists in the search (ctrl-t toggles it)
```

## :package: Installation

### Via TPM (recommended)

The easiest way to install `tmux-tsaheylu` is via the [Tmux Plugin Manager](https://github.com/tmux-plugins/tpm).

1.  Add plugin to the list of TPM plugins in `.tmux.conf`:

    ```tmux
    set -g @plugin 'wabri/tmux-tsaheylu'
    ```

2.  Use `prefix`–`I` install `tmux-tsaheylu`. You should now be able to `tmux-tsaheylu` immediately.
3.  When you want to update `tmux-tsaheylu` use `prefix`–`U`.

### Manual Installation

1.  Clone the repository

    ```sh
    $ git clone https://github.com/wabri/tmux-tsaheylu ~/clone/path
    ```

2.  Add this line to the bottom of `.tmux.conf`

    ```tmux
    run-shell ~/clone/path/tsaheylu.tmux
    ```

3.  Reload the `tmux` environment

    ```sh
    # type this inside tmux
    $ tmux source-file ~/.tmux.conf
    ```

You should now be able to use `tmux-tsaheylu` immediately.

### Requirements

In order for `tmux-tsaheylu` to work, there must be [fzf](https://github.com/junegunn/fzf) installed.

## :microscope: Method use to manage workspaces

### Workspace structure

This plugin can manage workspaces that have at least 3 level consist in:

- level 1: workspace
- level 2: group
- level 3: project
- level 4(optional): worktree

Below you can find some explanation!

### Top down explanation

#### The workspaces bucket

![workspace_bucket](resources/workspace_bucket.png)

#### Inside the bucket there are a lot of workspaces

![workspaces](resources/workspaces.png)

#### Inside a single workspace there are a lot of groups

![groups](resources/groups.png)

#### Inside a group there are a lot of projects

![projects](resources/projects.png)

#### Inside a project there are one or more worktrees

![worktree](resources/worktree.png)

And yes the worktrees are rapresented as triangles because they are trees.

### The problems

On my daily job I have 3 main problem:

1. many hosting server or clients where i need to work on (including my personal projects), let's call them **Workspaces**
2. on every workspaces I need to sort every projects based on the ownership, let's call them **Groups**
3. I work on different **Projects**
   - some of them needs time to be accepted or tested and this could take a lot of times
   - some of them have different static branches and don't want to checkout everytime in one to another
   - more that don't remember :)

To solve this I create the **WGPW** method (I swear that the fact that my alias is **W**abri and my real name is **G**abriele **P**uliti is a coincidence). This method consist in organize every single project in directory and subdirectory like this:

**W**orkspace/**G**roup/**P**roject/**W**orktree

WGPW is a method (I'm still thinking about change the name with a more easy to remember one) of micromanaging the projects: every project is open as a [git-worktree](https://git-scm.com/docs/git-worktree) in a related group of a defined workspace.

### Why works? (at least for me)

- Because if I do not remember the name of the project, maybe I remember the owner or the client
- Because if I need to copy paste something from a branch to another I do not want to stash, checkout, copy, checkout, pop the stash, paste (yes the existence of cherry-pic solve this issue, but not when you need only a part of the commit)
- More then one clients means more than one git authentication and/or ssh keys. using this method is possible to use direnv or gitconfig sourcing without micromanaging or solve a bad commit sign
- This method fit perfectly with management through direnv and asdf (and I use both of them)

## :page_with_curl: The name

The name comes from the Avatar film:

```
The Na'vi can commune with animals on their planet by literally plugging their
braid into the creatures' nerve systems.

To become a warrior, a Na'vi must tame and ride a flying creature known as
Ikran.

The Na'vi also use this neural bonding system, called "tsaheylu", to mate with
a "life partner", a bond that, when made, cannot be broken in the Na'vi's
lifetime.
```

In this case Ikran is rappresented by Tmux. This plugin recall the connection from us and tmux, but also from all the tool we use in our personal development environment such direnv and asdf, but also neovim and lsp.

I tend to be very precise in the organization of projects, this allow me to make the best use of tools such as asdf and direnv. Using the method I explained above ([Method use to manage workspaces](#microscope-method-use-to-manage-workspaces)) I can define an environment for each level so that I can move from one project to the next without problems and without worrying about: environment variables, create commits with the wrong user or run something in the wrong cloud.
