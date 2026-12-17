# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Workhorse.nvim is an Azure DevOps work item editor for Neovim inspired by oil.nvim. Work items are displayed as editable text lines grouped by state, allowing batch editing, state changes, and CRUD operations directly from a buffer.

## Architecture

### Core Layers

**API Layer** (`lua/workhorse/api/`)
- `client.lua` - HTTP client using plenary.curl with PAT-based Basic auth
- `workitems.lua` - Work item CRUD operations (create, update, delete, state change)
- `queries.lua` - Query execution and folder flattening
- `areas.lua` - Area/classification hierarchy fetching

**Buffer Management** (`lua/workhorse/buffer/`)
- `init.lua` - Buffer lifecycle, state tracking, keymap setup
- `render.lua` - Renders work items grouped by state with section headers
- `parser.lua` - Parses buffer lines back into structured data
- `changes.lua` - Detects differences between original and edited state

**UI Components** (`lua/workhorse/ui/`)
- `state_menu.lua` - Floating window for state selection
- `area_picker.lua` - Area selection dropdown
- `confirm.lua` - Confirmation dialog
- `choices.lua` - Dropdown-like completion of line values (build forms, repository screen; blink.cmp or native)
- `list_confirm.lua` - Confirmation float listing the changes of a save
- `type_name.lua` - Type-to-confirm of a deletion (the name must be typed, case aside)
- `menu.lua` - Fuzzy menu of the screens (`<leader>w/`, `:Workhorse menu`; Telescope or vim.ui.select)
- `picker.lua` - Shared fuzzy picker (Telescope or vim.ui.select), used by the menu and the `<M-/>` context search of each screen
- `header.lua` - Header of the editable lists (title, `<CR>` actions, `───── ◇ ─────` rule; empty lines with virtual text) and the shared rule
- `send.lua` - The send keys of every screen: `<leader><leader>` in normal mode (buffer-local, so it overrides the global save-all mapping), `<C-CR>` in insert mode only, `<CR>` in normal mode only on popup screens (the forms), and in insert mode too on the forms of `builds/form.lua` (single-line fields: it accepts an open completion, sends otherwise); `:w` does nothing (`ignore_write`). Every send asks first (`list_confirm` or `vim.fn.confirm` with `&Yes\n&No`): `y`/`<CR>` confirms, `n`/`<Esc>` cancels
- `pinned.lua` - Frozen headers: a copy of a screen's header (lines and extmarks) pinned in a float while it is scrolled away

**Repositories screen** (`lua/workhorse/repos_screen/`, `<leader>wG`; `<leader>wg` opens the screen of the repository of the working directory)
- `init.lua` + `list.lua` - Editable list of the project's repositories (rename, create, delete one confirmation each)
- `new_repo.lua` - "New repository" form (default branch, .gitignore and optional README.md: first commit through the pushes API)
- `repo.lua` - Screen of one repository, styled like the PR screen: "name" title (`<CR>` back to the list), a General, a Security and a Policies section (bold titles, rules drawn as virtual lines, content indented one level and dedented for the section modules; `{`/`}` between them), winbar, combined save
- `general.lua` - Repository settings as "key: value" lines (the default branch, completed from its branches)
- `security.lua` - Permissions as text (Git Repositories security namespace ACLs; well-known group aliases mapped to the real groups)
- `policies.lua` - Branch policies as text, diffed against the policy configurations
- API: `api/repositories.lua`, `api/security.lua`, `api/policies.lua`, `api/identities.lua`
- `identities.lua` - Encrypted identity cache (users and groups, via the members of Project Collection Valid Users)

**Git** (`lua/workhorse/git.lua`)
- `run` - git commands that may reach a remote, never prompting (`GIT_TERMINAL_PROMPT=0`, `GCM_INTERACTIVE=never`, `SSH_ASKPASS_REQUIRE=never`, `ssh -o BatchMode=yes` unless an ssh command is configured, a new session without a tty); `access` explains a failure (SSH key not in the agent of `$SSH_AUTH_SOCK`, no agent, unknown host key)

