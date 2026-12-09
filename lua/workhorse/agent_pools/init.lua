-- Agent pools screen (:Workhorse agents [pool], <leader>wA): the agents of one pool of the
-- organization, one read-only line each, online ones first:
--
--   Agents · Default                         (header: title, actions, rule; ui/header.lua)
--                                                                  Change pool
--                                                                       Reload
--   ─────────────────────────── ◇ ───────────────────────────
--    build-01  running CI-main 20261208.3 (4m)   last run 3h ago        docker, JAVA_HOME
--    build-02  offline   last run 2d ago                     node   v4.246.1   disabled
--
-- The circle is green online and red offline; the icon before "last run" is the result of the
-- last job the agent finished. On the right (virtual text, drawn for the window's width; the lines
-- never wrap): the custom capabilities (cut first when there is no room, down to 10 columns), the
-- version when it is older than the newest one of the pool, and "disabled" in red. The pool opened is the one given, else the configured default
-- (agent_pools.default), else the one picked last (saved in the session), else one picked from
-- the list. "Change pool" picks another (remembered when no default is configured). <CR> on an
-- agent opens its screen (agent_pools/agent.lua): enabled, custom and system capabilities.
local M = {}

local agents_api = require("workhorse.api.agents")
local builds_api = require("workhorse.api.builds")
local header = require("workhorse.ui.header")
local config = require("workhorse.config")
local session = require("workhorse.session")

local ns = vim.api.nvim_create_namespace("workhorse_agents_list")
-- Right side of the lines (capabilities, outdated version, disabled), drawn for the window width
local right_ns = vim.api.nvim_create_namespace("workhorse_agents_list_right")

M.CIRCLE = "" -- nf-fa-circle

-- Per-buffer state: { pool = { id, name }, agents = { agent }, line_agents = { [lnum] = agent },
-- latest (newest version of the pool), width (the right side was drawn for), header, loading }
local buffers = {}
-- Pools fetched last (completion of :Workhorse agents)
local pools_cache

local function notify(msg, level)
  vim.notify("Workhorse: " .. msg, level or vim.log.levels.INFO)
end

-- Pools -------------------------------------------------------------------------

local function fetch_pools(callback)
  agents_api.list_pools(function(pools, err)
    if pools then
      pools_cache = pools
    end
    callback(pools, err)
  end)
end

--- Names of the pools fetched last, for completion (the first call fetches them for the next)
function M.pool_names()
  if not pools_cache then
    fetch_pools(function() end)
    return {}
  end
  return vim.tbl_map(function(pool)
    return pool.name
  end, pools_cache)
end

local function configured_default()
  local default = (config.get().agent_pools or {}).default
  if default == nil or default == "" then
    return nil
  end
  return default
end

-- The pool of `pools` whose id or name (case aside) is `wanted`
local function find_pool(pools, wanted)
  local text = tostring(wanted)
  for _, pool in ipairs(pools) do
    if tostring(pool.id) == text or pool.name:lower() == text:lower() then
      return pool
    end
  end
end

-- The pool named or numbered `wanted`, from the server: callback(pool); errors are notified
local function lookup_pool(wanted, callback)
  fetch_pools(function(pools, err)
    if not pools then
      return notify("Failed to list the agent pools: " .. tostring(err), vim.log.levels.ERROR)
    end
    local pool = find_pool(pools, wanted)
    if not pool then
      return notify(("No agent pool %s (:Workhorse agents <Tab> lists them)"):format(wanted), vim.log.levels.WARN)
    end
    callback(pool)
  end)
end

-- Remember `pool` as the one to open next, unless the configuration names a default
local function remember(pool)
  if not configured_default() then
    session.save_last_pool(pool)
  end
end

-- Pick a pool: callback(pool), not called when the picker is cancelled
local function pick_pool(callback)
  fetch_pools(function(pools, err)
    if not pools then
      return notify("Failed to list the agent pools: " .. tostring(err), vim.log.levels.ERROR)
    end
    if #pools == 0 then
      return notify("No agent pools in the organization", vim.log.levels.WARN)
    end
    require("workhorse.ui.picker").select(pools, {
      prompt = "Agent pool",
      format_item = function(pool)
        return pool.name .. (pool.hosted and "  (Microsoft-hosted)" or "")
      end,
    }, function(pool)
      remember(pool)
      callback(pool)
    end)
  end)
