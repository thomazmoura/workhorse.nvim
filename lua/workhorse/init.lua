local M = {}

local config = require("workhorse.config")

-- Check if plugin is configured, show warning if not
local function check_config()
  if not config.is_valid() then
    vim.notify(
      "Workhorse: Plugin not configured. Please call require('workhorse').setup() with server_url and project.",
      vim.log.levels.WARN
    )
    return false
  end
  return true
end

-- Setup the plugin
---@param opts? workhorse.Config The options (see lua/workhorse/config.lua)
function M.setup(opts)
  config.setup(opts)

  -- Auto-start lualine integration if env var is set
  local lualine_query = vim.env.WORKHORSE_LUALINE_QUERY_ID
  if lualine_query and lualine_query ~= "" then
    require("workhorse.lualine").start()
  end
end

local function get_buffer_module(bufnr)
  return require("workhorse.cursor").get_module(bufnr)
end

local function is_tree_result(result)
  local query_type = result and result.query_type
  if query_type and type(query_type) == "string" then
    return query_type:lower() == "tree"
  end
  return result and result.relations and #result.relations > 0
end

-- Open work items from a saved query
function M.open_query(query_id, query_name)
  if not check_config() then
    return
  end
  local queries = require("workhorse.api.queries")
  local workitems = require("workhorse.api.workitems")
  local buffer = require("workhorse.buffer")
  local buffer_tree = require("workhorse.buffer_tree")
  local cursor = require("workhorse.cursor")

  -- Remember the work item under the cursor so we can follow it into the new buffer
  local focus_id = cursor.capture()

  -- Check for existing buffer with this query_id (flat or tree)
  local existing_bufnr = buffer.find_by_query_id(query_id) or buffer_tree.find_by_query_id(query_id)
  if existing_bufnr then
    vim.api.nvim_set_current_buf(existing_bufnr)
    -- Jump right away on the already-rendered content, then again once refreshed --
    -- but only if the user has not moved the cursor in the meantime
    local landed = cursor.focus(existing_bufnr, { id = focus_id })
    M.refresh({
      focus_id = focus_id,
      expected_line = landed or vim.api.nvim_win_get_cursor(0)[1],
    })
    return
  end

  -- Helper function that does the actual loading after we have the query name
  local function load_query(name)
    local done = require("workhorse.progress").start("Loading query")

    -- Execute query to get work item IDs
    queries.execute(query_id, function(result, err)
      if err then
        done(true)
        vim.notify("Workhorse: Failed to execute query: " .. (err or "unknown error"), vim.log.levels.ERROR)
        return
      end

      local ids = result and result.ids or {}
      if not ids or #ids == 0 then
        done()
        vim.notify("Workhorse: Query returned no work items", vim.log.levels.WARN)
        return
      end

      -- Fetch work item details
      workitems.get_by_ids(ids, function(items, fetch_err)
        done(fetch_err ~= nil)
        if fetch_err then
          vim.notify("Workhorse: Failed to fetch work items: " .. (fetch_err or "unknown error"), vim.log.levels.ERROR)
          return
        end

        local use_tree = is_tree_result(result)
        local bufnr
        if use_tree then
          bufnr = buffer_tree.create({
            query_id = query_id,
            query_name = name,
            work_items = items,
            relations = result.relations,
            focus_id = focus_id,
          })
        else
          bufnr = buffer.create({
            query_id = query_id,
            query_name = name,
            work_items = items,
            focus_id = focus_id,
          })
        end

        -- Save for resume
        require("workhorse.session").save_last_query(query_id, name)

        -- Switch to the buffer
        vim.api.nvim_set_current_buf(bufnr)
        vim.notify("Workhorse: Loaded " .. #items .. " work items", vim.log.levels.INFO)
      end)
    end)
  end

  -- If query_name not provided, fetch it first
  if not query_name then
    queries.get_info(query_id, function(info, err)
      if err then
        vim.notify("Workhorse: Failed to get query info: " .. (err or "unknown error"), vim.log.levels.ERROR)
        return
      end
      load_query(info.name or "Query")
    end)
  else
    load_query(query_name)
  end
end

-- Fuzzy menu of the Workhorse screens (work items, repositories, builds, pull requests)
function M.menu()
  require("workhorse.ui.menu").open()
end

-- Open Telescope picker for saved queries
function M.pick_query()
  if not check_config() then
    return
  end

  local ok, telescope_ext = pcall(require, "workhorse.telescope.queries")
  if not ok then
    vim.notify(
      "Workhorse: Telescope extension not available. Use :Workhorse query <id> instead.",
      vim.log.levels.WARN
    )
    return
  end
  telescope_ext.pick()
end

-- Open Telescope picker for pipelines (build definitions)
function M.pick_build()
  require("workhorse.builds").pick()
end

-- Open the runs of a pipeline (build definition) by ID
function M.open_builds(definition_id, definition_name)
  require("workhorse.builds").open_runs(definition_id, definition_name)
end

-- Reopen the runs of the last opened pipeline
function M.resume_build()
  require("workhorse.builds").resume()
end

-- Open the "Run new build" form of a pipeline (default: the one of the current build buffer)
function M.new_build(definition_id)
  require("workhorse.builds").new_run(definition_id)
end

-- Open the "New pipeline" form to create a YAML pipeline
function M.new_pipeline()
  require("workhorse.builds").new_pipeline()
end

-- Open the Settings or Variables tab (`tab`) of a pipeline: `definition_id`, by default the
-- pipeline of the current build or pipeline buffer
function M.pipeline_tab(tab, definition_id)
  if not check_config() then
    return
  end
  local name
  if not definition_id then
    local tabs = require("workhorse.pipeline_screen.tabs")
    local _, id, tab_name = tabs.tab_of(vim.api.nvim_get_current_buf())
    if id then
      definition_id, name = id, tab_name
    else
      definition_id, name = require("workhorse.builds").definition_of()
    end
  end
  if not definition_id then
    vim.notify("Workhorse: Not in a pipeline buffer (use :Workhorse pipelines " .. tab .. " <id>)",
      vim.log.levels.WARN)
    return
  end
  require("workhorse.pipeline_screen").open(definition_id, name, tab)
end

-- Open the pipelines list (pipeline definitions as an editable tree of folders)
function M.list_pipelines()
  if not check_config() then
    return
  end
  require("workhorse.pipelines").open()
end

-- The Recent tab of the pipelines screen (the pipelines that ran most recently)
function M.recent_pipelines()
  if not check_config() then
    return
  end
  require("workhorse.pipelines.tabs").show("recent")
end

-- Fuzzy-pick a release pipeline (classic release definition), then open its releases
function M.pick_release()
  require("workhorse.builds").pick_releases()
end

-- Open the releases of release pipeline `id` (its number, or "release:<id>")
function M.open_releases(id, name)
  local releases_api = require("workhorse.api.releases")
  local number = releases_api.number(tonumber(id) or id)
  if not number then
    vim.notify("Workhorse: Not a release pipeline id: " .. tostring(id), vim.log.levels.ERROR)
    return
  end
  require("workhorse.builds").open_runs(releases_api.PREFIX .. number, name)
end

-- Open the "Create release" form of release pipeline `id`: by default the one of the current
-- buffer, else the one picked
function M.new_release(id)
  if not check_config() then
    return
  end
  local releases_api = require("workhorse.api.releases")
  local new_release = require("workhorse.releases.new_release")
  if id then
    local number = releases_api.number(tonumber(id) or id)
    if not number then
      vim.notify("Workhorse: Not a release pipeline id: " .. tostring(id), vim.log.levels.ERROR)
      return
    end
    return new_release.open(releases_api.PREFIX .. number)
  end
  local current, name = require("workhorse.builds").definition_of()
  if not current then
    local _, tab_id, tab_name = require("workhorse.pipeline_screen.tabs").tab_of(vim.api.nvim_get_current_buf())
    current, name = tab_id, tab_name
  end
  if releases_api.owns(current) then
    return new_release.open(current, name)
  end
  require("workhorse.builds").pick_releases({
    prompt_title = "Create a release of",
    on_select = function(definition)
      new_release.open(definition.id, definition.name)
    end,
  })
end

-- Open the Pipeline tab (artifacts and stages as a tree, their triggers edited with <CR>) of
-- release pipeline `id`: by default the one of the current buffer, else the one picked
function M.release_pipeline(id)
  if not check_config() then
    return
  end
  local releases_api = require("workhorse.api.releases")
  local function open(definition_id, name)
    require("workhorse.pipeline_screen").open(definition_id, name, "pipeline")
  end
  if id then
    local number = releases_api.number(tonumber(id) or id)
    if not number then
      vim.notify("Workhorse: Not a release pipeline id: " .. tostring(id), vim.log.levels.ERROR)
      return
    end
    return open(releases_api.PREFIX .. number)
  end
  local current, name = require("workhorse.builds").definition_of()
  if not current then
    local _, tab_id, tab_name = require("workhorse.pipeline_screen.tabs").tab_of(vim.api.nvim_get_current_buf())
    current, name = tab_id, tab_name
  end
  if releases_api.owns(current) then
    return open(current, name)
  end
  require("workhorse.builds").pick_releases({
    prompt_title = "Stages of",
    on_select = function(definition)
      open(definition.id, definition.name)
    end,
  })
end

-- Fuzzy-pick a pipeline, then open its "Run new build" form
function M.pick_new_build()
  require("workhorse.builds").pick({
    prompt_title = "Run new build of",
    on_select = function(definition)
      -- A release pipeline (listed with the others) creates a release
      if definition.kind == "release" then
        return require("workhorse.releases.new_release").open(definition.id, definition.name)
      end
      require("workhorse.builds.new_run").open(definition.id, definition.name)
    end,
  })
end

-- Fuzzy-pick a repository (of any project), then open its screen (default branch, security and
-- policies)
function M.pick_repo()
  if not check_config() then
    return
  end
  require("workhorse.telescope.prs").pick({
    prompt_title = "Repository screen",
    on_select = function(repo)
      -- A copy: the screen updates its repository in place (its default branch)
      require("workhorse.repos_screen.repo").open(vim.deepcopy(repo))
    end,
  })
end

-- Fuzzy-pick a repository, then list its pull requests
function M.pick_prs()
  require("workhorse.prs").pick()
end

-- Reopen the pull requests of the last opened repository
function M.resume_prs()
  require("workhorse.prs").resume()
end

-- Pipelines of the repository of Neovim's working directory: its runs when it has one pipeline or
-- a starred (main) one, a picker of them otherwise (always with opts.pick). Without a known
-- repository (or pipeline), the picker of them all
function M.repo_builds(opts)
  opts = opts or {}
  if not check_config() then
    return
  end
  require("workhorse.repos").current(function(repo, cache, reason)
    if not repo then
      vim.notify("Workhorse: " .. tostring(reason) .. "; showing every pipeline", vim.log.levels.WARN)
      return require("workhorse.builds").pick()
    end
    local repos = require("workhorse.repos")
    local definitions = repos.visible(cache, repos.pipelines_of(cache, repo))
    if #definitions == 0 then
      vim.notify(("Workhorse: %s/%s has no pipelines in %s; showing every pipeline"):format(repo.project.name,
        repo.name, config.get().project), vim.log.levels.WARN)
      return require("workhorse.builds").pick()
    end
    -- One pipeline, or a starred (main) one: straight to its runs, whose header offers the picker
    -- when there are others (a hidden main one is not in `definitions`, so it is not opened)
    local main = not opts.pick and (#definitions == 1 and definitions[1].id or repos.main_of(cache, repo.id))
    for _, def in ipairs(definitions) do
      if def.id == main then
        return require("workhorse.builds").open_runs(def.id, def.name)
      end
    end
    require("workhorse.builds").pick_repo_pipelines(repo, definitions)
  end)
end

-- Pull requests of the repository of Neovim's working directory (the repository picker when it is
-- not a known one)
function M.repo_prs()
  if not check_config() then
    return
  end
  require("workhorse.repos").current(function(repo, _, reason)
    if not repo then
      vim.notify("Workhorse: " .. tostring(reason) .. "; pick a repository", vim.log.levels.WARN)
      return require("workhorse.prs").pick()
    end
    require("workhorse.prs").open_list(repo)
  end)
end

-- Query Azure DevOps to update the repository cache (repositories, clone URLs and pipelines)
function M.refresh_repos()
  if not check_config() then
    return
  end
  require("workhorse.repos").update()
end

-- Open the repositories screen (the repositories of the project as an editable list; <CR> on one
-- opens its General, Security and Policies sections)
function M.list_repos()
  if not check_config() then
    return
  end
  require("workhorse.repos_screen").open()
end

-- Screen of the repository of Neovim's working directory (its default branch, security and
-- policies); the repositories screen when it is not a known one
function M.repo_screen()
  if not check_config() then
    return
  end
  require("workhorse.repos").current(function(repo, _, reason)
    if not repo then
      vim.notify("Workhorse: " .. tostring(reason) .. "; listing the repositories", vim.log.levels.WARN)
      return require("workhorse.repos_screen").open()
    end
    -- A copy: the screen updates its repository in place (its default branch)
    require("workhorse.repos_screen.repo").open(vim.deepcopy(repo))
  end)
