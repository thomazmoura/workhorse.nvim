# Changelog

All notable changes to workhorse.nvim are documented in this file.

## [14a4d03] - 2026-12-17

### Added
- The ANSI color escapes of the logs (`ESC[32;1m` … `ESC[0m`, as PowerShell writes them, also without the ESC byte) are hidden and drawn as colors, bold, italic, underline or reverse (16, 256 and truecolor); other escape sequences are dropped

## [60a6547] - 2026-12-17

### Added
- Classic release pipelines (`<leader>wd`, `:Workhorse releases [id]`): their releases listed and opened like builds, with stages, phases, jobs and task logs
- "Create release" form, "Deploy stage" and "Cancel deployment" actions on the release views
- Pipeline tab of a release pipeline: artifacts and stages as a tree, with stage triggers and continuous-deployment triggers edited with `<CR>`
- Settings tab of a release pipeline (name, folder, status, description) and the shared Variables tab
- Release pipelines appended to the pipeline picker as `[release]`; classic build pipelines tagged `[classic]`
- `Status: enabled|paused|disabled` line in the Settings tab of build pipelines

## [bfa36f0] - 2026-12-16

### Added
- The "Run new build" form loads the parameters of the branch typed in it once it is picked (leaving its line or insert mode), keeping the values changed; "loading parameters…" shows next to the branch meanwhile
- A branch that is not one of the repository's is flagged `unknown branch` and loads nothing

### Changed
- Sending the "Run new build" form before its parameters match the branch loads them instead of queuing the run, so they can be checked first
- Reloading the parameters keeps the cursor on the field it was on and the edits made while loading

## [227319e] - 2026-12-15

### Added
- The options of `setup()` are annotated for lua-language-server (`workhorse.Config` in `lua/workhorse/config.lua`): completion and hover in a `setup({ ... })` call, or in a lazy.nvim spec's `opts` under `---@type workhorse.Config`
- With steward.nvim, `:Steward workhorse` edits the options as text in the config that sets workhorse up, saving back only what changed (`lua/steward/forms/workhorse.lua`, `steward/schemas/workhorse.schema.json`)

## [9ae5e63] - 2026-12-15

### Added
- The runs list shows a "Load more builds..." line at its end when older runs may be left out: `<CR>` asks how many (prefilled with `builds.load_more`) and fetches the list that much larger

## [2726011] - 2026-12-15

### Added
- The "Run new build" form previews where the run will go, in virtual lines below the Branch line: the machines of the environment that have every tag typed (unknown tags and filters without a match are flagged), and the status of the agent of an agent field. It is not updated in insert mode, only on leaving it
- `builds.run_form.fields` sets the parameter and variable names of the special completions (`environment`, `environment_tags`, `agent`), matched ignoring case, exactly or as a suffix

### Changed
- A tags field filters the environment field of the same prefix, else the nearest one above it
- The build forms redraw their decorations when the window is resized

## [a4fb8b3] - 2026-12-09

### Added
- Finished runs show every machine they ran on, stage by stage in pipeline order (build, then SQL deploy, then each app deploy), in the runs list and in the status of the pipelines list; a finished run's timeline is fetched once

### Changed
- The machines take only the room the left-aligned text leaves, cut with an ellipsis to fit but keeping 10 columns at least; the title of a run is cut only for those 10 columns
- The author of a run is its requester's login (without the domain) instead of the display name; service identities keep their display name

## [e1b0931] - 2026-12-09

### Changed
- The `<M-/>` search of the agent pools screen also matches the custom capabilities of each agent (listed in brackets), so typing a capability's name filters the agents that have it

## [e56d70a] - 2026-12-09

### Added
- A parameter or variable named `agent_name` (or `<prefix>agent_name`) in the "Run new build" form offers the agents of the saved agent pool (`agent_pools.default`, else the pool picked last on the agent pools screen), with a hint naming the pool

### Changed
- The "New pipeline" form's Queue field starts on the saved agent pool instead of `Default`

## [765bf02] - 2026-12-08

### Changed
- `<CR>` on the pipeline name (first line) of the runs list opens the pipelines list with the cursor on that pipeline, its folders unfolded; when the list is still loading, the cursor goes there once the pipelines show

## [a61df1e] - 2026-12-08

### Added
- `<leader>w<M-B>` opens the picker of every pipeline (`:Workhorse builds`), next to `<leader>w<M-b>`, which opens the picker of the repository's pipelines

## [593d131] - 2026-12-08

### Changed
- `<leader>wn` on a build's screens (run tree, log) opens the "Run new build" form pre-filled with the values of that run, like the `Run new` header line, as it already did on a run of the runs list

## [fa317dd] - 2026-12-08

### Changed
- `<CR>` in insert mode submits the popup forms (new build, new pipeline, new pull request, new repository) after the usual confirmation, like `<CR>` in normal mode; with a completion menu open it still accepts the item

## [732a12b] - 2026-12-08

### Added
- "Open other pipelines of this project" line in the header of the runs list of a pipeline of the repository Neovim is in (shown when the repository has other pipelines that are not hidden): `<CR>` opens the picker of the repository's pipelines

### Changed
- `<leader>wb` opens the runs of the repository's starred (main) pipeline directly, as it already did for a repository with a single pipeline
- `<leader>w<M-b>` opens the picker of the repository's pipelines (the starred one first) instead of the picker of every pipeline, which stays available as `:Workhorse builds`

## [ea47ecc] - 2026-12-08

### Added
- Agent pools screen (`:Workhorse agents [pool]`, `<leader>wA`, "Agent Pools" in the menu): the agents of a pool, online first, with an online/offline circle, idle or the running build, last run, and on the right their custom capabilities, their version when older than the pool's newest and "disabled" in red; the lines never wrap
- `agent_pools.default` option: the pool always opened; without it the pool picked last (saved in the session) opens, or a picker on the first opening; "Change pool" picks another
- Screen of an agent (`<CR>` on it): an editable `Enabled: yes|no` line, editable custom capabilities and read-only system capabilities, saved with one confirmation
- `WorkhorseAgentOnline`, `WorkhorseAgentOffline`, `WorkhorseAgentDisabled`, `WorkhorseAgentDisabledTag`, `WorkhorseAgentOutdated` and `WorkhorseAgentCapabilities` highlight groups

## [cde5920] - 2026-12-08

### Added
- The runs list shows how long each run took (or has been running) before its stage icons, as the two biggest units (`1h25m`, `25m35s`, `35s`)
- The machine (agent) a job ran on (`󰒋 agent-01`): on the job lines of the run tree, on the job line and the run line of a log header, and on the run line of a tree whose jobs all ran on one machine
- While a build runs, the machines of its running jobs (comma-separated) show in the runs list, the pipelines screen (both tabs) and the pull request builds, always ordered machines, duration, status
- `WorkhorseBuildMachine` highlight group