end

-- The pool to open: `wanted`, the configured default, the last one picked, or one picked now
local function resolve_pool(wanted, callback)
  if wanted then
    return lookup_pool(wanted, function(pool)
      remember(pool)
      callback(pool)
    end)
  end
  local default = configured_default()
  if default then
    return lookup_pool(default, callback)
  end
  local last = session.get_last_pool()
  if type(last) == "table" and last.id then
    return callback({ id = last.id, name = last.name or ("#" .. last.id) })
  end
  pick_pool(callback)
end

--- The pool the screen opens on without asking: the configured default (agent_pools.default),
--- else the one picked last. callback(pool { id, name }), or callback(nil) when there is none (or
--- the configured one is not found); never notifies nor picks. May call back right away
function M.saved_pool(callback)
  local default = configured_default()
  if default then
    local cached = pools_cache and find_pool(pools_cache, default)
    if cached then
      return callback(cached)
    end
    return fetch_pools(function(pools)
      callback(pools and find_pool(pools, default) or nil)
    end)
  end
  local last = session.get_last_pool()
  if type(last) == "table" and last.id then
    return callback({ id = last.id, name = last.name or ("#" .. last.id) })
  end
  callback(nil)
end

-- Lines -------------------------------------------------------------------------

--- What an agent is doing, as chunks: running (pipeline, run, for how long), idle or offline
function M.activity(agent)
  if agent.running then
    local parts = { "running" }
    table.insert(parts, agent.running.definition)
    table.insert(parts, agent.running.run)
    local text = table.concat(vim.tbl_filter(function(p)
      return p ~= nil
    end, parts), " ")
    local took = agent.running.assign_time and builds_api.format_duration(agent.running.assign_time) or ""
    if took ~= "" then
      text = text .. " (" .. took .. ")"
    end
    return { { text, "WorkhorseBuildRunning" } }
  elseif agent.online then
    return { { "idle", "WorkhorseBuildMeta" } }
  end
  return { { "offline", "WorkhorseAgentOffline" } }
end

--- When the agent last finished a job, as chunks: the result's icon, then how long ago
function M.last_run(agent)
  if agent.last and agent.last.finish_time then
    local icon, hl = builds_api.status_icon("completed", agent.last.result)
    return { { icon .. " ", hl }, { "last run " .. builds_api.format_ago(agent.last.finish_time), "WorkhorseBuildDate" } }
  end
  return { { "never ran a job", "WorkhorseBuildMeta" } }
end

-- Numbers of a version ("4.248.0" -> { 4, 248, 0 })
local function version_parts(version)
  local parts = {}
  for n in (version or ""):gmatch("%d+") do
    table.insert(parts, tonumber(n))
  end
  return parts
end