end

-- Open the libraries screen (the variable groups of the project as an editable list; <CR> on
-- one opens its Variables, Pipelines and Security sections)
function M.list_libraries()
  if not check_config() then
    return
  end
  require("workhorse.libraries_screen").open()
end

-- Open the agent pools screen: the agents of `pool` (a name or an id), else of the configured
-- default pool (agent_pools.default), else of the pool picked last (picked on the first opening);
-- <CR> on an agent opens its enabled flag and its capabilities
function M.list_agents(pool)
  if not check_config() then
    return
  end
  require("workhorse.agent_pools").open(pool)
end

-- Query Azure DevOps to update the identity cache (users and groups)
function M.refresh_identities()
  if not check_config() then
    return
  end
  require("workhorse.identities").update()
end

-- Cancel the running build of the current build buffer
function M.cancel_build()
  require("workhorse.builds").cancel()
end

-- Permit the pipeline of the current build buffer to use the resources its run waits for
function M.permit_build()
  require("workhorse.builds").permit()
end

-- Live watching of build logs (follows the latest step's log): set `mode` ("off", "completed",
-- "streaming"), or pick one without it
function M.build_live(mode)
  if mode then
    require("workhorse.builds").set_live_mode(mode)
  else
    require("workhorse.builds").pick_live_mode()
  end