### Changed
- Durations drop the space between units (`3m12s`, `1h25m`)
- The run tree opens with its stages expanded to their jobs; steps stay folded until opened

## [10c3012] - 2026-11-27

### Changed
- The live watching mode picked (`<leader>wu`, `<CR>` on the header line, `:Workhorse live`) is saved in the session file: running builds opened later, in this session or the next ones, open in it; `builds.live_on_running` is the mode until one is picked

## [a4d0a33] - 2026-11-25

### Added
- Live watching modes: `off`, `completed` (follows the latest step with an uploaded log, as before the live feed) and `streaming` (also opens and follows the running step, its lines pushed by the SignalR feed)
- `<leader>wu`, `<CR>` on the header line and `:Workhorse live` open a picker of the modes; `:Workhorse live off|completed|streaming` sets one directly (completed on the command line)

### Changed
- The run tree and log headers show `Live watching: streaming`, `Live watching: completed steps` or `Live watching disabled`
- `builds.live_on_running` names the mode a running build opens in (`"streaming"` by default); `true` / `false` still mean `"streaming"` / `"off"`
- Running steps open (run tree, step search) only in the `streaming` mode

### Removed
- `builds.live_console`: the live feed is the `streaming` mode (a legacy `live_console = false` with `live_on_running = true` opens running builds in `completed`)

## [ea74fa1] - 2026-11-19

### Added
- The run tree of a run that failed before starting (a broken pipeline definition, e.g. an invalid YAML expression) shows an "Errors" section with the validation errors of the run, as the web summary does, each message wrapped to the window

## [e34087b] - 2026-11-19

### Added
- The pull request list shows status slots loaded after the list through a rate-limited queue (`prs.max_concurrent`) with a progress indicator: active pull requests show the required work item, required builds and required reviewers; completed ones show the builds of their merge commit
- Slots show spinners until each pull request's checks land, using the blocking policies of the target branch (one request per branch)
- Opening a pull request updates its slots in the list with the checks it fetched

### Changed
- `prs.max_concurrent` also limits the parallel requests of the list's status slots

## [112af04] - 2026-11-17

### Added
- The "New pull request" form (`<leader>wn`) has `Auto-complete` (yes by default) and `Merge strategy` fields; the pull request is created with auto-complete set and the chosen strategy (the source branch is deleted per `prs.delete_source_branch`)

### Changed
- The default `prs.merge_strategy` is `noFastForward` (Merge (no fast-forward)) instead of `squash`

## [aaa6654] - 2026-11-17

### Added
- Restart merge of an active pull request (`<leader>wM`, an Actions line): asks Azure DevOps to merge again, shows `Merging…` and reports the new merge status
- A pull request whose merge changes nothing (the target branch already has every change) shows "No changes: the target branch already has them all" in its header
- `api/pullrequests.lua`: `restart_merge`, `commit_tree`, `merge_is_empty`; the pull request carries `last_merge_target_commit`

### Changed
- The pull request list shows an empty circle for each required reviewer who has not voted yet (optional reviewers only show their vote)
- Pull requests with conflicts or a failed merge show the `<leader>wM` hint

## [9bda5bb] - 2026-11-17

### Changed
- The main pipeline of a repository is starred with `<M-CR>` in the pipeline pickers (`<C-CR>` is taken by terminals such as Ghostty)

## [41ae65f] - 2026-11-17

### Added
- `<leader>w<M-b>` opens the picker of every pipeline (`:Workhorse builds`)

## [2b70d96] - 2026-11-17

### Added
- Main pipeline of a repository: `<C-CR>` in the pipeline pickers stars (or unstars) the selected pipeline; the `<leader>wb` picker lists the `★` main pipeline first, so it is preselected
- `repos.lua`: `main` in the repository cache (kept across updates, dropped with its pipeline), `main_of`, `set_main`

## [62e2191] - 2026-11-17

### Added
- The run header shows the title of the commit the run built on a line under the run info
- `api/builds.lua`: `commit_title`, `fetch_commit_titles` (titles from the CI trigger, else the Azure Repos Git commits, kept for the session)

### Changed
- Run lines in the runs list never wrap: the stage pips take priority and the title is cut to fit, re-trimmed on resize (the text area width is used, without the number column)

## [5d93724] - 2026-11-13

### Added
- Pipeline screen with Runs │ Settings │ Variables tabs in the winbar (`<Tab>`/`<S-Tab>`, `g1`–`g3`, clickable); `:Workhorse pipelines settings [id]` and `:Workhorse pipelines variables [id]`
- Settings tab: the "New pipeline" form's fields as "Key: value" lines, completed and diffed against the definition (`[was X]`), saved after a confirmation
- Variables tab: pipeline variables as `Name (secret, settable): value` lines (secrets empty: empty keeps them)
- `api/builds.lua`: `get_definition_full`, `update_definition`
- `builds/definition_fields.lua` and `ui/variable_lines.lua`, shared with the new pipeline form and the library Variables section

### Changed
- The new pipeline form and the library Variables section use the shared field and variable line modules

## [bdbd9b8] - 2026-11-13

### Added
- Completing a pull request lists "Abandon the pull request" after the merge strategies when the user is its creator; it asks before abandoning
- `api/pullrequests.lua`: `abandon`, `is_creator`; the pull request carries `created_by_id`

## [5d8c077] - 2026-11-12

### Added
- The Builds section of the Overview of a completed pull request also lists the latest run of each pipeline started by its merge (the builds of the target branch on the merge commit), after the builds run on the pull request; each build is marked `PR check` or `after merge` in its virtual text
- `api/pullrequests.lua`: `merge_builds`; the pull request carries `last_merge_commit`

### Changed
- The builds are fetched again when the pull request is found completed after they were first fetched

## [abb420a] - 2026-11-11

### Fixed
- Creating a pull request (and "Checkout this branch") no longer opens a desktop popup asking for the SSH key's passphrase or the account password when the SSH agent of Neovim has no key: the git commands that reach the remote never prompt (`GIT_TERMINAL_PROMPT=0`, `GCM_INTERACTIVE=never`, `SSH_ASKPASS_REQUIRE=never`, `ssh -o BatchMode=yes` unless an ssh command is configured, no controlling terminal), so no empty passwords are sent to the server either

### Added
- When the remote refuses the SSH key, the error says why: the key is not added to the agent yet (with the `SSH_AUTH_SOCK=… ssh-add` for the agent Neovim uses), the agent is not running, Neovim has no agent, or the host key is unknown; the new pull request form keeps its values to be sent again
- `workhorse/git.lua`: `run` (prompt-free git) and `access` (the reason of a remote failure); `async.exec` takes `{ detached = true }`

## [b6ad97c] - 2026-11-11

### Added
- The "New pull request" forms (`<leader>wn`, `<leader>wN`), in a clone of the repository, fetch the source branch and compare the local branch with the remote's before creating the pull request: only local or ahead, they ask to push it; behind, to fast-forward it (also when it is not checked out); diverged, to rebase it onto the remote's (`--autostash`, aborted on a conflict) and push it. Declining asks whether to create the pull request from the server's branch anyway, or fails when the branch is yet to be pushed
- A source branch that is only local is accepted by the simple form in a clone (hint "only local")