**Pull requests** (`lua/workhorse/prs/`, `<leader>wp`)
- `init.lua` - List of a repository's pull requests and the screen of one (Overview and Changes tabs, rendered from the data with `builds/render.lua`)
- `reviewers.lua` / `work_items.lua` - Editable sections of the Overview of an active pull request (`name: required|optional` reviewers completed from the identity cache; `#id | title` linked work items completed from `prs.work_items_query` or the last query, typed ids looked up on InsertLeave). Their text is spliced into every render (`ctx.edits`), saved with `<leader><leader>` after a `list_confirm`
- `list_status.lua` - Status slots of the list, loaded after it through a rate-limited queue (`prs.max_concurrent`, `progress.lua` indicator): active ones show the required work item, required builds (policy evaluations via `checks`; spinners meanwhile from `required_policies`, one request per target branch) and required reviewers; completed ones the builds of their merge commit (`merge_builds`). The screen of a pull request pushes the checks it fetches into the list (`set_checks`)
- `diff.lua` - Delta-style diffs of the Changes tab
- `new_pr.lua` - "New pull request" forms of the list (on `builds/form.lua`): `<leader>wn` (branches, title, optional work item, auto-complete: yes by default, merge strategy: `prs.merge_strategy`, noFastForward by default; deletes the source branch per `prs.delete_source_branch`) and `<leader>wN` (the Criar-PullRequest.ps1 flow in a clone: push, create linked to a work item, completion options with "PR <id>: <title>", auto-complete, optional approval). In a clone, the local source branch is compared with the remote's before the creation: push when ahead or only local, rebase when behind or diverged, each asked first (declined: create from the server's branch after asking, or fail when it is not there)
- Restart merge (`<leader>wM`, `api/pullrequests.lua` `restart_merge`: PATCH `mergeStatus = "queued"`), the merge status polled until settled; `merge_is_empty` compares the trees of the preview merge commit and the target commit ("No changes" in the header)
- Required and optional checks on the Overview: the policy evaluations of the pull request (`api/pullrequests.lua` `checks`), expired / failed build checks re-queued with `<leader>wq` (`requeue_check`)
- API: `api/pullrequests.lua` (reviewers, linked work items, branches, creation, checks), `api/workitems.lua` (`link_artifact` / `unlink_artifact`)

**Libraries screen** (`lua/workhorse/libraries_screen/`, `<leader>wl`, `:Workhorse libraries`)
- `init.lua` - Editable list of the project's variable groups (rename, delete one confirmation each; a new line opens a draft)
- `library.lua` - Screen of one library, styled like the repository screen: Variables, Pipelines and Security sections, winbar, combined save; a draft's first save creates it
- `variables.lua` - Variables as "name: value" lines (secrets shown empty: empty keeps them)
- `pipelines.lua` - Pipelines allowed to use the library (pipeline permissions, "Open access")
- `security.lua` - Roles (Reader, User, Administrator) per user and group (securityroles role assignments)
- API: `api/libraries.lua`