end

-- Refresh current buffer from server: what <leader>R does in it (<leader>wr in any buffer)
-- opts.focus_id: work item to place the cursor on after the re-render
-- opts.focus_title: title to land on when the item had no id yet (just created)
-- opts.skip_pending: do not ask about unsaved work item details (they are kept)
-- opts.expected_line: only jump if the cursor is still on this line when the refresh lands
function M.refresh(opts)
  local repo_tabs = package.loaded["workhorse.repos_screen.repo"]
  local libraries = package.loaded["workhorse.libraries_screen"]
  local library = package.loaded["workhorse.libraries_screen.library"]
  local pipeline_screen = package.loaded["workhorse.pipeline_screen"]
  local agent_pools = package.loaded["workhorse.agent_pools"]
  local agent = package.loaded["workhorse.agent_pools.agent"]
  if require("workhorse.builds").refresh() or require("workhorse.pipelines").refresh()
    or require("workhorse.prs").refresh() or require("workhorse.repos_screen").refresh()
    or (repo_tabs and repo_tabs.refresh()) or (libraries and libraries.refresh())
    or (library and library.refresh()) or (pipeline_screen and pipeline_screen.refresh())
    or (agent_pools and agent_pools.refresh()) or (agent and agent.refresh()) then
    return
  end
  -- Their own reload: the work item of a details buffer, the parameters of a "Run new build" form
  local details = package.loaded["workhorse.buffer.details"]
  if details and details.is_details_buffer() then
    return details.reload()
  end
  local new_run = package.loaded["workhorse.builds.new_run"]
  if new_run and new_run.is_form() then
    return new_run.reload()
  end

  local buffer = require("workhorse.buffer")
  local buffer_tree = require("workhorse.buffer_tree")
  local queries = require("workhorse.api.queries")
  local workitems = require("workhorse.api.workitems")
  local cursor = require("workhorse.cursor")

  local bufnr, state = buffer.get_current()
  if not bufnr then
    bufnr, state = buffer_tree.get_current()
  end
  if not bufnr then
    vim.notify("Workhorse: Not in a workhorse buffer", vim.log.levels.WARN)
    return
  end

  -- The refresh drops the unsaved details of the work items of this query: ask first
  local details = package.loaded["workhorse.buffer.details"]
  if details and not (opts and opts.skip_pending) then
    local ids = {}
    for _, item in ipairs(state.original_items or {}) do
      ids[item.id] = true
    end
    local pending = details.pending(ids)
    if #pending > 0 then
      local names = vim.tbl_map(function(p)
        return ("#%d %s"):format(p.id, p.title)
      end, pending)
      local prompt = ("%d work item%s with unsaved details:\n%s\n\nRefresh and discard the changes?"):format(
        #pending, #pending == 1 and "" or "s", table.concat(names, "\n"))
      if vim.fn.confirm(prompt, "&Yes\n&No", 2) ~= 1 then
        return
      end
      details.discard(ids)
    end
  end

  -- Capture before the async round-trip: capture_focus reads the current window
  local focus
  if opts and (opts.focus_id or opts.focus_title) then
    -- The caller already knows what to follow (a save carries it across the
    -- confirm dialog, which moves the cursor out of the buffer)
    focus = {
      id = opts.focus_id,
      title = opts.focus_title,
      expected_line = opts.expected_line,
    }
  else
    focus = cursor.capture_focus() or {}
  end

  local done = require("workhorse.progress").start("Refreshing")

  -- Re-execute query
  queries.execute(state.query_id, function(result, err)
    if err then
      done(true)
      vim.notify("Workhorse: Failed to refresh: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end

    local ids = result and result.ids or {}
    if not ids or #ids == 0 then
      done()
      if buffer_tree.is_tree_buffer(bufnr) then
        buffer_tree.refresh_buffer(bufnr, {}, result and result.relations or nil, focus)
      else
        buffer.refresh_buffer(bufnr, {}, focus)
      end
      vim.notify("Workhorse: Query returned no work items", vim.log.levels.WARN)
      return
    end

    -- Fetch updated work items
    workitems.get_by_ids(ids, function(items, fetch_err)
      done(fetch_err ~= nil)
      if fetch_err then
        vim.notify("Workhorse: Failed to fetch work items: " .. (fetch_err or "unknown error"), vim.log.levels.ERROR)
        return
      end

      if buffer_tree.is_tree_buffer(bufnr) then
        buffer_tree.refresh_buffer(bufnr, items, result and result.relations or nil, focus)
      else
        buffer.refresh_buffer(bufnr, items, focus)
      end
      vim.notify("Workhorse: Refreshed " .. #items .. " work items", vim.log.levels.INFO)
    end)
  end)
end

-- Change state of work item under cursor
function M.change_state()
  local buffer = require("workhorse.buffer")
  local state_menu = require("workhorse.ui.state_menu")
  local workitems = require("workhorse.api.workitems")
  local render = require("workhorse.buffer.render")

  local buf_module, bufnr = get_buffer_module()
  if not bufnr then
    vim.notify("Workhorse: Not in a workhorse buffer", vim.log.levels.WARN)
    return
  end

  local item, line_num = buf_module.get_item_at_cursor(bufnr)
  if not item then
    vim.notify("Workhorse: No work item on this line", vim.log.levels.WARN)
    return
  end

  -- Show actions menu (which includes state change)
  state_menu.show_actions(item, {
    on_state = function(new_state)
      if new_state == item.state then
        vim.notify("Workhorse: State unchanged", vim.log.levels.INFO)
        return
      end

      local done = require("workhorse.progress").start("Changing state to " .. new_state)

      workitems.update_state(item.id, new_state, function(updated_item, err)
        done(err ~= nil)
        if err then
          vim.notify("Workhorse: Failed to update state: " .. (err or "unknown error"), vim.log.levels.ERROR)
          return
        end

        -- Update local state
        item.state = new_state

        if not require("workhorse.buffer_tree").is_tree_buffer(bufnr) then
          render.update_line_virtual_text(bufnr, line_num, new_state)
        end

        vim.notify("Workhorse: State changed to " .. new_state, vim.log.levels.INFO)
      end)
    end,
    on_open = function()
      buffer.open_in_browser(bufnr)
    end,
    on_refresh = function()
      M.refresh()
    end,
  })
end

-- Apply changes in current buffer to Azure DevOps
function M.apply()
  local pipelines = require("workhorse.pipelines")
  if pipelines.is_pipelines_buffer() then
    pipelines.save()
    return
  end
  local pipeline_screen = package.loaded["workhorse.pipeline_screen"]
  if pipeline_screen and pipeline_screen.info() then
    pipeline_screen.save()
    return
  end
  local buf_module, bufnr = get_buffer_module()
  if not bufnr then
    vim.notify("Workhorse: Not in a workhorse buffer", vim.log.levels.WARN)
    return
  end
  buf_module.on_write(bufnr)
end

-- Open (or close) the details of the work item under the cursor: state, tags and description
function M.open_description()
  local details = require("workhorse.buffer.details")

  local buf_module, bufnr = get_buffer_module()
  if not bufnr then
    vim.notify("Workhorse: Not in a workhorse buffer", vim.log.levels.WARN)
    return
  end

  local item = buf_module.get_item_at_cursor(bufnr)
  if not item then
    vim.notify("Workhorse: No work item on this line", vim.log.levels.WARN)
    return
  end

  details.open(item, bufnr)
end

-- Resume the last opened query
function M.resume()
  local session = require("workhorse.session")
  local last_query = session.get_last_query()
  if not last_query then
    vim.notify("Workhorse: No previous query to resume", vim.log.levels.WARN)
    return
  end
  M.open_query(last_query.id, last_query.name)
end

-- Export lualine integration module
M.lualine = require("workhorse.lualine")

return M