## [a17c323] - 2026-11-10

### Changed
- `<CR>` in normal mode in the work item details now saves and closes the popup once the save is confirmed (a cancelled confirmation keeps it open; with nothing to save it just closes); `<leader><leader>` and `<C-CR>` still save and keep it open

## [98f85cc] - 2026-11-04

### Added
- `ui/send.lua`: the send keys of every screen — `<leader><leader>` in normal mode (overrides the global save-all mapping), `<C-CR>` in insert mode, `<CR>` in normal mode on popups only
- Pending work item details are kept per work item when the popup closes; sending saves all of them in one confirmation
- Refreshing a query (`<leader>wr`, `<leader>R`, reopening it) asks before discarding unsaved details of its work items

### Changed
- Work item details open in a popup (`q` / `<Esc>` close it) instead of a side split
- `:w` no longer sends on any screen
- Confirmations answer `y`/`<CR>` and `n`/`<Esc>`; the query buffers use the same float and always ask; the form confirmations are Yes/No

### Removed
- The `confirm_changes` option (a send always asks)

## [9708b5c] - 2026-11-04

### Added
- Global `<leader>wr` keymap (same as `:Workhorse refresh`): refreshes the current Workhorse buffer, like `<leader>R` in it

### Changed
- `:Workhorse refresh` also reloads the work item details buffer and the "Run new build" form

## [993760e] - 2026-11-04

### Added
- "Required checks" and "Optional checks" sections in the PR Overview, showing the status of the branch policy evaluations (passed, failed, running, queued, expired, outdated, not started) with how many passed
- `<leader>wq` in a pull request re-queues the build check under the cursor, or every expired, outdated, failed or not started build (with a confirmation for several); a "Re-queue N builds" action shows when there are any, and `<CR>` on an expired check re-queues it
- The checks refresh with the builds and after votes and other actions

## [ddb944b] - 2026-11-03

### Added
- "New pull request" form in the pull request list (`<leader>wn`): source and target branches completed from the repository's (the target starts as its default branch), a title defaulting to the last commit message of the source branch, and an optional work item to link
- `<leader>wN` in the pull request list of the repository Neovim is in: the `Criar-PullRequest.ps1` flow in a form that only needs a title and a work item (completed like the Work Items section). Pushes the current branch with `--set-upstream`, creates the pull request linked to the work item (titled after it by default), sets the merge commit message `PR <id>: <title>`, the merge strategy and deleting the source branch, sets auto-complete and optionally approves it

## [d070c4b] - 2026-11-03

### Added
- "Checkout this branch" action in a pull request's Overview (`<leader>wk`), shown only when Neovim's working directory is a clone of the pull request's repository: fetches the source branch and switches to it, creating a local branch tracking it when there is none (also in single-branch clones), or reporting how far behind an existing one is

## [05caff7] - 2026-11-03

### Changed
- The linked work items of a pull request's Overview show their Kanban column (colored by `column_colors`) instead of their state, like the work item buffers

## [e2ceeef] - 2026-11-03

### Added
- Attachments section in the work item details: the attached files as links (`gx` downloads them), deleting a line removes the attachment, and a new line attaches a file on save
- New attachment lines complete from the attachment folders, newest first: the new `attachments.dirs` option, else paperboy.nvim's `compose.attachment_dirs`, else `$PAPERBOY_ATTACHMENT_DIRS`
- Binary file uploads in the API client (the file is handed to curl itself)

### Fixed
- Highlights that start at a column in the work item details (field keys, history author and date) were silently not drawn

## [4a1dfde] - 2026-11-03

### Changed
- API requests go through curl config files, and base64 for the PAT header is encoded in Lua instead of through a shell

## [00001e4] - 2026-11-03

### Added
- Reviewers section of an active pull request's Overview is editable: `name: required|optional` lines, new reviewers completed from the identity cache, deleting a line removes the reviewer
- Work Items section on the pull request Overview: `#id | title` lines, completed from the query in the new `prs.work_items_query` option (or the last query opened); ids typed by hand are looked up on the server when leaving insert mode
- `:w` / `<leader><leader>` on the pull request screen confirms and applies the reviewer and work item changes

### Changed
- Work item requests fetch ids in batches of 200 and skip the ones the server doesn't return

## [c752e9d] - 2026-10-30

### Changed
- The PAT is only ever read from `workhorse/pat` in the locksmith store, which is now required: `$AZURE_DEVOPS_PAT` is no longer read, and a `pat` passed to `setup()` is ignored with a warning
- The PAT is kept in the API client instead of the shared config

## [15e22e3] - 2026-10-30

### Added
- Every screen's header (the name, its actions and the `◇` separator) stays frozen at the top of the window while scrolling, as the build log's did: pull requests, repository, library and work item details screens included
- Headers on the work item queries (flat and tree), the repositories and libraries lists and the Recent and All pipelines tabs: the name, `<CR>` actions (search, reload) and the separator, as virtual text on empty lines; editing a header line blocks saving
- `gy` yanks the URL `gb` opens into `"0`, `<leader>gy` copies it to the clipboard, and the pull request screen has a "Copy URL" action (`<leader>wy`)

### Changed
- The content starts right under the header's separator on every screen (the blank line is gone)

## [fcdcc4f] - 2026-10-29

### Added
- `<M-/>` opens the fuzzy search of the screen it is pressed on: the saved queries on the work items, the pipelines on the pipelines screens and runs lists, every step (`Stage › Job › Step`) on a run tree or log, the repositories on the repositories list, repository screen and pull request list, and the changed files inside a pull request
- A shared fuzzy picker (Telescope, otherwise `vim.ui.select`) used by the menu and the new searches

## [6b9266e] - 2026-10-28

### Added
- `:Workhorse libraries` (or `<leader>wl`, and "Libraries" in the `<leader>w/` menu) lists the project's libraries (variable groups) as an editable list: rename, delete (confirmed by typing the name) and create them
- The screen of a library has Variables (`name: value` lines, secrets kept when left empty), Pipelines (which pipelines may use it, and "Open access") and Security (Reader, User or Administrator roles per user and group) sections, saved with one combined confirmation
- The pipelines and the users and groups of the library screen are completed from the repository and identity caches

## [c18fa1c] - 2026-10-27

### Added
- The `<leader>w/` menu also has "All Repos Picker" (pick a repository of any project and open its General, Security and Policies screen), "All Builds Picker" (pick a pipeline and open its runs), "Run New Build" (pick a pipeline and open its "Run new build" form), "Recent Builds" (the Recent tab of the pipelines screen), "New Pipeline", "Last Build" and "Last PRs" (reopen the last opened pipeline and repository)

## [d010784] - 2026-10-27