--- Whether version `a` is lower than version `b`
function M.version_lower(a, b)
  local pa, pb = version_parts(a), version_parts(b)
  for i = 1, math.max(#pa, #pb) do
    local x, y = pa[i] or 0, pb[i] or 0
    if x ~= y then
      return x < y
    end
  end
  return false
end

-- The largest version of `agents` (what the others are compared with)
local function latest_version(agents)
  local latest
  for _, agent in ipairs(agents) do
    if agent.version ~= "" and (not latest or M.version_lower(latest, agent.version)) then
      latest = agent.version
    end
  end
  return latest
end

-- Line of an agent, left-aligned: circle, name, what it does, its last run; and its highlights
-- { col, end_col, hl }
local function line_of(agent)
  local text = " " .. M.CIRCLE
  local marks = { { 1, #text, agent.online and "WorkhorseAgentOnline" or "WorkhorseAgentOffline" } }
  local function add(sep, chunks)
    text = text .. sep
    for _, chunk in ipairs(chunks) do
      if chunk[2] and chunk[1] ~= "" then
        table.insert(marks, { #text, #text + #chunk[1], chunk[2] })
      end
      text = text .. chunk[1]
    end
  end
  add(" ", { { agent.name, agent.enabled and "WorkhorseBuildTitle" or "WorkhorseAgentDisabled" } })
  add("  ", M.activity(agent))
  add("  ", M.last_run(agent))
  return text, marks
end

-- `text` cut to `width` display columns (an ellipsis marks the cut)
local function truncate(text, width)
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  if width <= 1 then
    return width == 1 and "…" or ""
  end
  local chars = vim.fn.strchars(text)
  local cut = vim.fn.strcharpart(text, 0, width - 1)
  while chars > 0 and vim.fn.strdisplaywidth(cut) > width - 1 do
    chars = chars - 1
    cut = vim.fn.strcharpart(text, 0, chars)
  end
  return cut .. "…"
end

-- Fewest columns the capabilities keep when there are any
local MIN_CAPABILITIES = 10
-- Columns between the line's text and the right side, and between the right side's parts
local GAP = 3

-- Names of the custom capabilities of an agent, sorted (case aside)
local function capability_names(agent)
  local names = vim.tbl_keys(agent.user_capabilities or {})
  table.sort(names, function(a, b)
    return a:lower() < b:lower()
  end)
  return names
end

-- Right side of an agent's line (virtual text), for a window `width` columns wide whose line
-- takes `used` columns: its custom capabilities (trimmed first, down to MIN_CAPABILITIES), its
-- version when it is older than `latest`, and "disabled"
local function right_side(agent, latest, used, width)
  local fixed = {}
  if latest and agent.version ~= "" and M.version_lower(agent.version, latest) then
    table.insert(fixed, { "v" .. agent.version, "WorkhorseAgentOutdated" })
  end
  if not agent.enabled then
    table.insert(fixed, { "disabled", "WorkhorseAgentDisabledTag" })
  end
  local names = capability_names(agent)
  local chunks = {}
  if #names > 0 then
    local fixed_width = 0
    for _, chunk in ipairs(fixed) do
      fixed_width = fixed_width + vim.fn.strdisplaywidth(chunk[1]) + GAP
    end
    local room = math.max(width - used - GAP - fixed_width, MIN_CAPABILITIES)
    table.insert(chunks, { truncate(table.concat(names, ", "), room), "WorkhorseAgentCapabilities" })
  end
  for _, chunk in ipairs(fixed) do
    if #chunks > 0 then
      table.insert(chunks, { string.rep(" ", GAP) })
    end
    table.insert(chunks, chunk)
  end
  return chunks
end

-- Online agents first, then by name
local function sort(agents)
  table.sort(agents, function(a, b)
    if a.online ~= b.online then
      return a.online
    end
    return a.name:lower() < b.name:lower()
  end)
end

-- Buffer ------------------------------------------------------------------------

-- Replace the content of the (read-only) buffer
local function set_lines(bufnr, lines)
  vim.bo[bufnr].modifiable = true
  local undolevels = vim.bo[bufnr].undolevels
  vim.bo[bufnr].undolevels = -1
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].undolevels = undolevels
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].modified = false
end

local function make_header(pool, agents)
  local title = "Agents · " .. pool.name
  if agents then
    local online, running = 0, 0
    for _, agent in ipairs(agents) do
      online = online + (agent.online and 1 or 0)
      running = running + (agent.running and 1 or 0)
    end
    title = ("%s   %d agent%s, %d online, %d running"):format(title, #agents, #agents == 1 and "" or "s", online,
      running)
  end
  return header.new(title, nil, {
    { "\u{f0ec} Change pool", function(bufnr) -- nf-fa-exchange
      M.change_pool(bufnr)
    end, "WorkhorseBuildMeta" },
    { "\u{f021} Reload", function(bufnr) -- nf-fa-refresh
      M.refresh(bufnr)
    end, "WorkhorseBuildMeta" },
  })
end

local function set_header(bufnr, pool, agents)
  local state = buffers[bufnr]
  state.header = make_header(pool, agents)
  header.attach(bufnr, state.header)
end

-- The right side of every agent line, for the width of the narrowest window showing the buffer
-- (drawn again when it changes)
local function draw_right(bufnr)
  local state = buffers[bufnr]
  if not (state and state.line_agents) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, right_ns, 0, -1)
  local width = header.width(bufnr)
  state.width = width
  for lnum, agent in pairs(state.line_agents) do
    local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
    local chunks = right_side(agent, state.latest, vim.fn.strdisplaywidth(line), width)
    if #chunks > 0 then
      vim.api.nvim_buf_set_extmark(bufnr, right_ns, lnum - 1, 0, { virt_text = chunks, virt_text_pos = "right_align" })
    end
  end
end

-- Fetch the agents of the buffer's pool and render them (hard: from scratch, cursor on the first)
local function load(bufnr, hard)
  local state = buffers[bufnr]
  local pool = state.pool
  state.loading = true
  if hard then
    set_header(bufnr, pool)
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    vim.api.nvim_buf_clear_namespace(bufnr, right_ns, 0, -1)
    state.line_agents = {}
    set_lines(bufnr, header.with(state.header, { "  Loading agents..." }))
  end
  agents_api.list_agents(pool.id, function(agents, err)
    if not buffers[bufnr] or not vim.api.nvim_buf_is_valid(bufnr) or state.pool ~= pool then
      return
    end
    state.loading = false
    if not agents then
      notify("Failed to list the agents of " .. pool.name .. ": " .. tostring(err), vim.log.levels.ERROR)
      if hard then
        set_lines(bufnr, header.with(state.header, { "  Failed to load the agents (<leader>R retries)" }))
      end
      return
    end
    sort(agents)
    state.agents = agents
    state.latest = latest_version(agents)
    local lines, marks = {}, {}
    for i, agent in ipairs(agents) do
      lines[i], marks[i] = line_of(agent)
    end
    local cursor = vim.api.nvim_get_current_buf() == bufnr and vim.api.nvim_win_get_cursor(0)
    set_header(bufnr, pool, agents)
    set_lines(bufnr, header.with(state.header, #lines > 0 and lines or { "  No agents in this pool" }))
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    local size = state.header.size
    state.line_agents = {}
    for i, agent in ipairs(agents) do
      state.line_agents[size + i] = agent
      for _, mark in ipairs(marks[i]) do
        vim.api.nvim_buf_set_extmark(bufnr, ns, size + i - 1, mark[1], { end_col = mark[2], hl_group = mark[3] })
      end
    end
    draw_right(bufnr)
    if cursor and not hard then
      pcall(vim.api.nvim_win_set_cursor, 0, cursor)
    else
      header.focus_content(bufnr)
    end
  end)
end

local function current_agent(bufnr)
  local state = buffers[bufnr]
  return state and state.line_agents and state.line_agents[vim.api.nvim_win_get_cursor(0)[1]]
end

-- Jump to an agent picked from the list, matched by its name, what it does and its custom
-- capabilities (typing a capability's name keeps the agents that have it)
local function search(bufnr)
  local state = buffers[bufnr]
  if not state.agents or #state.agents == 0 then
    return notify("No agents to search", vim.log.levels.WARN)
  end
  require("workhorse.ui.picker").select(state.agents, {
    prompt = "Agents of " .. state.pool.name,
    format_item = function(agent)
      local text = agent.name .. "  " .. M.activity(agent)[1][1]
      local names = capability_names(agent)
      if #names > 0 then
        text = text .. "  [" .. table.concat(names, ", ") .. "]"
      end
      return text
    end,
  }, function(agent)
    for lnum, a in pairs(state.line_agents) do
      if a == agent then
        local win = vim.fn.win_findbuf(bufnr)[1]
        if win then
          vim.api.nvim_set_current_win(win)
          vim.api.nvim_win_set_cursor(win, { lnum, 0 })
        end
        return
      end
    end
  end)
end

local function setup_keymaps(bufnr)
  local function map(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = bufnr, silent = true, desc = "Workhorse: " .. desc })
  end
  map("<leader>R", function()
    M.refresh(bufnr)
  end, "reload the agents")
  map("<CR>", function()
    local action = header.action(bufnr, vim.api.nvim_win_get_cursor(0)[1])
    if action then
      return action(bufnr)
    end
    local agent = current_agent(bufnr)
    if not agent then
      return notify("No agent on this line", vim.log.levels.WARN)
    end
    require("workhorse.agent_pools.agent").open(buffers[bufnr].pool, agent)
  end, "open the enabled flag and the capabilities of the agent (or the header action)")
  map("<M-/>", function()
    search(bufnr)
  end, "search the agents")
  local function open_web()
    local agent = current_agent(bufnr)
    require("workhorse.builds").open_url(agents_api.web_url(buffers[bufnr].pool.id, agent and agent.id))
  end
  map("gw", open_web, "open the pool (or the agent) in the browser")
  map("gb", open_web, "open the pool (or the agent) in the browser")
  require("workhorse.builds").map_yank(bufnr, open_web, "the pool (or the agent)")
end

local function list_buffer()
  for bufnr in pairs(buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      return bufnr
    end
  end
end

local function create()
  local bufnr = vim.api.nvim_create_buf(true, false)
  pcall(vim.api.nvim_buf_set_name, bufnr, "Workhorse|agents")
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].filetype = "workhorse-agents"
  buffers[bufnr] = {}
  setup_keymaps(bufnr)
  local group = vim.api.nvim_create_augroup("workhorse_agents_" .. bufnr, { clear = true })
  -- Like the other lists, the lines never wrap: the right side is cut to fit instead
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    buffer = bufnr,
    callback = function()
      vim.api.nvim_set_option_value("wrap", false, { scope = "local", win = vim.api.nvim_get_current_win() })
      draw_right(bufnr)
    end,
  })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = group,
    callback = function()
      local state = buffers[bufnr]
      if state and vim.api.nvim_buf_is_valid(bufnr) and #vim.fn.win_findbuf(bufnr) > 0
        and header.width(bufnr) ~= state.width then
        draw_right(bufnr)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    once = true,
    callback = function()
      buffers[bufnr] = nil
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
  return bufnr
end

-- Show the agents of `pool` in the current window (the screen's buffer, created once)
local function show_pool(pool)
  local bufnr = list_buffer() or create()
  if vim.api.nvim_get_current_buf() ~= bufnr then
    vim.api.nvim_win_set_buf(0, bufnr)
  end
  local state = buffers[bufnr]
  local same = state.pool and state.pool.id == pool.id
  state.pool = pool
  load(bufnr, not same)
  return bufnr
end

--- Open the agents of a pool: `wanted` (a name or an id), else the configured default, else the
--- one picked last, else one picked now
function M.open(wanted)
  resolve_pool(wanted, show_pool)
end

--- Back to the list from an agent's screen: the list as it is, or the agents of `pool` when it
--- is gone
function M.show(pool)
  local bufnr = list_buffer()
  if bufnr and buffers[bufnr].pool then
    vim.api.nvim_win_set_buf(0, bufnr)
    return bufnr
  end
  return show_pool(pool)
end

--- Pick another pool for the screen `bufnr` (default: current)
function M.change_pool(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  pick_pool(function(pool)
    if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_get_current_buf() ~= bufnr then
      local win = vim.fn.win_findbuf(bufnr)[1]
      if win then
        vim.api.nvim_set_current_win(win)
      end
    end
    show_pool(pool)
  end)
end

--- Reload the agents; false when `bufnr` (default: current) is not the agent pools screen
function M.refresh(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = buffers[bufnr]
  if not state then
    return false
  end
  if state.pool then
    load(bufnr)
  end
  return true
end

--- An agent of `pool_id` changed on its screen: reload the list when it shows that pool
function M.changed(pool_id)
  for bufnr, state in pairs(buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) and state.pool and state.pool.id == pool_id then
      load(bufnr)
    end
  end
end

return M