**Agent pools screen** (`lua/workhorse/agent_pools/`, `<leader>wA`, `:Workhorse agents [pool]`)
- `init.lua` - Read-only list of the agents of one pool (organization-level), no wrap: online/offline circle, name, idle or the running build, last run (`builds_api.format_ago`) as text; right-aligned virtual text drawn for the window width (`draw_right`, redrawn on resize): the custom capability names (cut first, min 10 columns), the version when older than the pool's newest, "disabled" in red. The pool is the one given, else `agent_pools.default`, else the last picked (`session.lua` `last_pool`, saved only without a default), else picked; "Change pool" header action
- `agent.lua` - Screen of one agent, styled like the library screen (self-contained section helpers): General (`Enabled: yes|no`, completed), Custom capabilities (editable, `ui/variable_lines.lua` with no flags) and System capabilities (read-only like the details' Discussion History: never parsed, flagged when edited); one `list_confirm`, then `set_enabled` then `update_user_capabilities`
- API: `api/agents.lua` (`list_pools`, `list_agents`, `get_agent`, `set_enabled`: plain JSON PATCH, `update_user_capabilities`: PUT of the whole dictionary)

**Pipeline screen** (`lua/workhorse/pipeline_screen/`; the runs list of `builds/init.lua` is its first tab)
- `tabs.lua` - Runs │ Settings │ Variables tabs of one pipeline in the winbar, one buffer each (`<Tab>`/`<S-Tab>` normal mode, `g1`–`g3`, clickable)
- `init.lua` - Editable tab buffers (pipeline name as title, `<CR>` back to the runs, rule, pinned title, `list_confirm` save); one definition table per pipeline shared by both tabs
- `settings.lua` - The "New pipeline" form's fields as "Key: value" lines, completed and diffed against the definition (`[was X]`), plus `Status: enabled|paused|disabled` (the `queueStatus`; an `edit_only` field of `definition_fields.lua`, not on the form)
- `release_settings.lua` - The Settings tab of a release pipeline (`Name`, `Folder`, `Status: enabled|disabled` from `isDisabled` when the server sends it, `Description` with `\n` line breaks); `init.lua` picks it for "release:" ids, the Variables tab is shared
- `variables.lua` - Pipeline variables as `Name (secret, settable): value` lines (secrets empty: empty keeps them)
- Shared: `builds/definition_fields.lua` (fields, choices, hints and values of the form and the Settings tab), `ui/variable_lines.lua` (variable lines of the library Variables section and the Variables tab)
- Main pipeline of a repository: `repos.lua` `main` (`{ [repository id] = definition id }`, kept like `hidden`; `main_of`, `set_main`), starred and listed first in `telescope/builds.lua` (`<M-CR>` toggles it, the `<leader>w<M-b>` picker preselects it; `<leader>wb` opens its runs directly, whose header offers that picker)
- API: `api/builds.lua` `get_definition_full`, `update_definition` (GET then PUT; `changes` may be a function changing the JSON)

**Release pipelines** (`lua/workhorse/api/releases.lua`, `lua/workhorse/releases/`, `<leader>wd`, `:Workhorse releases`)
- Classic release definitions shown by the build views (`builds/init.lua`, `builds/render.lua`): their ids are strings, `"release:<id>"` (definitions and releases), so they never meet build ids in view keys, caches or the last pipeline; `releases.owns(id)` tells them apart and `builds/init.lua` `api_for(id)` sends every I/O call (`list_runs`, `get_build`, `get_timeline`, `get_log`, `cancel_build`) to the API of the id
- A release is mapped to a run (`map_release`: in progress while a stage deploys or waits, else the worst stage outcome, `"none"` when none deployed) and its environments, deploy phases (latest attempt), deployment jobs and tasks to Stage/Phase/Job/Task timeline records (`records_of`; task log ids `"<env>/<phase>/<task>"`, the log fetched as `text/plain` through `client` `raw`/`accept`)
- The headers offer "Create release" (`releases/new_release.lua`, on `builds/form.lua`: description and one line per artifact completed from `artifacts/versions`), "Deploy stage" (`rerun_stage` deploys: PATCH of the environment to `inProgress`) and "Cancel deployment"; no live feed, no retry, no permits
- Pipeline tab (`pipeline_screen/release_pipeline.lua`, release pipelines only: `tabs.lua` `tabs_of`; read-only, `readonly = true` and an `enter` hook of the tab module): the artifacts, under the primary one the stages deployed after release or by hand (manual: connector in `WorkhorseTreeMuted`, `guides.draw` `muted`), under each stage the ones after it (a stage after several shows under each, expanded once). `<CR>` opens `releases/stage_trigger.lua` (pre-deployment trigger: after release/stage/manual, stages, partially succeeded, artifact filters, schedule) or `releases/artifact_trigger.lua` (continuous deployment: enabled, branches, default branch), both on `releases/trigger_form.lua` (fields with hints, checks, ignored reasons, `[was X]`; `list_confirm`, then `update_definition` with a function). Text syntax (filters, schedules, summaries): `releases/trigger_text.lua`. JSON side: `api/releases.lua` `parse_stage_trigger` / `apply_stage_trigger`, `parse_cd` / `apply_cd` (enums read as names or numbers and written back in the definition's form; unchanged filters keep their original JSON)
- Host: `vsrm.dev.azure.com` (or `{account}.vsrm.visualstudio.com`) on Azure DevOps Services, the collection URL on Azure DevOps Server (`base_url`)
- The full pipeline picker (`telescope/builds.lua`) appends them (`[release]`, fetched once a session); classic build pipelines are tagged `[classic]` (`classic` in the repository cache, from `process.type == 1`)

**Log colors** (`lua/workhorse/builds/ansi.lua`, used by `render.lua` `render_log`)
- ANSI SGR escapes (`ESC[32;1m` … `ESC[0m`, as PowerShell writes them; the ESC byte is optional, a bare `[32;1m` counts) are removed from the log text and drawn as highlights (`WorkhorseAnsi_*` groups created on first use: 16/256/truecolor, bold, italic, underline, reverse); other CSI sequences are dropped. The color state carries across the lines of one batch

**Live log lines** (`lua/workhorse/api/live_logs.lua`)
- The logs API serves a step's log only once it finished; a running step's lines come from the web UI's SignalR feed (classic ASP.NET SignalR, hub `builddetailhub` at `/_signalr/{project id}/signalr`, long polling through `client.request`: negotiate, connect, start, `WatchBuild(projectId, buildId)`, then `poll` with `messageId` and `groupsToken`), `logConsoleLines` events matched by `stepRecordId`
- One connection per run shared by its log views (`subscribe(run, step_id, on_lines)` returns the unsubscribe); the log view (`builds/init.lua` `update_live_feed`) subscribes while its step runs, appends the lines (`ctx.live_count`) until the uploaded log replaces them; only in the `"streaming"` live watching mode
- `:Workhorse live trace` (`show_trace`): the feed's in-memory trace (requests, replies, hub messages, dropped lines with the step they were for)

**Work item details** (`lua/workhorse/buffer/details.lua`, `<CR>` on a work item)
- A popup (float); one hidden buffer per work item keeps its edits after the popup closes, `<leader><leader>`/`<C-CR>` send the pending changes of all of them in one confirmation (`<CR>` sends and closes the popup), and refreshing a query with pending details asks first (`details.pending` / `details.discard`)
- Column, Tags, Description, Attachments, Discussion Comment and Discussion History sections in one editable buffer
- Attachments: one file name per line, a link (`url` extmark: `gx`); a deleted line removes it, a new line (a path, or a
  file of the attachment folders: `attachments.lua`, shared with paperboy's `compose.attachment_dirs`) uploads it on save
- API: `api/workitems.lua` (`list_attachments`, `upload_attachment`, `update_attachments`; uploads go through
  `client.upload`, which hands curl the file itself)

### Data Flow

```
User edits buffer → parser.lua extracts items → changes.lua detects diffs
                                              → workitems.lua applies to API
```

### Buffer Format

Work items are rendered as:
```
══════════════ [State] ══════════════
[Type] #ID | Title
```

Change types detected: CREATED, UPDATED, DELETED, STATE_CHANGED (by moving lines between sections)

## Key Configuration

Environment variables:
- `AZURE_DEVOPS_URL` - Organization URL (e.g., https://dev.azure.com/org)
- The PAT has no environment variable nor `setup()` option: it is only read from `workhorse/pat` in the locksmith store

## Secrets and encrypted caches

`lua/workhorse/store.lua` wraps [locksmith.nvim](https://github.com/thomazmoura/locksmith.nvim)
(optional dependency, shared with paperboy.nvim): the PAT is the secret `workhorse/pat`, and the
repository and identity caches are locksmith caches of the `workhorse` namespace.

## Plugin Commands

- `:Workhorse query [id]` - Open saved query
- `:Workhorse apply` - Apply pending changes
- `:Workhorse state` - Change state of item under cursor
- `:Workhorse live [off|completed|streaming]` - Live watching mode of the build views (picked without a mode; also `<leader>wu`, `<CR>` on the header line; saved in `session.lua` and used by the running builds opened later; `builds.live_on_running`: the mode a running build opens in until one is picked)
- `:Workhorse live trace` - Show what the live log feed did
- `:Workhorse refresh` - Refresh from server (also `<leader>wr`, global: what `<leader>R` does in the current Workhorse buffer)
- `:Workhorse resume` - Reopen last query
- `:Workhorse menu` - Fuzzy menu of the screens (also `<leader>w/`)
- `:Workhorse repos list` - Repositories screen (also `<leader>wG`)
- `:Workhorse repos here` - Screen of the repository of the working directory (also `<leader>wg`)
- `:Workhorse identities refresh` - Update the identity cache
- `:Workhorse libraries` - Libraries (variable groups) screen (also `<leader>wl`)
- `:Workhorse agents [pool]` - Agent pools screen (also `<leader>wA`)
- `:Workhorse pipelines settings [id]` / `:Workhorse pipelines variables [id]` - Settings / Variables tab of a pipeline
- `:Workhorse releases [id]` / `:Workhorse releases new [id]` - Releases of a release pipeline (picked without an id) / its "Create release" form (also `<leader>wd`)
- `:Workhorse releases pipeline [id]` - Pipeline tab of a release pipeline (stages as a tree, triggers edited with `<CR>`)

## Development Notes

- No build step required - pure Lua plugin
- No test framework currently in place
- plenary.nvim is a required dependency for HTTP client
- Telescope is optional but recommended for query picker

## Options

- Every option of `setup()` is annotated in `lua/workhorse/config.lua` (`---@class workhorse.Config` and the classes and aliases above `defaults`): a new option gets its `---@field` (with `?`, a type and a description; an alias with `---| "value" # description` lines for an option taking only some values), then `:Steward sync workhorse` (steward.nvim, with this checkout on the runtimepath) updates `steward/schemas/workhorse.schema.json`. Its `x-steward` parts (completion, inline lists) are written by hand and kept by the sync.
- `lua/steward/forms/workhorse.lua` is steward.nvim's form of the options (`:Steward workhorse`): nothing in it runs without steward.

## Commit Guidelines

- **Do not mention Claude Code in commit messages** - Keep commit messages focused on the changes themselves
- After each commit, update `CHANGELOG.md` with:
  - Version: First 7 characters of the commit hash
  - Date: The commit date
  - Description of changes
- **Skip CHANGELOG updates for documentation-only commits** - Commits that only modify `CHANGELOG.md`, `README.md`, or `AGENTS.md` do not need a CHANGELOG entry (to avoid infinite amend loops)

## Documentation Guidelines

- Update `README.md` whenever a new feature or configuration option is added
- Keep the CHANGELOG.md in sync with commits