### Added
- `<leader>w/` (or `:Workhorse menu`) opens a fuzzy menu of the screens: work items (last query or query picker), repositories, builds and pull requests, each of the project of the working directory or all of them (Telescope, otherwise `vim.ui.select`)

### Changed
- The pipelines list no longer maps `/` and `<leader>w/` to the pipeline picker: `/` is Vim's search again and `<leader>w/` opens the menu (the picker stays on `:Workhorse builds`)

## [8e85eee] - 2026-10-27

### Changed
- The All tab of the pipelines list (`<leader>wB`, also when pressed again on the tab) shows the pipelines of the repository cache right away and asks Azure DevOps for them in the background, with a "Fetching the server for pipeline updates" progress indicator; the list is redrawn only when the server's pipelines differ (folds kept), or left as is with a warning when it has pending edits
- Saving the pipelines list waits until the server has answered; `<leader>R` still waits for the server before showing the list

## [1b945f8] - 2026-10-27

### Changed
- `<CR>` in normal mode inside the work item details confirms and applies the pending changes, then closes them (with no changes it just closes them; cancelling the confirmation keeps them open)
- Writing the work item details buffer (`:w`, or an auto-save plugin) no longer saves it: the changes are sent only by `<leader><leader>` or `<CR>`

## [06d1d2a] - 2026-10-27

### Added
- The build run tree answers to Vim's fold commands: `zo`/`zc`/`za` (and `zO`/`zC`/`zA`) on the line under the cursor, `zr`/`zm` to open or close one more level of the whole tree, `zR`/`zM` to open or close all of it

### Changed
- Live watching of a run that succeeds goes back to the run tree, with the cursor on the step it was following, instead of staying on the last log; a failed run still stays on the failed step's log

## [fd81a5c] - 2026-10-27

### Fixed
- Writing a build form buffer (`:w`, or an auto-save plugin firing on `InsertLeave`) no longer submits it: "Run new build", "New pipeline" and "New repository" are sent only by `<CR>` (normal mode) or `<leader><leader>`

## [ec3fa0d] - 2026-10-25

### Changed
- Opening something in the browser (`gw`, `gb`, on every screen) also yanks its URL to the unnamed register (`"0`), so `p` pastes it

## [de38a0b] - 2026-10-21

### Changed
- The pipelines screen lists its tabs as All then Recent: `g1` jumps to All and `g2` to Recent
- `/` on the pipelines screen (both tabs) opens the fuzzy picker of the pipelines that are not hidden, in place of the search of the buffer (`<leader>w/` still works)

## [2aeade7] - 2026-10-20

### Added
- An open pull request refreshes itself in the background every `prs.refresh_interval` ms (15s by default, `0` turns it off) while it is shown; what is shown stays until the new data lands or when a request fails, and the buffer is only redrawn when something changed
- A new push to the pull request reloads the changed files, keeping the cursor on its diff line

### Changed
- Voting, completing and setting/cancelling auto-complete refresh the pull request in the background instead of clearing it
- The jump to a thread picked on the Overview tab waits while another buffer is current

## [c7cff91] - 2026-10-20

### Changed
- In the builds screen, `<leader>wn` on a run of the runs list opens the "Run new build" form pre-filled with the values of that run; anywhere else it still opens a new build of the pipeline
- `<leader>wr` (run again) is removed, merged into `<leader>wn`

## [05fafa7] - 2026-10-19

### Added
- The work item details have a `Discussion Comment` section under the description: the text written there is added to the discussion of the work item on save, in the same request as the other changes
- The work item details end with a read-only `Discussion History` section listing the saved comments, newest first, with author and date; edits there are flagged and never saved, and a missing or misplaced section header blocks saving
- The discussion comments are listed through the API (`workitems.list_comments`, all pages)

### Changed
- `<Tab>`/`<S-Tab>` in the details also stop at the new comment
- The HTML to text conversion of the details decodes numeric entities such as `&#39;`

## [79ddfcb] - 2026-10-19

### Added
- `<CR>` on a work item (flat or tree) opens a details buffer in a split on the right, replacing the description and tags side panels: a `Column:` line (the board column, completed from the columns of the board of the item's type, moved like `<leader>ws`), a `Tags:` line (completed from the project's tags) and the description, saved together with `<leader><leader>` after a confirmation listing the changes
- The project's tags are listed through the API (`workitems.list_tags`) for the tags completion

### Fixed
- Removing a tag now takes effect: `System.Tags` is sent as a `replace` instead of an `add`, which only appended tags to the existing ones

## [810a5ec] - 2026-10-19

### Fixed
- The pull request Changes tab now lists deleted files (Azure DevOps gives them only an original path), so moved files show both their removal and their addition

## [828f648] - 2026-10-15

### Added
- `<S-Space>` and `<M-Space>` fold/unfold or activate the line in the tree, builds, pull requests, pipelines and repository screens, like `<Space>`

### Changed
- `<Space>` is left unmapped in these buffers when it is the `mapleader` or `maplocalleader`, so `<leader>` mappings and which-key keep working

## [dd0c69b] - 2026-10-15

### Changed
- The pipelines screen now opens on the All tab by default (`pipelines.default_tab = "all"`)
- The Recent tab lists 40 pipelines per batch, on the first load and on each "Load more" (`pipelines.recent_top = 40`)

## [a731bd0] - 2026-10-15

### Changed
- The "Loading…", "Refreshing…", "Creating…" and "Queuing…" messages (queries, refreshes, state changes, the repository and identity caches, new runs, pipelines and repositories) are now a spinner shown like the progress of language servers: in noice.nvim's LSP progress view when it is running, otherwise as a Neovim 0.12+ progress message

## [e240d4d] - 2026-10-15

