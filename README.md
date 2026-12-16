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

### :rocket: Open Project

In the gif you can see the open_project feature in action:

![open_project.gif](resources/open_project.gif)

Those are the steps:

- `prefix`–`W` => open the project selection
- Select a project in the workspaces
- Open a session with the name of project in the correct path

When a project is selected, tsaheylu create, if not already exists, a session with name `workspace/group/project` that we have selected and set the directory of the window with that path.

***Note: after the issue [#41](https://github.com/Wabri/Tmux-tsaheylu/issues/41) all the path containing : will be threated as a non worktree project***

### :rocket: New Project

![new.gif](resources/new.gif)

Those are the steps:

- `prefix`–`N` => open the type the name popup
- Type the name of the project
- Select a workspace (it is possible to create a new one)
- Select a group of the workspace (it is possible to create a new one)

The project newly created have the git initialization already done without any remote.

### :rocket: Clone a project

![cloning_project.gif](resources/cloning_project.gif)

Those are the steps:

- `prefix`–`G` => open the cloning popup
- Paste the url
- Select a workspace (it is possible to create a new one)
- Select a group of the workspace (it is possible to create a new one)

After those selection the project will be clone as expected and once the project is correctly cloned than create a new session with the same rules used for [open project](#rocket-open-project).

### :rocket: Manage gitworktree

#### Add feature

![add.gif](resources/add.gif)

Those are the steps:

- `prefix`–`g` => open the worktree manager
- Type `add` => create a new worktree
- Select the branch to checkout into that worktree

After that last step a new worktree will be open and tmux move into it.

#### List and move features

![listandmove.gif](resources/listandmove.gif)

Those are the steps:

- `prefix`–`g` => open the worktree manager
- Type `list` => list all the worktree active
- Type `y` to do something else
- Type `move` => move to an active worktree

#### Remove feature

![remove.gif](resources/remove.gif)

Those are the steps:

- `prefix`–`g` => open the worktree manager
- Type `remove` => remove an existing worktree
- Select the worktree to remove
- Confirm the action with `y` => remove worktree and directory used for it

### :rocket: Manage templates

A template is a directory with files that are needed to be apply.

![template.gif](resources/template.gif)

Those are the steps:

- `prefix`–`T` => open the template manager
- Type `golang` => search the golang template
- Apply the template
  - In these case my template have only 1 change to apply
  - Every changes will append the files if the file already exists, below the extended example:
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

NB: When a new [Worktree](#rocket-manage-gitworktree) is created all the template found in the worktree will be apply to the new one.

NB2: Whenever a new [Clone](#rocket-clone-a-project) is done the default template is apply.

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

#### New session in a project

Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-n` (or select `+ New agent session in a workspace project`)
- Select the agent (skipped when only one is configured)
- Select a project in the workspaces
- Type a session name, or leave it empty

The project session is opened (or created) with the same rules used for [open project](#rocket-open-project) and the agent is started there: in the first window when the session is new, otherwise in a new window.
The session name is passed to the agent with its `name_flag` (e.g. `claude -n '<name>'`) and used for the window name and `@agent_label`.

#### New session in a worktree

Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-w` (or select `+ New agent session in a git worktree`)
- Select the agent (skipped when only one is configured)
- Select a project in the workspaces
- Select one of its worktrees, or `+ Create a new worktree` to create one as in the [worktree add feature](#add-feature)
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

#### Claude Code only: resume a conversation

Available when `claude` is in `@agents`. Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-o` (or select `+ Resume a Claude conversation in a project`)
- Select a project in the workspaces
- If the project has more than one worktree, select the worktree (Claude Code stores conversations per directory)

The agent is started with `--resume` there, and Claude Code shows its own picker with the conversations of that directory.

#### Claude Code only: search all past conversations

Available when `claude` is in `@agents`. Those are the steps:

- `prefix`–`a` => open the agent sessions popup
- Press `ctrl-f` (or select `+ Search all past Claude conversations`)
- Type to fuzzy search across date, title, directory and branch of every conversation saved on this machine (newest first, the preview shows its last messages)
- `enter` => resume it
- `ctrl-d` => delete it (asks for confirmation; live conversations cannot be deleted: a warning is shown when a running Claude Code process reports it as its session, or when a Claude pane runs in the conversation's directory without such a record, e.g. with older Claude Code versions)

The conversation is resumed with `--resume <id>` in its original directory, inside the session it belongs to: the project session for a project or worktree (window `wtN:<branch>`), the workspace or group session for a [study](#study-a-whole-workspace-or-group) conversation, otherwise a session named after the directory. Conversations marked with `●` are already running: `enter` jumps to them instead.

Deleting removes the conversation file and the data Claude Code keeps under the same session id (subagent transcripts and tool results, `file-history`, `session-env`): it cannot be resumed afterwards.

The title is the `/rename` name, otherwise the one generated by Claude, otherwise the first prompt. Conversations are read from `~/.claude/projects` (or `$CLAUDE_CONFIG_DIR/projects`).

NB: this reads Claude Code's internal conversation files, which are not a documented interface, so a Claude Code update could break the list (resuming uses the documented `--resume` option).

## :wrench: Configuration

The default configuration:

```bash
set -g @workspace_dir '~/Workspaces'                # Set the workspaces bucket
set -g @template_dir '~/Templates/Tmux-Tsaheylu'    # Set the templates bucket
set -g @worktree_abilitate 'true'                   # Abilitate or not the worktree (true|false)
set -g @bind_open_project 'W'                       # Change binding of [open project](#rocket-open-project)
set -g @bind_cloning_project 'G'                    # Change binding of [cloning project](#rocket-clone_a_project)
set -g @bind_template_selection 'T'                 # Change binding of [manage template](#rocket-manage-templates)
set -g @bind_agent_sessions 'a'                     # Change binding of [manage AI agent sessions](#rocket-manage-ai-agent-sessions)
set -g @agents 'claude'                             # Agents managed by the sessions popup (see [agents](#agents))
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