### Added
- The repository screen has a General section (the default branch, completed from the repository's branches), styled like the PR screen with a title, bold section titles and rules
- `<leader>wg` and `:Workhorse repos here` open the screen of the repository of the working directory (the repositories list when it is not a known one)

### Changed
- The repositories list moved to `<leader>wG`

## [f8ee71c] - 2026-10-15

### Changed
- The titles of the build, pull request and confirmation views and of the build forms no longer start with `# `

## [3d0a64d] - 2026-10-14

### Added
- Runs waiting for a pipeline permission (agent queue, service connection, environment...) show `needs permission` on the runs list and the waiting stage, and a `Waiting for permission: Permit access` line in the run tree and log headers
- `<CR>` on that line, `<leader>wa` or `:Workhorse builds permit` lists the resources the run waits for and permits the pipeline to use them, after a confirmation

## [641a06a] - 2026-10-14

### Changed
- The pipelines screen (`<leader>wB`) updates the repository cache with what it lists: the Recent tab adds the pipelines it finds, the All tab adds, renames, moves and drops them, so a new pipeline no longer needs `<leader>wR`

## [474b447] - 2026-10-14

### Added
- `gb` opens in the browser from every buffer with a web page: the item under the cursor on lists (work items, pipelines, runs, pull requests) and the page of the screen itself on details (run tree, step log, pull request, the description and tags panels, the new build form)

## [2894952] - 2026-10-14

### Added
- `gb` on the screen of a repository opens the repository itself in the browser (`gw` still opens the settings page of the cursor's section)

## [0eb33dc] - 2026-10-14

### Added
- `gb` on the repositories list opens the repository under the cursor in the browser, like `gw`

### Changed
- Deleting a repository (repositories list) or pipelines (pipelines list) now asks you to type its name (case aside) after the confirmation; a typo keeps it, and `<Esc>` while typing cancels the pipeline deletions

## [98bf38c] - 2026-10-13

### Added
- Repository options menu (`<leader>wo`) in the screen of a repository: copies the SSH or HTTPS clone URL, or a push script for an existing local repository (`git remote add origin <url>;` then `git push -u origin --all`), to the clipboard
- The menu can also run a push script in a terminal split in Neovim's working directory, after a confirmation, so SSH passphrase and HTTPS credential prompts can be answered; once the push succeeds the repository screen reloads, showing the pushed branches and the default branch set by the first push

## [d53c7d7] - 2026-10-13

### Changed
- The PAT (`workhorse/pat`) and the repository and identity caches are kept in the [locksmith.nvim](https://github.com/thomazmoura/locksmith.nvim) store shared with paperboy.nvim, unlocked once per Neovim, instead of workhorse's own vault; the caches are locksmith caches (`~/.cache/locksmith/workhorse/`) instead of `openssl`-encrypted files
- Without locksmith, the PAT must come from `setup()` or `AZURE_DEVOPS_PAT` and the caches live in memory only
- Store the PAT again with `:Locksmith set workhorse/pat` or `locksmith set workhorse/pat`: the old vault items are not imported

### Removed
- `vault.lua`, `keyring.lua`, `bin/nvim-vault` and the `:NvimVault` command (use `:Locksmith`)

## [c90734c] - 2026-10-13

### Added
- Repositories screen (`:Workhorse repos list`, `<leader>wg`): the project's Git repositories as an editable list (`#id | name`, the id being the start of the repository's GUID), with each one's default branch and size; saving renames, creates (through a "New repository" form) and deletes (one confirmation each) them
- "New repository" form with the default branch, a `.gitignore` template (completed from GitHub's templates) and an optional `README.md` (`no` by default); the first commit creates the branch, and with nothing to commit the repository starts without branches
- Screen of one repository (`<CR>` on the list): one buffer with a Security section and a Policies section, `{`/`}` and `g1`/`g2` to move between them, `<Tab>`/`<S-Tab>` to move between values and `<CR>`/`<Space>` to fold; one confirmation lists the changes of both sections
- Security section: permissions of every user and group on the repository as text, set or inherited (also from their groups), with inheritance on/off and users or groups added from the identity cache (`<leader>wa`)
- Policies section: the branch policies of each branch as text (minimum reviewers, linked work items, comment resolution, merge types, builds, required reviewers), with branches grouped in nested folds by folder and status checks shown read-only
- Encrypted identity cache of the users and groups of the collection (`:Workhorse identities refresh`, `<leader>wR`)
- Dropdown-like completion of line values (blink.cmp or native) and a confirmation float listing the changes of a save

### Changed
- The build forms share their completion with the repository screen (`ui/choices.lua`)

## [cc421fb] - 2026-10-11

### Added
- Secrets vault shared with paperboy.nvim: secrets are encrypted with a master password (AES-256-GCM, PBKDF2-SHA256 with 600,000 iterations, through libcrypto in Neovim), asked once per Neovim and kept in memory
- The PAT can be stored in the vault as `workhorse/pat` (used when neither `setup()` nor `AZURE_DEVOPS_PAT` gives it), read on the first request
- `:NvimVault` command (`list`, `set`, `delete`, `passwd`, `unlock`, `lock`) and the `bin/nvim-vault` command line (`list`, `set`, `get`, `delete`, `passwd`)
- Vault storage in the GNOME Keyring (`secret-tool` and `gdbus`) or, without a Secret Service, in files under `$XDG_DATA_HOME/nvim-vault/workhorse/`; `NVIM_VAULT_BACKEND` forces one

### Changed
- The repository cache key now lives in the vault (`workhorse/cache-key`); a plaintext key from older versions is moved into it and `cache-key.enc` is deleted
- A missing PAT is no longer a configuration warning: the plugin counts as configured with `server_url` and `project`

### Removed
- The cache password fallback (`cache-key.enc`), replaced by the vault's master password

## [d4e9cf3] - 2026-10-11

### Added
- Hidden pipelines: on the All tab, `<leader>wh` hides the pipeline under the cursor (or the visual selection), `<leader>wH` stops hiding it and `<leader>w<C-h>` shows the hidden pipelines (muted, `WorkhorsePipelineHidden`) or hides them again
- The hidden pipelines are kept in the repository cache and left out of both pipeline pickers (`:Workhorse builds` and the pipelines of the current repository)
- Password fallback for the repository cache: the first time the keyring gives the cache key, a password is asked and a copy of the key is kept encrypted with it (`cache-key.enc`); when the keyring cannot be opened (e.g. over SSH), the password is asked instead. Without a keyring and a cache, a password-only cache is created

## [bed3f0f] - 2026-10-10

### Added
- Context-aware pull requests and pipelines: `:Workhorse PRs` and the pipelines screen open directly on the repository Neovim is in, found from its git remotes in a cache of every repository the PAT can see
- Repository cache kept across sessions, encrypted on disk with a GNOME keyring named `workhorse` (requires `gdbus`, `secret-tool` and `openssl`; optional)
- Pipelines screen has two tabs, Recent (latest runs across pipelines, paged) and All; new `pipelines.default_tab` and `pipelines.recent_top` options
- Async helper module used to run the repository lookups without blocking the editor

### Changed
- Build and pull request pickers reuse the shared repository cache instead of fetching repositories on every open

## [161fc12] - 2026-10-09

### Changed
- Pull requests now have two tabs: Overview (Status, Updates and Commits as sections split by a separator, each shown as soon as its own data is loaded) and Changes (the former Files tab). Switch with `<Tab>`/`<S-Tab>` or `g1`/`g2`
- `prs.default_tab` is now `"overview"` or `"changes"`; the earlier values (`"status"`, `"updates"`, `"commits"`, `"files"`) still work and map to the new tabs

## [7c0c383] - 2026-10-08

### Added
- Pull request Status tab lists the builds: the latest run of each pipeline on the pull request, with its status on the right like in the pipelines list (icon, queue date and, while running, the elapsed time). They are refreshed while the tab is shown, at the `pipelines.status_running_interval` / `pipelines.status_idle_interval` pace. `<CR>` on a build opens its run tree (in the browser when the repository is in another project than `project`), `gw` opens its web page

### Changed
- Run status rendering is shared between the pipelines list and the pull request view (`render.run_status`)

## [a6bf133] - 2026-10-08

### Added
- Pull requests: `:Workhorse PRs` (or `<leader>wo`) opens a fuzzy picker of every Git repository the PAT can see, across all projects, then lists the repository's 20 latest pull requests grouped as Active, Completed and Abandoned, with reviewer votes and dates. `Load 20 more` (or `<leader>wm`) loads the next page. `:Workhorse PRs resume` (or `<leader>wO`) reopens the last repository
- Pull request view with four tabs in the window bar (click, `<Tab>`/`<S-Tab>`, `g1`–`g4`): Status (actions, reviewers and votes, description, comment threads), Files (changed files with +/- line counts, then delta-style diffs), Updates (each push with its commits) and Commits
- Delta-style diffs computed in Neovim from the files at the merge base and the last push: old/new line numbers, added/removed backgrounds, changed words emphasized, treesitter syntax colors and comment threads under their lines. `<CR>` on a file jumps to its diff, `]f`/`[f` move between files, and `<CR>` on a file comment in Status jumps to its line
- Actions: vote (`<leader>wv`), complete (`<leader>wc`) and set or cancel auto-complete (`<leader>wa`), picking the merge strategy in a fuzzy picker and whether to delete the source branch
- New `prs` config section (`top`, `default_tab`, `max_concurrent`, `diff_context`, `max_diff_bytes`, `max_highlight_lines`, `merge_strategy`, `delete_source_branch`, `transition_work_items`) and `WorkhorsePR*` highlight groups

### Changed
- Build view helpers (`new_view`, `add_line`, `truncate`, `add_separator`, `open_url`, `strip_nulls`, `url_encode`) are exported for reuse; views can also carry line backgrounds, inline virtual text and virtual lines

## [300c395] - 2026-10-07

### Added
- Build views can rerun a single finished stage of a YAML pipeline run with all its jobs, as a new attempt of the same run ("Rerun stage" on the web). The run keeps its sources and the artifacts of its other stages, so rerunning the deploy stage of an older run redeploys that version without rebuilding it
- `Rerun stage` header line on finished runs: in the run tree, `<CR>` opens a picker of the run's finished stages; in a log view, it reruns the stage of that log. Both ask for confirmation naming the stage (`<CR>` accepts)
- `<leader>ws` in build views reruns the stage under the cursor (a stage, one of its jobs or steps, or the stage of a log); elsewhere in the run tree it opens the stage picker

## [f2ae7dc] - 2026-10-07

### Added
- `gw` on the pipelines list opens the pipeline under the cursor in the browser; `gw` on the `# Pipeline` line of a runs list opens its definition

## [48b15d9] - 2026-10-07

### Changed
- Tree buffers (work item tree and `:Workhorse pipelines list`): the indentation is plain spaces (3 per level) with `├─`/`└─`/`│` tree guides drawn over it as virtual text, so they are never yanked or searched and follow the indentation as it is edited. `>>`/`<<`, `<C-t>`/`<C-d>` and `<Tab>`/`<BS>` move a line one level, and new lines keep the level above. Folded lines show their guides too
- `tree_indent` is replaced by `tree_guides = { branch, last, vertical }`; lines indented with the old `└─`/`──` text are still read at their level

### Added
- Running `:Workhorse pipelines list` (or `<leader>wp`) on the pipelines list reloads it from scratch: every folder folded again, the run statuses fetched anew and the cursor on the first line

## [72d2bb7] - 2026-10-07

### Added
- Pipelines list: each visible pipeline shows the status of its latest run as right-aligned virtual text (icon, branch, queue date and elapsed time while running). Only pipelines on screen and outside closed folds are fetched, in one request; statuses refresh every 5s while the run is in progress and every minute once finished (`pipelines.status`, `pipelines.status_running_interval`, `pipelines.status_idle_interval`)

## [c0b37d5] - 2026-10-07

### Added
- Folding in the work item tree and `:Workhorse pipelines list` buffers: items fold by indentation and every parent starts folded, showing what it hides (`⋯ 2/5 active` for work items, with `fold_inactive_states` not counted as active; `⋯ 3 pipelines` for folders). Folds you open or close stay so across a refresh, and following a work item opens the folds hiding it
- Work item tree: `<Space>` folds or unfolds the item under the cursor; `<CR>` unfolds a folded item and opens the description panels on an unfolded one
- Pipelines list: `<CR>` or `<Space>` on a folder folds or unfolds it
- Global keymap `<leader>wp` opens the pipelines list (`:Workhorse pipelines list`)

## [a91ed6a] - 2026-10-07

### Added
- Organize pipelines: `:Workhorse pipelines list` shows the project's pipelines as an editable tree of their folders (`Folder/` lines, `#ID | name` pipelines, indented with `tree_indent`). Saving (`:w`, `<leader><leader>`, `:Workhorse apply`) applies moves and renames right away (renaming a folder line moves everything under it), then opens the "New pipeline" form pre-filled with the name and folder for each new line (`q`/`<Esc>` skips it; created lines get their `#ID` without reloading the buffer), then deletes the removed pipelines after one confirmation listing them all. `<C-c>` on a form or the confirmation stops the rest of the save; pending changes show as hints at the end of their lines

### Changed
- The "New pipeline" form can be opened pre-filled and report back (created, skipped, cancelled), and `<C-c>` closes it; form specs can run `on_close` however the form is closed

## [2e7b47b] - 2026-10-06

### Added
- Run a build again: once a run completes, its run tree and log headers show `Run new` in place of the live watching line. `<CR>` on it (or `<leader>wr`; on the runs list, for the run under the cursor) opens the "Run new build" form pre-filled with that run's branch, runtime parameters and queue-time variables
- Rerun failed jobs: a failed run also shows `Rerun failed jobs` (orange, `WorkhorseBuildRetry`). `<CR>` on it (or `<leader>wf`) asks for confirmation, then starts a new attempt of the same run that reruns only the failed jobs, and watches it like a freshly queued run

## [475234f] - 2026-10-06

### Changed
- Live watching a build stops on the first step that failed and stays on its log, instead of following the post-job/cleanup steps that keep running after the failure to the last one

## [9e2f47a] - 2026-10-05

### Added
- Create YAML pipelines: `:Workhorse pipelines new` opens a form (like "Run new build") with the name (defaults to the repository's), folder, repository, branch, YAML file and agent queue. Typing in a field offers the existing pipeline folders, the project's Git repositories, the repository's branches, the `.yml`/`.yaml` files of the repository at the typed branch (the local git repository's until they load) and the agent queues; picking a repository fills in its default branch. `<CR>`, `<leader><leader>` or `:w` creates the pipeline after a confirmation, with its CI trigger following the YAML file, then opens its runs list

### Changed
- The completion, navigation and window code of the "Run new build" form moved to `builds/form.lua`, shared by both forms

## [69c3ee2] - 2026-10-05

### Changed
- `<CR>` accepts the confirmation when queuing a run from the "Run new build" form and when cancelling a build (it used to pick Cancel / Keep running); `<Esc>` still aborts

## [e963066] - 2026-10-05

### Changed
- Typing the branch in the "Run new build" form opens a menu of the repository's branches, like the parameters with allowed values; `<C-x><C-o>` is no longer needed
- Form choices also include fuzzy matches after the values starting with or containing the text (`fealog` finds `feature/login-page`), and the blink.cmp source keeps that order

## [72ea9aa] - 2026-10-04

### Added
- `<CR>` in normal mode queues the run from the "Run new build" form, alongside `<leader><leader>` and `:w`

## [ff887a6] - 2026-10-04

### Changed
- Build view headers (runs list, run tree and log) stay visible while scrolling through a non-focusable float pinned over the top of the window, like nvim-treesitter-context. The log view is a single buffer again, and the pinned copy shows the buffer's line numbers, ignores `winblend` and keeps the cursor from hiding under it
- Build windows hide the sign and fold columns

## [e7bf0ac] - 2026-10-03

### Added
- Run new builds: a `Run new build` line on the runs list, `<leader>wn` in build buffers or `:Workhorse builds new [id]` opens a form (float by default, `builds.run_form`) with the branch, the YAML runtime parameters and the variables settable at queue time. `<Tab>`/`<S-Tab>` move between values, `<C-x><C-o>` completes branches and allowed values, `<leader>R` reloads the parameters from the typed branch, and `<leader><leader>` or `:w` validates and queues the run after a confirmation, sending only changed values, then opens its run tree
- Runtime parameters are read from the pipeline's YAML file (Azure Repos) with a small built-in YAML reader; `object` parameters are edited as one line of JSON
- Cancel builds: a `Cancel build` header line on running builds, `<leader>wx` or `:Workhorse builds cancel`, after a confirmation; the line shows `Cancelling…` until the run stops

### Changed
- Opening a running build from the runs list (or a run just queued) enables live watching and jumps to the latest log; going back up from a log does not re-enable it. Disable with `builds.live_on_running = false`

## [4685137] - 2026-10-03

### Added
- Live watching for build views: every `builds.live_interval` ms (5s by default) the run tree and log views open the log of the latest step that has one, so a finished step hands over to the next on the following refresh. Stops once the run completes
- Toggle it with `<leader>wu` (in build buffers), `:Workhorse live`, or `<CR>` on the right-aligned `Live watching enabled/disabled` header line (`WorkhorseBuildLive`)
- Logs opened while live watching start with the cursor on the last line and keep following the tail

### Changed
- The log header is pinned in its own split above the log, so it stays visible while scrolling; its links and keymaps work from there. The log view no longer shows the `── ◇ ──` separator

### Fixed
- Opening logs of two steps with the same name (e.g. `Finalize Job` in different jobs) no longer fails with `E95: Buffer with this name already exists`

## [bc9fecf] - 2026-10-03

### Changed
- Stages, jobs and steps are now one collapsible run tree buffer: everything loads at once, collapsed to the stage level; `<CR>` or `<Space>` toggles the level below a stage or job and opens a step's log. The separate steps buffer is gone
- Run lines show `branch (date)  author  title` with per-section highlights (`WorkhorseBuildBranch`, `WorkhorseBuildDate`, `WorkhorseBuildAuthor`, `WorkhorseBuildMessage`)
- Every build buffer starts with a header: the pipeline name, a tree of the current path indented two spaces per level, and a markview-style `── ◇ ──` separator (`WorkhorseBuildSeparator`) followed by a blank line
- Status icons use Nerd Font circles: outlined for success/warning, solid for failure
- Titles and header names are trimmed with `…` to fit the window and recalculated on resize, without new requests

### Added
- Header lines are links back to their level (runs list, or the run tree with that stage/job revealed)
- `<Esc>` goes back to the previous level, like `-` and `<BS>`; going back lands on the item you came from
- The log view opens with the cursor on the first log line, below the header

## [a1860b5] - 2026-10-03

### Added
- Default global keymaps: `<leader>wb` opens the pipeline picker, `<leader>wB` reopens the last opened pipeline without the picker
- `:Workhorse resume-build` (alias `:Workhorse builds resume`) to reopen the last opened pipeline

### Changed
- The session file now stores the last query and the last pipeline side by side; saving one no longer overwrites the other

## [7a6e405] - 2026-10-03

### Added
- Pipeline build browsing: `:Workhorse builds` opens a Telescope picker of pipeline definitions (`:Workhorse builds <id>` opens one directly)
- Drill-down through read-only buffers: runs (with per-stage status icons filled in lazily) → stages/jobs → steps → step log; `<CR>` drills down, `-`/`<BS>` goes back, `gw` opens in the browser, `q` closes
- Views of in-progress runs auto-refresh; logs fetch only new lines and follow the tail
- New `builds` config section (`top`, `refresh_interval`, `strip_timestamps`, `max_concurrent`) and `WorkhorseBuild*`/`WorkhorseLog*` highlight groups
- `silent` request option on the API client to suppress error notifications while polling

## [c794e8b] - 2026-07-28

### Changed
- The post-refresh cursor jump is now skipped when the cursor has moved since the buffer was opened or the refresh started — navigating away while the request is in flight is treated as deliberate, so Workhorse no longer pulls you back to the remembered work item
- `cursor.focus`/`focus_deferred` take an optional `expected_line` guard and return the line they settled on; `cursor.capture` returns the cursor line alongside the id
- `refresh_buffer` on both buffer modules now takes a `focus` table (`{ id, expected_line }`) instead of a bare id

## [38f73ba] - 2026-07-28

### Added
- Cursor now follows the work item instead of the line number: opening another query places the cursor on the same work item in the newly loaded buffer when it is present there, including across tree/flat view types
- Refreshing (`<leader>R`, `:Workhorse refresh`, and the automatic refresh after applying changes) keeps the cursor on the work item it was on, even when re-rendering moves it to another section
- When a query already has an open buffer, the cursor jumps on the currently rendered content immediately and again after the refresh lands, in case the item moved
- New `workhorse.cursor` module (`capture`/`focus`/`focus_deferred`/`get_module`) plus `find_line_by_id` on both buffer modules

## [a28934a] - 2026-07-28

### Added
- `<CR>` in normal mode inside the description or tags panel closes both side panels (insert mode keeps its default behavior)

### Fixed
- Tags panel now uses `belowright split` so it always opens below the description panel and becomes the current window regardless of the user's `splitbelow` setting — previously both window ids could end up pointing at the same window

## [3dab3f7] - 2026-03-03

### Fixed
- Description and tags side panels now correctly populate on every open — the root cause was `BufLeave` firing on the newly-created empty buffer during window setup (when `nvim_win_set_buf` replaces the buffer), which called `save_description_to_memory` and wrote `""` to the cache with `modified=true`, permanently blocking re-sync
- `current_item_id` is now cleared before `open_or_focus_windows()` so autocmds triggered during window creation hit the early-return guard instead of corrupting the cache
- `current_item_id` is also cleared at the end of `close_windows()` to prevent deferred `WinClosed`/`BufHidden` callbacks from writing stale content after the panel is torn down

## [4167e9e] - 2026-03-03

### Fixed
- Description and tags side panels now correctly populate on subsequent opens (cache was being poisoned by autocmds firing on the empty buffer during window creation)
- Tree buffer `refresh_buffer` now syncs side panel content with refreshed server data (matches flat buffer behavior)

## [c47a17c] - 2026-02-18

### Fixed
- Confirmation dialog now correctly shows description and tag changes (was reading from legacy empty module)
- After applying changes and refreshing, re-opening the description side panel no longer shows stale/empty content

### Removed
- Legacy `buffer/description.lua` module (fully superseded by `buffer/side_panels.lua`)

## [a161811] - 2026-01-20

### Fixed
- Tree buffer now respects `column_order` configuration (was only applied to flat buffer)

## [0f669ab] - 2026-01-20

### Added
- Buffer reuse for `:Workhorse query [id]`: reuses existing buffer if one already exists for the same query ID, switching to it and refreshing
- New buffer name format: `Workhorse|[QueryName]|[QueryId]` (query_id makes it unique)
- `find_by_query_id()` function in both buffer and buffer_tree modules
- `queries.get_info()` API function to fetch query metadata (name, path) by ID
- Auto-fetch query name when `:Workhorse query [id]` is called without a name

## [0e9dedc] - 2026-01-12

### Added
- `column_sorting` config option for per-column ordering in `board_column` mode
- `ClosedDate` field support for sorting completed columns by date

### Changed
- Flat board-column buffer can now override stack rank sorting per column

## [b5b1a7d] - 2026-01-12

### Added
- `column_order` config option for prioritizing board columns in `board_column` grouping mode
- Columns listed in `column_order` appear first, remaining columns from the API follow

## [ef315e7] - 2026-01-12

### Added
- Undo/redo support for column changes in tree buffer
- Column changes via menu (`<leader>ws`) can now be undone with `u` and redone with `Ctrl+r`

## [fb4c5a0] - 2026-01-10

### Fixed
- Fix TF401320 State validation error when updating board columns
- Now uses correct board-specific WEF field from Board API instead of scanning work item fields
- Multiple changes to same work item are now merged into single API request

### Added
- `debug` config option for verbose API logging
- `get_board()` API function returning full board configuration including column field name

## [1f024e3] - 2026-01-09

### Changed
- Pending column changes now show `[Original → New]` format in virtual text instead of just `[New]`
- Applies to both tree buffer and flat buffer

## [ef5a2ae] - 2026-01-09

### Fixed
- Tree buffer column coloring now uses item's own board_column (same as virtual text)

## [354ae8a] - 2026-01-09

### Added
- Column-based line coloring in tree buffer (text before `|` colored by board column)

## [b4d7a82] - 2026-01-09

### Added
- `default_new_state` config option for board_column mode item creation

### Fixed
- Update state when moving items between board columns using stateMappings
- Side panels now properly handle empty description/tags content without extra whitespace

## [888a81b] - 2026-01-09

### Added
- Side panels for editing work item description and tags (toggle with `<CR>`)
- Description panel (top) with HTML-to-text conversion
- Tags panel (bottom) with one tag per line editing
- Readonly headers in side panels with auto-restore protection
- `tag_title_colors` config option for coloring titles based on work item type and tags
- `System.Tags` field support in API layer
- `update_tags()` API function for saving tag changes

### Changed
- Tree buffer `<CR>` now toggles side panels (was: column menu)
- Tree buffer `<leader>ws` now opens column menu (was: `<leader>w`)
- Cursor auto-positions on line 2 (after headers) when opening side panels

## [3558b46] - 2026-01-08

### Fixed
- Fix parent tracking for chained new items in tree buffer (new items at increasing indentation levels now correctly reference each other as parents)
- Fix type inference for new items in tree buffer to use configurable type hierarchy
- Fix indentation detection to recognize whitespace-based indentation (spaces/tabs from `>` command) in addition to tree characters

### Added
- New `work_item_type_hierarchy` config option to define work item types by tree indentation level (default: `{ "Epic", "Feature", "User Story", "Task" }`)

### Changed
- `default_area_path` config now skips the area picker dialog when set (creates new items directly with the configured area)

## [47f2a02] - 2026-01-08

### Added
- Lualine integration for displaying current work item in statusline
- New `lualine` module with periodic query fetching
- Auto-starts when `WORKHORSE_LUALINE_QUERY_ID` environment variable is set
- Configurable refresh interval (default: 1 minute)

## [3d4a304] - 2026-01-08

### Added
- Board Column grouping for tree buffer (top-level items only)
- Stack Rank ordering for top-level and sibling items in tree buffer
- Stack Rank change detection using LCS algorithm

## [7a1a7f6] - 2026-01-07

### Added
- Tree of Work Items buffer type for hierarchical display of work items with parent-child relationships
- New `buffer_tree` module for tree-structured query rendering

## [fad09d1] - 2026-01-07

### Fixed
- Fix stack rank ordering to actually be applied

## [7c8f161] - 2026-01-07

### Fixed
- Fix card column movement by using the hidden editable field

## [4c109b4] - 2026-01-07

### Fixed
- Ignore work items returned by the query but that could not be rendered

## [67dbc67] - 2026-01-07

### Changed
- Move agent configuration to AGENTS.md

## [09274d6] - 2026-01-07

### Added
- Board Column grouping mode: display work items grouped by Kanban board columns instead of workflow states
- Stack Rank ordering: items within each column are sorted by their Stack Rank (same order as the board)
- New configuration options: `team`, `grouping_mode`, `default_board`, `column_colors`
- New API module for fetching board column definitions (`api/boards.lua`)
- Support for moving work items between board columns by dragging lines between sections

## [948283e] - 2026-01-07

### Added
- Documentation updates

## [e506a04] - 2026-01-07

### Changed
- Replace the choice menu with a side buffer for description editing

## [51bc64e] - 2026-01-07

### Added
- Add the choice of area for the new work-item to be created

## [ef6531f] - 2026-01-06

### Changed
- Include the work-item ID on the coloring

## [46fbe89] - 2026-01-06

### Added
- Add work-item type information and color coding for types

## [8b41560] - 2026-01-06

### Changed
- Make each state a different header

## [f83dd62] - 2026-01-06

### Fixed
- Created Workspace apply to avoid issues with auto-saving

## [2b92e32] - 2026-01-06

### Fixed
- Fix connection issues

## [712a895] - 2026-01-06

### Added
- Add MIT license

## [0b78efd] - 2026-01-06

### Added
- Initial commit: workhorse.nvim plugin
