local M = {}

local builds_api = require("workhorse.api.builds")
local releases_api = require("workhorse.api.releases")
local live_logs = require("workhorse.api.live_logs")
local render = require("workhorse.builds.render")
local cache = require("workhorse.cache")
local config = require("workhorse.config")
local pinned = require("workhorse.ui.pinned")

-- Per-buffer view state: { key, kind, ctx, items, timer, loading }
local views = {}
-- View key -> bufnr, so reopening a level reuses its buffer
local buffers_by_key = {}

local loaders = {}

-- The API of a pipeline or run id: release pipelines and their releases ("release:<id>",
-- api/releases.lua) answer the same calls as the build ones
local function api_for(id)
  return releases_api.owns(id) and releases_api or builds_api
end

-- Live watching mode (global): "off"; "completed", the run tree and log views follow the latest
-- step with an uploaded log; "streaming", they also follow (and open) the running step, its lines
-- pushed by the live feed (api/live_logs.lua)
local MODES = { "off", "completed", "streaming" }
local MODE_LABELS = { off = "off", completed = "completed steps", streaming = "streaming" }
local live_mode = "off"

local function live()
  return live_mode ~= "off"
end

local function streaming()
  return live_mode == "streaming"
end

-- A step whose log view opens in the current mode (a running one only while streaming)
local function openable(step)
  return builds_api.has_log_view(step, streaming())
end

-- Live console lines of a log view (defined with the log view)
local stop_live_feed, update_live_feed

-- Register the URL goes to instead of the browser, while a gy (or <leader>gy) runs its gb action
local yank_register = nil

-- Opens the URL in the browser (true), or only yanks it while a yank_url runs (false)
function M.open_url(url)
  if not url then
    vim.notify("Workhorse: No URL for this line", vim.log.levels.WARN)
    return false
  end
  if yank_register == "+" then
    if not pcall(vim.fn.setreg, "+", url) then
      vim.notify("Workhorse: No clipboard available", vim.log.levels.ERROR)
    else
      vim.notify("Workhorse: Copied " .. url .. " to the clipboard", vim.log.levels.INFO)
    end
    return false
  end
  -- Also yanked, to paste it elsewhere: writing the unnamed register fills "0, like a yank
  vim.fn.setreg('"', url)
  if yank_register then
    vim.notify("Workhorse: Yanked " .. url, vim.log.levels.INFO)
    return false
  end
  if vim.ui.open then
    vim.ui.open(url)
  else
    local cmd = vim.fn.has("mac") == 1 and "open" or "xdg-open"
    vim.fn.jobstart({ cmd, url }, { detach = true })
  end
  return true
end
local open_url = M.open_url

-- Runs a gb action (which opens its URL synchronously) yanking the URL into the register
-- ("0 or "+) instead of opening it
function M.yank_url(register, action)
  yank_register = register
  local ok, err = pcall(action)
  yank_register = nil
  if not ok then
    error(err, 0)
  end
end

-- gy yanks the URL gb opens into "0, <leader>gy copies it to the clipboard ("+)
function M.map_yank(bufnr, action, what)
  vim.keymap.set("n", "gy", function()
    M.yank_url("0", action)
  end, { buffer = bufnr, silent = true, desc = "Workhorse: yank the URL of " .. what })
  vim.keymap.set("n", "<leader>gy", function()
    M.yank_url("+", action)
  end, { buffer = bufnr, silent = true, desc = "Workhorse: copy the URL of " .. what .. " to the clipboard" })
end

-- Web page of a pipeline definition (its runs list on Azure DevOps)
function M.definition_url(definition_id)
  local cfg = config.get()
  if not definition_id or not cfg.server_url then
    return nil
  end
  if releases_api.owns(definition_id) then
    return releases_api.definition_url(definition_id)
  end
  return cfg.server_url .. "/" .. cfg.project .. "/_build?definitionId=" .. definition_id
end

function M.open_definition_in_browser(definition_id)
  open_url(M.definition_url(definition_id))
end

-- Identity of a line's item, used to keep the cursor on the same record across re-renders
local function item_key(item)
  if not item then
    return nil
  end
  return item.run and item.run.id or (item.record and item.record.id)
end

local function windows_of(bufnr)
  return vim.fn.win_findbuf(bufnr)
end

-- Width available for a view's lines (used to trim titles and size the separator).
-- Remembered on the view so a resize only re-renders when the width really changed.
local function view_width(bufnr)
  local win = windows_of(bufnr)[1]
  local width = vim.o.columns
  if win then
    -- The text area: without the number column, should the window show one
    local info = vim.fn.getwininfo(win)[1]
    width = vim.api.nvim_win_get_width(win) - (info and info.textoff or 0)
  end
  if views[bufnr] then
    views[bufnr].width = width
  end
  return width
end

-- Put the cursor of the current window on the line whose item has `key`
local function focus_key(bufnr, key)
  local state = views[bufnr]
  for lnum, item in pairs(state and state.items or {}) do
    if item.kind ~= "nav" and item_key(item) == key then
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      return true
    end
  end
  return false
end

-- Pinned header ---------------------------------------------------------------

-- Every view starts with its header (pipeline > run > stage > job > step), frozen at the top
-- of the window while the view scrolls (ui/pinned.lua). It ends at its rule (`views[bufnr].rule`).
local function update_pinned(bufnr, view)
  views[bufnr].rule = view.rule
  pinned.refresh(bufnr)
end

-- Build windows have no sign or fold column, leaving the width to the content
vim.api.nvim_create_autocmd("BufWinEnter", {
  group = vim.api.nvim_create_augroup("workhorse_builds_gutter", { clear = true }),
  callback = function(args)
    if views[args.buf] then
      local win = vim.api.nvim_get_current_win()
      vim.api.nvim_set_option_value("signcolumn", "no", { scope = "local", win = win })
      vim.api.nvim_set_option_value("foldcolumn", "0", { scope = "local", win = win })
    end
  end,
})

local function apply_view(bufnr, view)
  local state = views[bufnr]
  -- A pending focus (set when navigating here) wins over the remembered position
  local focus = state.focus_key
  state.focus_key = nil
  -- Remember what each window showing this buffer was on
  local cursors = {}
  for _, win in ipairs(windows_of(bufnr)) do
    local lnum = vim.api.nvim_win_get_cursor(win)[1]
    cursors[win] = { lnum = lnum, key = focus or item_key(state.items and state.items[lnum]) }
  end

  render.apply(bufnr, view)
  state.items = view.items
  update_pinned(bufnr, view)

  for win, pos in pairs(cursors) do
    local target = pos.lnum
    if pos.key then
      for lnum, item in pairs(view.items) do
        if item.kind ~= "nav" and item_key(item) == pos.key then
          target = lnum
          break
        end
      end
    elseif not state.cursor_placed then
      -- First render: start on the first line below the header
      target = math.huge
      for lnum, item in pairs(view.items) do
        if item.kind ~= "nav" then
          target = math.min(target, lnum)
        end
      end
      if target == math.huge then
        target = 1
      end
    end
    target = math.min(target, vim.api.nvim_buf_line_count(bufnr))
    vim.api.nvim_win_set_cursor(win, { target, 0 })
  end
  state.cursor_placed = true
end

-- Timeline of a run, served from cache once the run has completed. A completed release can still
-- deploy a stage: its key holds its last change (its finish_time), so a change misses the cache
local function fetch_timeline(run, callback, opts)
  local key = "build_timeline:" .. run.id .. (run.release and ("@" .. tostring(run.finish_time)) or "")
  local cached = cache.get(key)
  if cached then
    callback(cached)
    return
  end
  api_for(run.id).get_timeline(run.id, function(records, err)
    if records and builds_api.is_completed(run.status) then
      cache.set(key, records)
    end
    callback(records, err)
  end, opts)
end

local function stop_timer(state)
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
end

-- Keep refreshing the view while `running` is true; stop once it reports done
local function set_polling(bufnr, running)
  local state = views[bufnr]
  if not state then
    return
  end
  if not running then
    stop_timer(state)
    return
  end
  if state.timer then
    return
  end
  local opts = config.get().builds
  local interval = (live() and state.kind ~= "runs") and opts.live_interval or opts.refresh_interval
  state.timer = (vim.uv or vim.loop).new_timer()
  state.timer:start(interval, interval, vim.schedule_wrap(function()
    -- Skip ticks while hidden or mid-request; the timer resumes when visible again
    if not views[bufnr] or state.loading or #windows_of(bufnr) == 0 then
      return
    end
    loaders[state.kind](bufnr, { polling = true })
  end))
end

-- Run a loader step, tracking in-flight state so polling never overlaps
local function begin(bufnr)
  local state = views[bufnr]
  if not state or state.loading then
    return nil
  end
  state.loading = true
  return state
end

local function finish(bufnr)
  if views[bufnr] then
    views[bufnr].loading = false
  end
  return vim.api.nvim_buf_is_valid(bufnr) and views[bufnr] ~= nil
end

local function load_error(bufnr, what, err, opts)
  if not finish(bufnr) then
    return
  end
  if not (opts and opts.polling) then
    vim.notify("Workhorse: Failed to load " .. what .. ": " .. (err or "unknown error"), vim.log.levels.ERROR)
  end
end

-- Live watching -------------------------------------------------------------

-- Step to follow: the first one to fail (cleanup steps keep running after it),
-- otherwise the step with a log that started last (the running one, or the last to finish)
local function step_to_follow(records)
  local latest, latest_job, failed, failed_job
  for _, stage in ipairs(builds_api.stages(records)) do
    for _, job in ipairs(builds_api.jobs_of_stage(records, stage)) do
      for _, step in ipairs(builds_api.steps_of_job(records, job)) do
        -- ISO timestamps compare as strings; on ties the later step in order wins
        if openable(step) and (not latest or (step.startTime or "") >= (latest.startTime or "")) then
          latest, latest_job = step, job
        end
        -- The earliest failure wins; on ties the earlier step in order wins
        if step.log and step.result == "failed"
          and (not failed or (step.finishTime or "") < (failed.finishTime or "")) then
          failed, failed_job = step, job
        end
      end
    end
  end
  if failed then
    return failed_job, failed
  end
  return latest_job, latest
end

-- Switch the window showing `bufnr` to the followed step's log, unless it already
-- shows it. Returns true when it switched.
local function follow_latest(bufnr, records)
  local state = views[bufnr]
  local win = windows_of(bufnr)[1]
  local job, step = step_to_follow(records)
  if not win or not step or (state.kind == "log" and state.ctx.step.id == step.id) then
    return false
  end
  local run = state.ctx.run
  vim.api.nvim_win_call(win, function()
    M.open_log(run, job, step)
  end)
  return true
end

local function succeeded(run)
  return builds_api.is_completed(run.status) and run.result == "succeeded"
end

-- A run that succeeded ends live watching on its run tree, not its last log: the step worth
-- reading differs from pipeline to pipeline. The window showing log view `bufnr` switches to the
-- run tree, on the step it was following. Returns true when it switched.
local function show_succeeded(bufnr)
  local ctx = views[bufnr].ctx
  local win = windows_of(bufnr)[1]
  if not win then
    return false
  end
  vim.notify("Workhorse: Run #" .. (ctx.run.build_number or ctx.run.id) .. " succeeded", vim.log.levels.INFO)
  vim.api.nvim_win_call(win, function()
    M.open_run(ctx.run, ctx.step.id)
  end)
  return true
end

-- Runs view -----------------------------------------------------------------

-- Line of a run in the rendered runs view
local function run_line(state, run_id)
  for lnum, item in pairs(state.items or {}) do
    if item.kind == "run" and item.run.id == run_id then
      return lnum
    end
  end
end

-- Redraws the current view from the data it holds (defined with the resize handling)
local rerender

-- Fetch the commit titles `runs` miss, then redraw the view with them
local function load_commit_titles(bufnr, runs)
  builds_api.fetch_commit_titles(runs, function()
    if views[bufnr] and vim.api.nvim_buf_is_valid(bufnr) then
      rerender(bufnr)
    end
  end)
end

-- Render the runs list from ctx.runs, with the duration of each run and the stage pips already known
local function render_runs(bufnr)
  local state = views[bufnr]
  local ctx = state.ctx
  local name = ctx.definition_name or ("Pipeline " .. ctx.definition_id)
  local more = ctx.loading_more and "loading" or ctx.more
  apply_view(bufnr, render.render_runs(name, ctx.runs, view_width(bufnr), ctx.pips, ctx.machines,
    ctx.repo_pipelines ~= nil, more, releases_api.owns(ctx.definition_id)))
  load_commit_titles(bufnr, ctx.runs)
  for lnum, item in pairs(state.items or {}) do
    if item.kind == "run" then
      local id = item.run.id
      render.set_pips(bufnr, lnum, render.run_list_virt(item.run, view_width(bufnr), ctx.pips[id], ctx.machines[id]))
    end
  end
end

-- Fill stage pips for each run, at most `max_concurrent` timelines in flight.
-- Pips are kept per run id in ctx.pips (the machines of the running jobs, or of every job once the
-- run completed, in ctx.machines), so
-- re-renders (e.g. on resize) restore them.
-- Completed runs come from the cache, so reloads only hit the API for running ones.
local function load_pips(bufnr)
  local ctx = views[bufnr].ctx
  local runs = ctx.runs
  local queue = vim.list_slice(runs)

  local in_flight = 0
  local function next_request()
    while in_flight < config.get().builds.max_concurrent and #queue > 0 do
      local run = table.remove(queue, 1)
      in_flight = in_flight + 1
      fetch_timeline(run, function(records)
        in_flight = in_flight - 1
        local state = views[bufnr]
        -- Stop once a newer runs list replaced the one this queue was built from
        if not state or state.ctx.runs ~= runs then
          return
        end
        if records then
          ctx.pips[run.id] = render.stage_pips(records)
          ctx.machines[run.id] = builds_api.run_machines(run, records)
          local lnum = run_line(state, run.id)
          if lnum then
            render.set_run_pips(bufnr, lnum, run, state.width or view_width(bufnr), ctx.pips[run.id],
              ctx.machines[run.id])
          end
        end
        next_request()
      end, { silent = true })
    end
  end
  next_request()
end

-- A pipeline of the repository Neovim is in offers, in its runs header, the picker of that
-- repository's pipelines (the one of <leader>wb) when it has other (visible) ones: ctx.repo_pipelines
local function load_repo_pipelines(bufnr)
  local ctx = views[bufnr].ctx
  local repos = require("workhorse.repos")
  repos.current(function(repo, cache)
    local state = views[bufnr]
    if not repo or not state or state.ctx ~= ctx or not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    local all = repos.pipelines_of(cache, repo)
    local own, others = false, false
    for _, d in ipairs(all) do
      own = own or d.id == ctx.definition_id
    end
    local definitions = repos.visible(cache, all)
    for _, d in ipairs(definitions) do
      others = others or d.id ~= ctx.definition_id
    end
    if own and others then
      ctx.repo_pipelines = { repo = repo, definitions = definitions }
      rerender(bufnr)
    end
  end)
end

loaders.runs = function(bufnr, opts)
  local state = begin(bufnr)
  if not state then
    return
  end
  local ctx = state.ctx
  -- Runs listed: builds.top, grown by the "Load more builds..." line (ctx.top)
  local top = ctx.top or config.get().builds.top
  api_for(ctx.definition_id).list_runs(ctx.definition_id, function(runs, err)
    if err or not runs then
      if ctx.loading_more then
        -- The list stays as it was, and so does its size
        ctx.top, ctx.loading_more = ctx.loading_more.top, nil
        if state.items then
          render_runs(bufnr)
        end
      end
      return load_error(bufnr, "runs", err, opts)
    end
    if not finish(bufnr) then
      return
    end
    -- More were asked for while this request was in flight (a refresh): ask again for them
    if (ctx.top or config.get().builds.top) ~= top then
      return loaders.runs(bufnr, opts)
    end
    local loaded_more = ctx.loading_more
    ctx.loading_more = nil
    -- A full page: older runs may be left out
    ctx.more = #runs >= top
    local previous = state.items
    if not ctx.definition_name and runs[1] then
      ctx.definition_name = runs[1].definition_name
    end
    if not previous then
      require("workhorse.session").save_last_build(ctx.definition_id, ctx.definition_name)
      if not releases_api.owns(ctx.definition_id) then
        load_repo_pipelines(bufnr)
      end
    end
    ctx.runs = runs
    ctx.pips = ctx.pips or {}
    ctx.machines = ctx.machines or {}
    render_runs(bufnr)
    load_pips(bufnr)

    local any_running = false
    for _, run in ipairs(runs) do
      if not builds_api.is_completed(run.status) then
        any_running = true
      end
    end
    set_polling(bufnr, any_running)
    if opts and opts.polling then
      return
    end
    if loaded_more then
      local added = #runs - loaded_more.count
      vim.notify(added > 0 and ("Workhorse: Loaded %d more runs"):format(added) or "Workhorse: No more runs",
        vim.log.levels.INFO)
    elseif opts and opts.polling then
      return
    elseif not previous then
      vim.notify("Workhorse: Loaded " .. #runs .. " runs", vim.log.levels.INFO)
    end
  end, { top = top, silent = opts and opts.polling })
end

--- Load `count` older runs on the runs list `bufnr` (its "Load more builds..." line). The whole list
--- is fetched again, larger, so the refreshes of the running ones keep it at that size
function M.load_more(bufnr, count)
  local state = views[bufnr]
  local ctx = state and state.kind == "runs" and state.ctx
  if not ctx or not ctx.runs or ctx.loading_more then
    return
  end
  local top = ctx.top or config.get().builds.top
  ctx.loading_more = { top = top, count = #ctx.runs }
  ctx.top = top + count
  render_runs(bufnr)
  -- Busy with a refresh: that one asks again for the larger list once it is back
  loaders.runs(bufnr)
end

--- Ask how many older runs to load (prefilled with builds.load_more), then load them
function M.ask_load_more(bufnr)
  local state = views[bufnr]
  if not (state and state.ctx.runs) or state.ctx.loading_more then
    return
  end
  vim.ui.input({
    prompt = "Load how many more builds? ",
    default = tostring(config.get().builds.load_more),
  }, function(input)
    if input == nil or vim.trim(input) == "" then
      return
    end
    local count = tonumber(vim.trim(input))
    if not count or count < 1 or count % 1 ~= 0 then
      return vim.notify("Workhorse: Not a number of builds: " .. input, vim.log.levels.ERROR)
    end
    M.load_more(bufnr, count)
  end)
end

-- Stages/jobs view ------------------------------------------------------------

-- Refresh ctx.run (status/result change while running), then the timeline
local function load_run_and_timeline(bufnr, opts, on_loaded)
  local state = begin(bufnr)
  if not state then
    return
  end
  local ctx = state.ctx
  local silent = opts and opts.polling and { silent = true } or nil

  local function with_run(run)
    ctx.run = run
    fetch_timeline(run, function(records, err)
      if err or not records then
        return load_error(bufnr, "timeline", err, opts)
      end
      if not finish(bufnr) then
        return
      end
      on_loaded(run, records)
      set_polling(bufnr, not builds_api.is_completed(run.status))
    end, silent)
  end

  -- A completed release may deploy again: it is fetched anyway
  if builds_api.is_completed(ctx.run.status) and not ctx.run.release then
    with_run(ctx.run)
  else
    api_for(ctx.run.id).get_build(ctx.run.id, function(run, err)
      if err or not run then
        return load_error(bufnr, "run", err, opts)
      end
      with_run(run)
    end, silent)
  end
end

-- Re-render the run tree from the timeline already in ctx (no request)
local function render_tree(bufnr)
  local ctx = views[bufnr].ctx
  apply_view(bufnr, render.render_stages(ctx.run, ctx.records, view_width(bufnr), ctx.expanded, live_mode))
  load_commit_titles(bufnr, { ctx.run })
end

-- Expand every ancestor of the record about to be focused, so it is visible
local function reveal(ctx, records, id)
  local record = id and builds_api.find(records, id)
  while record and record.parentId do
    ctx.expanded[record.parentId] = true
    record = builds_api.find(records, record.parentId)
  end
end

loaders.stages = function(bufnr, opts)
  load_run_and_timeline(bufnr, opts, function(run, records)
    local state = views[bufnr]
    -- Each stage shows up expanded to its jobs (steps stay folded), also one that appears later
    -- (a queued run's timeline starts empty); later loads keep what was opened or closed since
    local ctx = state.ctx
    ctx.seen_stages = ctx.seen_stages or {}
    for _, stage in ipairs(builds_api.stages(records)) do
      if not ctx.seen_stages[stage.id] then
        ctx.seen_stages[stage.id] = true
        ctx.expanded[stage.id] = true
      end
    end
    state.ctx.records = records
    -- Opening a running build with live watching on jumps straight to its latest log; a run
    -- that succeeded stays on its tree
    local follow_now = state.ctx.follow_once
    state.ctx.follow_once = nil
    if live() and ((opts and opts.polling) or follow_now) and not succeeded(run) and follow_latest(bufnr, records) then
      return
    end
    reveal(state.ctx, records, state.focus_key)
    render_tree(bufnr)
  end)
end

-- Expand or collapse the level below a stage/job line
local function toggle(bufnr, item)
  local ctx = views[bufnr].ctx
  if not item.has_children or not ctx.records then
    return
  end
  ctx.expanded[item.record.id] = not ctx.expanded[item.record.id] or nil
  render_tree(bufnr)
end

-- Log view ------------------------------------------------------------------

local function render_header(bufnr)
  local state = views[bufnr]
  local ctx = state.ctx
  local width = view_width(bufnr)
  local stage = ctx.stage or ctx.job
  local header = render.render_log_header(ctx.run, stage, ctx.job, ctx.step, width, live_mode, ctx.awaiting_permission)
  render.replace(bufnr, header, 0, state.head_count)
  state.head_count = #header.lines
  state.items = header.items
  -- The header may have changed height (e.g. the Cancel line went away)
  update_pinned(bufnr, header)
  load_commit_titles(bufnr, { ctx.run })
end

-- A finished step's log keeps polling only until the run itself completes, so
-- the header picks up its final status (and live watching the next step)
local function keep_polling(bufnr, done)
  return not done or not builds_api.is_completed(views[bufnr].ctx.run.status)
end

-- Refresh ctx.run while it is still going; its status lags behind the timeline
-- (e.g. a cancelled run stays "cancelling" after its last step finished)
local function refresh_run(bufnr, opts, callback)
  local ctx = views[bufnr].ctx
  if builds_api.is_completed(ctx.run.status) then
    return callback()
  end
  api_for(ctx.run.id).get_build(ctx.run.id, function(run)
    if run and views[bufnr] then
      views[bufnr].ctx.run = run
    end
    callback()
  end, { silent = opts and opts.polling })
end

-- Console lines pushed while the step runs (the "streaming" live watching mode), shown until its log is
-- uploaded: the logs API serves a step's log only once it finished. ctx.live_count counts them.
local function on_live_lines(bufnr, lines)
  local state = views[bufnr]
  if not state or not vim.api.nvim_buf_is_valid(bufnr) or #lines == 0 then
    return
  end
  local ctx = state.ctx
  -- The uploaded log is shown: it has these lines, or will once the step finishes
  if ctx.loaded > 0 then
    return
  end
  local first = (ctx.live_count or 0) == 0
  local last = vim.api.nvim_buf_line_count(bufnr)
  local following = {}
  for _, win in ipairs(windows_of(bufnr)) do
    -- The first lines replace "Waiting for log...": live watching goes to their tail
    following[win] = (first and live()) or vim.api.nvim_win_get_cursor(win)[1] >= last
  end
  local view = render.render_log(lines)
  if first then
    render.replace(bufnr, view, state.head_count, -1)
  else
    render.append(bufnr, view)
  end
  ctx.live_count = (ctx.live_count or 0) + #lines
  local new_last = vim.api.nvim_buf_line_count(bufnr)
  for win, follow in pairs(following) do
    if follow then
      vim.api.nvim_win_set_cursor(win, { new_last, 0 })
    end
  end
end

function stop_live_feed(state)
  if state.unsubscribe_live then
    state.unsubscribe_live()
    state.unsubscribe_live = nil
  end
end

-- Listen to the console lines of the step of log view `bufnr` while it runs
function update_live_feed(bufnr)
  local state = views[bufnr]
  local ctx = state.ctx
  -- Releases have no live feed: their logs are only polled
  local wanted = streaming() and not ctx.step_done and not ctx.run.release
    and not builds_api.is_completed(ctx.run.status)
  if wanted and not state.unsubscribe_live then
    state.unsubscribe_live = live_logs.subscribe(ctx.run, ctx.step.id, function(lines)
      on_live_lines(bufnr, lines)
    end)
  elseif not wanted then
    stop_live_feed(state)
  end
end

-- Fetch only the lines past what is already shown, following the tail when the
-- cursor sits on the last line. The header is redrawn with every batch.
local function append_log(bufnr, opts, done)
  local state = views[bufnr]
  local ctx = state.ctx
  -- A running step has no log yet (its lines stream from the live feed): only the header changes
  if not ctx.log_id then
    if not finish(bufnr) then
      return
    end
    render_header(bufnr)
    if (ctx.live_count or 0) == 0 then
      render.replace(bufnr, render.render_log({ done and "(empty log)" or "Waiting for log..." }), state.head_count, -1)
    end
    set_polling(bufnr, keep_polling(bufnr, done))
    return
  end
  api_for(ctx.run.id).get_log(ctx.run.id, ctx.log_id, function(lines, err)
    if not finish(bufnr) then
      return
    end
    if err or not lines then
      -- Logs of a running step may not be uploaded yet; keep polling quietly
      if not (opts and opts.polling) and done then
        vim.notify("Workhorse: Failed to load log: " .. (err or "unknown error"), vim.log.levels.ERROR)
      end
      set_polling(bufnr, keep_polling(bufnr, done))
      return
    end

    local following = {}
    local last = vim.api.nvim_buf_line_count(bufnr)
    for _, win in ipairs(windows_of(bufnr)) do
      following[win] = vim.api.nvim_win_get_cursor(win)[1] >= last
    end

    render_header(bufnr)
    if #lines > 0 then
      if ctx.loaded == 0 then
        local streamed = (ctx.live_count or 0) > 0
        local cursors = {}
        for _, win in ipairs(windows_of(bufnr)) do
          cursors[win] = vim.api.nvim_win_get_cursor(win)[1]
        end
        -- The uploaded log replaces the lines streamed while the step ran (it holds them all)
        render.replace(bufnr, render.render_log(lines), state.head_count, -1)
        ctx.live_count = 0
        local new_last = vim.api.nvim_buf_line_count(bufnr)
        for win, cursor in pairs(cursors) do
          local target
          if streamed then
            -- Readers of the streamed lines keep their place, or the tail they were following
            target = following[win] and new_last or math.min(cursor, new_last)
          else
            -- Live watching starts on the tail (and keeps following it); otherwise on the first log line
            target = live() and new_last or state.head_count + 1
          end
          vim.api.nvim_win_set_cursor(win, { target, 0 })
        end
      else
        render.append(bufnr, render.render_log(lines))
      end
      ctx.loaded = ctx.loaded + #lines
      local new_last = vim.api.nvim_buf_line_count(bufnr)
      for win, follow in pairs(following) do
        if follow and ctx.loaded > #lines then
          vim.api.nvim_win_set_cursor(win, { new_last, 0 })
        end
      end
    elseif ctx.loaded == 0 and (ctx.live_count or 0) == 0 then
      render.replace(bufnr, render.render_log({ done and "(empty log)" or "Waiting for log..." }), state.head_count, -1)
    end
    set_polling(bufnr, keep_polling(bufnr, done))
  end, { start_line = ctx.loaded + 1, silent = opts and opts.polling })
end

loaders.log = function(bufnr, opts)
  local state = begin(bufnr)
  if not state then
    return
  end
  local ctx = state.ctx
  local was_running = not builds_api.is_completed(ctx.run.status)
  refresh_run(bufnr, opts, function()
    if not views[bufnr] then
      return
    end
    -- Live ticks always check the timeline, to catch the next step starting
    local follow = live() and opts and opts.polling
    -- The run succeeded while it was followed: on to its run tree (reopening the log still
    -- fetches its tail)
    if follow and was_running and succeeded(ctx.run) and windows_of(bufnr)[1] then
      finish(bufnr)
      set_polling(bufnr, false)
      stop_live_feed(state)
      show_succeeded(bufnr)
      return
    end
    if ctx.step_done and not follow then
      -- A finished step's log never changes; reopening only re-shows it (and the run status)
      if ctx.loaded > 0 then
        if finish(bufnr) then
          render_header(bufnr)
          set_polling(bufnr, keep_polling(bufnr, true))
        end
        return
      end
      return append_log(bufnr, opts, true)
    end
    -- Check the step state first, so the final fetch after completion gets the tail
    api_for(ctx.run.id).get_timeline(ctx.run.id, function(records, err)
      if err or not records then
        return load_error(bufnr, "timeline", err, opts)
      end
      if follow then
        if not finish(bufnr) then
          return
        end
        if follow_latest(bufnr, records) then
          return
        end
        begin(bufnr)
      end
      local step = builds_api.find(records, ctx.step.id) or ctx.step
      ctx.step = step
      -- A later stage may be waiting for a pipeline permission (shown in the header)
      ctx.awaiting_permission = #builds_api.awaiting_permission(records) > 0
      ctx.job = builds_api.find(records, ctx.job.id) or ctx.job
      ctx.stage = builds_api.stage_of(records, ctx.job)
      ctx.step_done = builds_api.is_completed(step.state)
      if step.log then
        ctx.log_id = step.log.id
      end
      update_live_feed(bufnr)
      append_log(bufnr, opts, ctx.step_done)
    end, { silent = opts and opts.polling })
  end)
end

-- Buffer lifecycle ----------------------------------------------------------

local function current_item(bufnr)
  local state = views[bufnr]
  if not state then
    return nil
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  return state.items and state.items[lnum]
end

-- Fold commands -------------------------------------------------------------

-- The run tree draws its own folds (ctx.expanded: the stage and job lines showing the level
-- below them), so Vim's fold commands are mapped onto those

-- Line one level up the tree: a step's job, a job's stage
local function tree_parent(ctx, item)
  if item.kind == "step" then
    return item.job
  elseif item.kind == "job" then
    return builds_api.stage_of(ctx.records, item.record)
  end
end

-- Stage and job lines with a level below, by depth (1: stages, 2: jobs)
local function foldable(records)
  local depths = { {}, {} }
  for _, stage in ipairs(builds_api.stages(records)) do
    local jobs = builds_api.jobs_of_stage(records, stage)
    if #jobs > 0 then
      table.insert(depths[1], { record = stage })
    end
    for _, job in ipairs(jobs) do
      if #builds_api.steps_of_job(records, job) > 0 then
        table.insert(depths[2], { record = job, stage = stage })
      end
    end
  end
  return depths
end

-- zr/zm (`delta` levels more or fewer), zR/zM (`level` 2 or 0): like changing 'foldlevel', every
-- depth up to the new level ends up open and every one below it closed
local function fold_level(bufnr, delta, level)
  local ctx = views[bufnr].ctx
  if not ctx.records then
    return
  end
  local depths = foldable(ctx.records)
  if not level then
    -- The current level: zr opens one past the depths fully open, zm closes the deepest open one
    local open_level, deepest = 0, 0
    for d, list in ipairs(depths) do
      local all = true
      for _, f in ipairs(list) do
        local open = ctx.expanded[f.record.id] and (not f.stage or ctx.expanded[f.stage.id])
        all = all and open
        if open then
          deepest = d
        end
      end
      if all and open_level == d - 1 then
        open_level = d
      end
    end
    level = delta > 0 and open_level + delta or deepest + delta
  end
  for d, list in ipairs(depths) do
    for _, f in ipairs(list) do
      ctx.expanded[f.record.id] = d <= level or nil
    end
  end
  render_tree(bufnr)
end

-- zo/zc/za ("open", "close", "toggle") on the line under the cursor; `recursive` for zO/zC/zA.
-- As with Vim folds, closing a line whose level is already closed (or a step) closes the one
-- above it, and the cursor lands on the line closed
local function fold_line(bufnr, action, recursive)
  local state = views[bufnr]
  local ctx = state.ctx
  local item = current_item(bufnr)
  if not ctx.records or not item or not (item.kind == "stage" or item.kind == "job" or item.kind == "step") then
    return
  end
  local record = item.has_children and item.record or nil
  local is_open = record and ctx.expanded[record.id]
  if action == "toggle" then
    action = (record and not is_open) and "open" or "close"
  end
  if action == "open" then
    if not record then
      return
    end
    ctx.expanded[record.id] = true
    if recursive and item.kind == "stage" then
      for _, job in ipairs(builds_api.jobs_of_stage(ctx.records, record)) do
        ctx.expanded[job.id] = true
      end
    end
  else
    -- zC closes every level the line is in, up to its stage
    local target = recursive and builds_api.stage_of(ctx.records, item.record)
      or (is_open and record or tree_parent(ctx, item))
    if not target then
      return
    end
    ctx.expanded[target.id] = nil
    if recursive then
      if record then
        ctx.expanded[record.id] = nil
      end
      if item.job then
        ctx.expanded[item.job.id] = nil
      end
    end
    state.focus_key = target.id
  end
  render_tree(bufnr)
end

local function set_fold_keymaps(bufnr, opts)
  local maps = {
    zo = function() fold_line(bufnr, "open") end,
    zO = function() fold_line(bufnr, "open", true) end,
    zc = function() fold_line(bufnr, "close") end,
    zC = function() fold_line(bufnr, "close", true) end,
    za = function() fold_line(bufnr, "toggle") end,
    zA = function() fold_line(bufnr, "toggle", true) end,
    zr = function() fold_level(bufnr, vim.v.count1) end,
    zm = function() fold_level(bufnr, -vim.v.count1) end,
    zR = function() fold_level(bufnr, nil, 2) end,
    zM = function() fold_level(bufnr, nil, 0) end,
  }
  for lhs, rhs in pairs(maps) do
    vim.keymap.set("n", lhs, rhs, opts)
  end
end

local function select_item(bufnr)
  local state = views[bufnr]
  local item = current_item(bufnr)
  if not state or not item then
    return
  end
  local ctx = state.ctx
  if item.kind == "nav" then
    -- Header line: jump back to the buffer of that level (no-op on the current one)
    if item.target == "live" then
      M.pick_live_mode()
    elseif item.target == "cancel" then
      M.cancel(bufnr)
    elseif item.target == "permit" then
      M.permit(bufnr)
    elseif item.target == "new_run" then
      M.new_run(nil, bufnr)
    elseif item.target == "load_more" then
      M.ask_load_more(bufnr)
    elseif item.target == "repo_pipelines" then
      M.pick_repo_pipelines(ctx.repo_pipelines.repo, ctx.repo_pipelines.definitions)
    elseif item.target == "run_again" then
      M.run_again(bufnr)
    elseif item.target == "retry" then
      M.retry(bufnr)
    elseif item.target == "rerun_stage" then
      -- A log reruns its own stage, the run tree picks one
      if state.kind == "log" then
        M.rerun_stage(bufnr)
      else
        M.pick_stage_to_rerun(bufnr)
      end
    elseif item.target == "runs" and state.kind == "runs" then
      -- The title of the runs list: the pipelines list, on this pipeline (the release pipelines
      -- picker for a release pipeline)
      if releases_api.owns(ctx.definition_id) then
        M.pick_releases()
      else
        require("workhorse.pipelines").open_at(ctx.definition_id)
      end
    elseif item.target == state.kind then
      return
    elseif item.target == "runs" then
      M.open_runs(ctx.run.definition_id, ctx.run.definition_name, ctx.run.id)
    elseif item.target == "stages" then
      M.open_run(ctx.run, item.record and item.record.id)
    end
  elseif item.kind == "run" then
    M.open_run(item.run, nil, { watch = true })
  elseif item.kind == "stage" or item.kind == "job" then
    toggle(bufnr, item)
  elseif item.kind == "step" then
    if not openable(item.record) then
      vim.notify("Workhorse: No log for this step yet", vim.log.levels.INFO)
      return
    end
    M.open_log(ctx.run, item.job, item.record)
  end
end

local function go_parent(bufnr)
  local state = views[bufnr]
  if not state then
    return
  end
  local ctx = state.ctx
  if state.kind == "stages" then
    M.open_runs(ctx.run.definition_id, ctx.run.definition_name, ctx.run.id)
  elseif state.kind == "log" then
    M.open_run(ctx.run, ctx.step.id)
  end
end

-- Logs page of a timeline record (stage: the run itself)
local function record_url(run_url, record)
  -- A release's page: its stages and their logs are reached from there
  if not record or record.type == "Stage" or (record.id and tostring(record.id):match("^%a+:")) then
    return run_url
  end
  if record.type == "Task" then
    return run_url .. "&view=logs&j=" .. record.parentId .. "&t=" .. record.id
  end
  return run_url .. "&view=logs&j=" .. record.id
end

local function browser_url(bufnr)
  local state = views[bufnr]
  local ctx = state.ctx
  local item = current_item(bufnr)
  -- The "Pipeline" header line opens the pipeline definition
  if item and item.kind == "nav" and item.target == "runs" then
    return M.definition_url(ctx.definition_id or (ctx.run and ctx.run.definition_id))
  end
  if item and item.run then
    return item.run.url
  end
  local run_url = ctx.run and ctx.run.url
  if not run_url then
    return nil
  end
  return record_url(run_url, (item and item.record) or ctx.step or ctx.job)
end

-- Web page of the view itself: the run of a run tree, the step of a log; a runs list is a
-- list, so the run under the cursor (the pipeline elsewhere)
local function page_url(bufnr)
  local state = views[bufnr]
  local ctx = state.ctx
  if state.kind == "runs" then
    local item = current_item(bufnr)
    if item and item.kind == "run" then
      return item.run.url
    end
    return M.definition_url(ctx.definition_id)
  end
  local run_url = ctx.run and ctx.run.url
  if state.kind == "log" and run_url then
    return record_url(run_url, ctx.step or ctx.job)
  end
  return run_url
end

local function set_keymaps(bufnr)
  local opts = { buffer = bufnr, silent = true }
  -- Enter and Space both activate: toggle a stage/job, open a step's log, follow a header link
  vim.keymap.set("n", "<CR>", function()
    select_item(bufnr)
  end, opts)
  for _, lhs in ipairs(config.space_keys()) do
    vim.keymap.set("n", lhs, function()
      select_item(bufnr)
    end, opts)
  end
  vim.keymap.set("n", "-", function()
    go_parent(bufnr)
  end, opts)
  vim.keymap.set("n", "<BS>", function()
    go_parent(bufnr)
  end, opts)
  vim.keymap.set("n", "<Esc>", function()
    go_parent(bufnr)
  end, opts)
  vim.keymap.set("n", "<leader>R", function()
    M.refresh(bufnr)
  end, opts)
  vim.keymap.set("n", "<leader>wu", M.pick_live_mode, opts)
  vim.keymap.set("n", "<leader>wx", function()
    M.cancel(bufnr)
  end, opts)
  -- On a run of the runs list or a build's screens (run tree, log), run it again like the "Run
  -- new" header line; elsewhere, a new build of the pipeline
  vim.keymap.set("n", "<leader>wn", function()
    local item = current_item(bufnr)
    local state = views[bufnr]
    if (item and item.kind == "run") or (state and state.ctx.run) then
      M.run_again(bufnr)
    else
      M.new_run(nil, bufnr)
    end
  end, opts)
  vim.keymap.set("n", "<leader>wf", function()
    M.retry(bufnr)
  end, opts)
  vim.keymap.set("n", "<leader>ws", function()
    M.rerun_stage(bufnr)
  end, opts)
  vim.keymap.set("n", "<leader>wa", function()
    M.permit(bufnr)
  end, opts)
  vim.keymap.set("n", "gw", function()
    open_url(browser_url(bufnr))
  end, opts)
  vim.keymap.set("n", "gb", function()
    open_url(page_url(bufnr))
  end, opts)
  M.map_yank(bufnr, function()
    open_url(page_url(bufnr))
  end, "the run or pipeline")
  vim.keymap.set("n", "q", function()
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end, opts)
  -- Fuzzy search: another pipeline from a runs list, a step of the run from its tree or a log
  vim.keymap.set("n", "<M-/>", function()
    if views[bufnr].kind == "runs" then
      M.pick()
    else
      M.pick_step(bufnr)
    end
  end, opts)
  if views[bufnr].kind == "stages" then
    set_fold_keymaps(bufnr, opts)
  end
  -- The runs list is the Runs tab of the pipeline's screen (Settings and Variables next to it)
  if views[bufnr].kind == "runs" then
    require("workhorse.pipeline_screen.tabs").setup_buffer(bufnr)
  end
end

local function setup_buffer(bufnr)
  set_keymaps(bufnr)
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = bufnr,
    once = true,
    callback = function()
      local state = views[bufnr]
      if state then
        stop_timer(state)
        stop_live_feed(state)
        buffers_by_key[state.key] = nil
        views[bufnr] = nil
      end
    end,
  })
end

-- Open (or switch to) the buffer for a view and (re)load it
-- `focus` is the id of the record/run to put the cursor on
local function open_view(key, name, kind, ctx, focus)
  local existing = buffers_by_key[key]
  if existing and vim.api.nvim_buf_is_valid(existing) then
    vim.api.nvim_set_current_buf(existing)
    if focus then
      focus_key(existing, focus)
      views[existing].focus_key = focus
    end
    loaders[kind](existing)
    return existing
  end

  local bufnr = vim.api.nvim_create_buf(true, false)
  -- Steps of different jobs can share a name; the view key keeps their buffers apart
  if not pcall(vim.api.nvim_buf_set_name, bufnr, "Workhorse|" .. name) then
    vim.api.nvim_buf_set_name(bufnr, "Workhorse|" .. name .. "|" .. key)
  end
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].filetype = kind == "log" and "workhorse-build-log" or "workhorse-build"
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "Loading..." })
  vim.bo[bufnr].modifiable = false

  views[bufnr] = { key = key, kind = kind, ctx = ctx, focus_key = focus }
  buffers_by_key[key] = bufnr
  setup_buffer(bufnr)

  pinned.attach(bufnr, function()
    return views[bufnr] and views[bufnr].rule or 0
  end)
  vim.api.nvim_set_current_buf(bufnr)
  if kind == "log" then
    views[bufnr].head_count = 0
    render_header(bufnr)
  end
  loaders[kind](bufnr)
  return bufnr
end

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

-- Resize ------------------------------------------------------------------

-- Redraw a view from the data it already holds (no request), so trimmed titles
-- and the separator follow the new width
function rerender(bufnr)
  local state = views[bufnr]
  if not state.items then
    return -- still loading; the first render will use the current width
  end
  if state.kind == "runs" and state.ctx.runs then
    render_runs(bufnr)
  elseif state.kind == "stages" and state.ctx.records then
    render_tree(bufnr)
  elseif state.kind == "log" then
    render_header(bufnr)
  end
end

vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
  group = vim.api.nvim_create_augroup("workhorse_builds_resize", { clear = true }),
  callback = function()
    for bufnr, state in pairs(views) do
      if vim.api.nvim_buf_is_valid(bufnr) and #windows_of(bufnr) > 0 then
        local previous = state.width
        if view_width(bufnr) ~= previous then
          rerender(bufnr)
        end
      end
    end
  end,
})

-- Public API ----------------------------------------------------------------

-- Fuzzy-pick a pipeline definition (from the repository cache), then open its runs.
-- opts.definitions: pick among these only; opts.prompt_title
function M.pick(opts)
  if not check_config() then
    return
  end
  require("workhorse.telescope.builds").pick(opts)
end

-- The picker of <leader>wb: the (visible) pipelines of `repo`, the starred one first
function M.pick_repo_pipelines(repo, definitions)
  M.pick({ definitions = definitions, prompt_title = "Pipelines of " .. repo.name })
end

-- Fuzzy-pick a release pipeline (classic release definition), then open its releases.
-- opts.on_select(definition) replaces opening them, opts.prompt_title the title
function M.pick_releases(opts)
  if not check_config() then
    return
  end
  opts = opts or {}
  local done = require("workhorse.progress").start("Loading the release pipelines")
  releases_api.list_definitions(function(definitions, err)
    done(err ~= nil)
    if not definitions then
      vim.notify("Workhorse: Failed to load the release pipelines: " .. tostring(err or "unknown error"),
        vim.log.levels.ERROR)
      return
    end
    if #definitions == 0 then
      vim.notify("Workhorse: This project has no release pipelines", vim.log.levels.INFO)
      return
    end
    M.pick({
      definitions = definitions,
      prompt_title = opts.prompt_title or "Release pipelines",
      on_select = opts.on_select,
    })
  end)
end

function M.open_runs(definition_id, definition_name, focus_run_id)
  if not check_config() then
    return
  end
  definition_id = tonumber(definition_id) or definition_id
  local buf_label = (definition_name or tostring(definition_id)):gsub("[%s/\\|]+", "_")
  return open_view("runs:" .. definition_id, "builds|" .. buf_label, "runs", {
    definition_id = definition_id,
    definition_name = definition_name,
  }, focus_run_id)
end

-- Mode a running build opens in: the last one picked (saved in the session), else
-- builds.live_on_running: a mode name, or true ("streaming"; "completed" with the legacy
-- builds.live_console = false) / false ("off")
local function opening_mode()
  local saved = require("workhorse.session").get_live_mode()
  if MODE_LABELS[saved] then
    return saved
  end
  local opts = config.get().builds
  local value = opts.live_on_running
  if value == true then
    return opts.live_console == false and "completed" or "streaming"
  end
  return MODE_LABELS[value] and value or "off"
end

-- opts.watch: enable live watching when the run is still going (builds.live_on_running).
-- Set when a run is opened from the runs list or right after queuing it, never when
-- navigating back up from a log, so turning live watching off there sticks.
function M.open_run(run, focus_id, opts)
  local mode = opts and opts.watch and not builds_api.is_completed(run.status) and opening_mode() or "off"
  local watch = mode ~= "off"
  if watch then
    live_mode = mode
    local existing = buffers_by_key["stages:" .. run.id]
    if existing and views[existing] then
      views[existing].ctx.follow_once = true
    end
  end
  return open_view("stages:" .. run.id, "build|" .. run.id, "stages", { run = run, expanded = {}, follow_once = watch or nil },
    focus_id)
end

function M.open_log(run, job, step)
  return open_view("log:" .. run.id .. ":" .. step.id, "build|" .. run.id .. "|log|" .. step.name:gsub("[%s/\\|]+", "_"),
    "log", { run = run, job = job, step = step, log_id = step.log and step.log.id, loaded = 0 })
end

-- Reopen the runs of the last opened pipeline, skipping the picker
function M.resume()
  local last = require("workhorse.session").get_last_build()
  if not last then
    vim.notify("Workhorse: No previous pipeline to resume", vim.log.levels.WARN)
    return
  end
  return M.open_runs(last.id, last.name)
end

-- Reload the build view in `bufnr` (default: current buffer)
function M.refresh(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  if not state then
    return false
  end
  if state.kind == "log" then
    -- Re-read the whole log from the start
    state.ctx.loaded = 0
    state.ctx.step_done = false
  elseif state.ctx.run then
    cache.invalidate("build_timeline:" .. state.ctx.run.id)
  end
  loaders[state.kind](bufnr)
  return true
end

--- The live watching mode: "off", "completed" or "streaming"
function M.live_mode()
  return live_mode
end

-- Set the live watching mode: when on, visible run tree and log views jump to the latest step's
-- log, and every tick (builds.live_interval) follows it as steps start and finish. The mode is
-- saved: running builds opened later (in this session or the next ones) open in it
function M.set_live_mode(mode)
  if not MODE_LABELS[mode] then
    vim.notify("Workhorse: Unknown live watching mode: " .. tostring(mode) .. " (off, completed, streaming)",
      vim.log.levels.ERROR)
    return
  end
  live_mode = mode
  require("workhorse.session").save_live_mode(mode)
  vim.notify("Workhorse: Live watching " .. (live() and MODE_LABELS[mode] or "disabled"), vim.log.levels.INFO)
  -- Snapshot first: following a log opens new views, and cached timelines answer synchronously
  local visible = {}
  for bufnr, state in pairs(views) do
    -- Timers restart with the interval of the new mode on the next load
    stop_timer(state)
    if vim.api.nvim_buf_is_valid(bufnr) and #windows_of(bufnr) > 0 then
      table.insert(visible, bufnr)
    end
  end
  for _, bufnr in ipairs(visible) do
    local state = views[bufnr]
    if state then
      rerender(bufnr)
      loaders[state.kind](bufnr, { polling = true })
    end
  end
end

local MODE_HINTS = {
  off = "no live watching",
  completed = "follow the latest step with an uploaded log",
  streaming = "follow the running step, its lines pushed as they are written",
}

-- Pick the live watching mode (<leader>wu, <CR> on the header line, :Workhorse live)
function M.pick_live_mode()
  require("workhorse.ui.picker").select(MODES, {
    prompt = "Live watching",
    format_item = function(mode)
      return (mode == live_mode and "● " or "  ") .. mode .. " — " .. MODE_HINTS[mode]
    end,
  }, M.set_live_mode)
end

-- Open the "Run new build" form of a pipeline; without an id, of the pipeline
-- shown in build view `bufnr` (default: current buffer)
function M.new_run(definition_id, bufnr)
  if not check_config() then
    return
  end
  if not definition_id then
    local state = views[bufnr or vim.api.nvim_get_current_buf()]
    local ctx = state and state.ctx
    definition_id = ctx and (ctx.definition_id or (ctx.run and ctx.run.definition_id))
    if not definition_id then
      vim.notify("Workhorse: Not in a build buffer (use :Workhorse builds new <id>)", vim.log.levels.WARN)
      return
    end
    local name = ctx.definition_name or (ctx.run and ctx.run.definition_name)
    if releases_api.owns(definition_id) then
      return require("workhorse.releases.new_release").open(definition_id, name)
    end
    return require("workhorse.builds.new_run").open(definition_id, name)
  end
  if releases_api.owns(definition_id) then
    return require("workhorse.releases.new_release").open(definition_id)
  end
  require("workhorse.builds.new_run").open(definition_id)
end

-- Open the "Run new build" form pre-filled with the branch and values a run was queued with
-- (the run of build view `bufnr`, default: current buffer; on the runs list, the run under the cursor)
function M.run_again(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  local item = state and current_item(bufnr)
  local run = (item and item.run) or (state and state.ctx.run)
  if not run then
    vim.notify("Workhorse: No run under the cursor", vim.log.levels.WARN)
    return
  end
  -- A release: a new one, with the description it was created with
  if run.release then
    return require("workhorse.releases.new_release").open(run.definition_id, run.definition_name, run)
  end
  require("workhorse.builds.new_run").open(run.definition_id, run.definition_name, run)
end

-- Follow a new attempt of `run` (rerun failed jobs or a stage), now `updated` and in progress.
-- The attempt keeps the run id: drop the cached (completed) timeline and hand the in-progress
-- run to every open view of it, since reopening a view keeps its context
local function watch_attempt(bufnr, run, updated)
  updated.definition_name = updated.definition_name or run.definition_name
  cache.invalidate("build_timeline:" .. run.id)
  for _, view in pairs(views) do
    if view.ctx.run and view.ctx.run.id == updated.id then
      view.ctx.run = updated
      -- Logs re-check their step, which may run again
      view.ctx.step_done = nil
    end
  end
  if vim.api.nvim_get_current_buf() == bufnr then
    M.open_run(updated, nil, { watch = true })
  end
end

-- Rerun the failed jobs of the run of build view `bufnr` (on the runs list: the run under the
-- cursor) as a new attempt, after confirming, then watch it like a freshly queued run
function M.retry(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  if not state then
    return
  end
  local item = current_item(bufnr)
  local run = (item and item.run) or state.ctx.run
  if not run then
    vim.notify("Workhorse: No run under the cursor", vim.log.levels.WARN)
    return
  end
  local label = "#" .. (run.build_number or run.id)
  if run.release then
    vim.notify("Workhorse: A release has no failed jobs to rerun: deploy its stage again (<leader>ws)",
      vim.log.levels.INFO)
    return
  end
  if run.result ~= "failed" then
    vim.notify("Workhorse: Run " .. label .. " has not failed", vim.log.levels.INFO)
    return
  end
  if vim.fn.confirm("Rerun the failed jobs of run " .. label .. "?", "&Rerun\n&Cancel", 1) ~= 1 then
    return
  end
  builds_api.retry_build(run.id, function(updated, err)
    if err or not updated then
      vim.notify("Workhorse: Failed to rerun failed jobs: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    vim.notify("Workhorse: Rerunning the failed jobs of run " .. label, vim.log.levels.INFO)
    watch_attempt(bufnr, run, updated)
  end)
end

-- Stage of the line under the cursor (a stage, or the stage of a job/step line), falling back
-- to the stage of a log view
local function stage_under_cursor(bufnr)
  local ctx = views[bufnr].ctx
  local item = current_item(bufnr)
  local record = item and item.record
  if record and ctx.records then
    record = builds_api.stage_of(ctx.records, record)
  end
  if not record or record.type ~= "Stage" then
    record = ctx.stage
  end
  return record
end

-- Deploy `stage` of release `run` (again, when it was deployed), after confirming, then watch it
local function deploy_stage(bufnr, run, stage)
  local label = run.build_number or run.id
  local name = stage.name:gsub(" · .*$", "")
  if vim.fn.confirm("Deploy stage '" .. name .. "' of " .. label .. "?", "&Ok\n&Cancel", 1) ~= 1 then
    return
  end
  releases_api.deploy(run.id, stage, function(ok, err)
    if not ok then
      vim.notify("Workhorse: Failed to deploy the stage: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    vim.notify("Workhorse: Deploying stage " .. name .. " of " .. label, vim.log.levels.INFO)
    releases_api.get_build(run.id, function(updated)
      if not updated then
        updated = vim.deepcopy(run)
        updated.status, updated.result = "inProgress", nil
      end
      watch_attempt(bufnr, run, updated)
    end, { silent = true })
  end)
end

-- Rerun `stage` (with all its jobs) of `run` as a new attempt of the run, after confirming,
-- then watch it. Rerunning the deploy stage of an older run redeploys its version
local function rerun_stage(bufnr, run, stage)
  local label = "#" .. (run.build_number or run.id)
  -- Ok is the default choice, so <CR> accepts
  if vim.fn.confirm("Rerun stage '" .. stage.name .. "' of run " .. label .. "?", "&Ok\n&Cancel", 1) ~= 1 then
    return
  end
  builds_api.rerun_stage(run.id, stage.identifier, function(ok, err)
    if not ok then
      vim.notify("Workhorse: Failed to rerun stage: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    vim.notify("Workhorse: Rerunning stage " .. stage.name .. " of run " .. label, vim.log.levels.INFO)
    -- The stage API returns no run: fetch it back in progress
    builds_api.get_build(run.id, function(updated)
      if not updated then
        -- Polling picks up the real status
        updated = vim.deepcopy(run)
        updated.status, updated.result = "inProgress", nil
      end
      watch_attempt(bufnr, run, updated)
    end, { silent = true })
  end)
end

-- Rerun the stage under the cursor (a stage line, a job/step of it, or the stage of a log view);
-- elsewhere in the run tree, pick the stage
function M.rerun_stage(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  local run = state and state.ctx.run
  if not run then
    vim.notify("Workhorse: Open a run to rerun one of its stages", vim.log.levels.WARN)
    return
  end
  local stage = stage_under_cursor(bufnr)
  -- Off a stage of the run tree (e.g. on its header), pick one
  if not stage and state.kind == "stages" then
    return M.pick_stage_to_rerun(bufnr)
  end
  -- A release deploys its stages
  if run.release then
    if not stage or stage.type ~= "Stage" then
      vim.notify("Workhorse: No stage under the cursor", vim.log.levels.WARN)
    elseif not releases_api.can_deploy(stage) then
      vim.notify("Workhorse: Stage " .. stage.name .. " is deploying or waiting to", vim.log.levels.INFO)
    else
      deploy_stage(bufnr, run, stage)
    end
    return
  end
  if not stage or stage.type ~= "Stage" or not stage.identifier then
    -- Classic pipelines have phases instead of stages, which cannot be rerun on their own
    vim.notify("Workhorse: No stage under the cursor", vim.log.levels.WARN)
    return
  end
  if not builds_api.can_rerun_stage(stage) then
    vim.notify("Workhorse: Stage " .. stage.name .. " has not finished", vim.log.levels.INFO)
    return
  end
  rerun_stage(bufnr, run, stage)
end

-- Pick one of the finished stages of the run tree's run, then rerun it
function M.pick_stage_to_rerun(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  local ctx = state and state.ctx
  if not ctx or not ctx.run or not ctx.records then
    vim.notify("Workhorse: Open a run to rerun one of its stages", vim.log.levels.WARN)
    return
  end
  local run = ctx.run
  local stages = run.release and releases_api.deployable_stages(ctx.records) or builds_api.rerunnable_stages(ctx.records)
  if #stages == 0 then
    vim.notify(run.release and "Workhorse: This release has no stage to deploy (they are deploying or waiting to)"
      or "Workhorse: This run has no finished stage to rerun", vim.log.levels.INFO)
    return
  end
  vim.ui.select(stages, {
    prompt = run.release and ("Deploy stage of " .. (run.build_number or run.id))
      or ("Rerun stage of run #" .. (run.build_number or run.id)),
    format_item = function(stage)
      local icon = builds_api.status_icon(stage.state, stage.result)
      return icon .. " " .. stage.name
    end,
  }, function(stage)
    if stage and run.release then
      deploy_stage(bufnr, run, stage)
    elseif stage then
      rerun_stage(bufnr, run, stage)
    end
  end)
end

-- Fuzzy-pick a step of the run of a run tree or log ("Stage › Job › Step", every stage and job),
-- then open its log; a step without a log yet is shown in the run tree instead
function M.pick_step(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  local run = state and state.ctx.run
  if not run then
    vim.notify("Workhorse: Open a run to search its steps", vim.log.levels.WARN)
    return
  end
  local function pick(records)
    local entries = {}
    for _, stage in ipairs(builds_api.stages(records)) do
      for _, job in ipairs(builds_api.jobs_of_stage(records, stage)) do
        for _, step in ipairs(builds_api.steps_of_job(records, job)) do
          table.insert(entries, { stage = stage, job = job, step = step })
        end
      end
    end
    if #entries == 0 then
      vim.notify("Workhorse: This run has no steps yet", vim.log.levels.INFO)
      return
    end
    require("workhorse.ui.picker").select(entries, {
      prompt = "Steps of run #" .. (run.build_number or run.id),
      format_item = function(entry)
        local path = { entry.stage.name, entry.job.name, entry.step.name }
        -- A phase without jobs stands in for its job: no need to name it twice
        if entry.job == entry.stage then
          table.remove(path, 2)
        end
        return builds_api.status_icon(entry.step.state, entry.step.result) .. " " .. table.concat(path, " › ")
      end,
    }, function(entry)
      if openable(entry.step) then
        M.open_log(run, entry.job, entry.step)
      else
        M.open_run(run, entry.step.id)
      end
    end)
  end
  -- The run tree has its timeline; a log fetches it (cached once the run finished)
  if state.ctx.records then
    return pick(state.ctx.records)
  end
  fetch_timeline(run, function(records, err)
    if not records then
      vim.notify("Workhorse: Failed to load the steps of the run: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    pick(records)
  end)
end

-- Open the "New pipeline" form (creates a YAML pipeline)
function M.new_pipeline()
  if not check_config() then
    return
  end
  require("workhorse.builds.new_definition").open()
end

-- Cancel the run of a build view (on the runs list: the run under the cursor), after confirming
function M.cancel(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  if not state then
    return
  end
  local item = current_item(bufnr)
  local run = (item and item.run) or state.ctx.run
  if not run then
    vim.notify("Workhorse: No run under the cursor", vim.log.levels.WARN)
    return
  end
  if builds_api.is_completed(run.status) or run.status == "cancelling" then
    vim.notify("Workhorse: Run #" .. (run.build_number or run.id) .. " is not running", vim.log.levels.INFO)
    return
  end
  local prompt = run.release
      and ("Cancel the deployments of " .. (run.build_number or run.id) .. " of " .. (run.definition_name or "this pipeline") .. "?")
    or ("Cancel run #" .. (run.build_number or run.id) .. " of " .. (run.definition_name or "this pipeline") .. "?")
  if vim.fn.confirm(prompt, run.release and "&Cancel deployments\n&Keep running" or "&Cancel build\n&Keep running", 1) ~= 1 then
    return
  end
  api_for(run.id).cancel_build(run.id, function(updated, err)
    if err then
      vim.notify("Workhorse: Failed to cancel run: " .. err, vim.log.levels.ERROR)
      return
    end
    vim.notify("Workhorse: Cancelling run #" .. (run.build_number or run.id), vim.log.levels.INFO)
    if updated and views[bufnr] and views[bufnr].ctx.run and views[bufnr].ctx.run.id == updated.id then
      views[bufnr].ctx.run = updated
    end
    if vim.api.nvim_buf_is_valid(bufnr) then
      M.refresh(bufnr)
    end
  end)
end

-- Protected resources by type, as the web names them
local RESOURCE_KINDS = {
  queue = "agent queue",
  endpoint = "service connection",
  environment = "environment",
  variablegroup = "variable group",
  securefile = "secure file",
  repository = "repository",
}

-- Ask to permit `run`'s pipeline to use `resources`, then permit it and reload the view
local function confirm_permit(bufnr, run, resources)
  local label = "#" .. (run.build_number or run.id)
  local pipeline = run.definition_name or ("pipeline " .. run.definition_id)
  local lines = {}
  for _, r in ipairs(resources) do
    table.insert(lines, ("  %s %s%s"):format(RESOURCE_KINDS[r.type] or r.type, r.name or ("#" .. r.id),
      r.stage and (" (stage " .. r.stage .. ")") or ""))
  end
  local prompt = ("Run %s is waiting for permission to use:\n%s\nPermit %s to use %s in this and future runs?")
    :format(label, table.concat(lines, "\n"), pipeline, #resources == 1 and "it" or "them")
  if vim.fn.confirm(prompt, "&Permit\n&Cancel", 1) ~= 1 then
    return
  end
  builds_api.permit_resources(run.definition_id, resources, function(ok, err)
    if not ok then
      vim.notify("Workhorse: Failed to permit access: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    vim.notify(("Workhorse: Permitted %s to use %d resource%s; run %s continues"):format(pipeline, #resources,
      #resources == 1 and "" or "s", label), vim.log.levels.INFO)
    -- The checkpoint passes shortly after
    vim.defer_fn(function()
      if vim.api.nvim_buf_is_valid(bufnr) then
        M.refresh(bufnr)
      end
    end, 2000)
  end)
end

-- Permit the pipeline of the run of a build view (on the runs list: the run under the cursor) to
-- use the protected resources (agent queue, service connection, environment...) its stages wait
-- for, after confirming: "Permit" on the web
function M.permit(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = views[bufnr]
  if not state then
    return
  end
  local item = current_item(bufnr)
  local run = (item and item.run) or state.ctx.run
  if not run then
    vim.notify("Workhorse: No run under the cursor", vim.log.levels.WARN)
    return
  end
  local label = "#" .. (run.build_number or run.id)
  if run.release then
    vim.notify("Workhorse: Releases wait for approvals, not pipeline permissions (gb opens the release on the web)",
      vim.log.levels.INFO)
    return
  end
  if builds_api.is_completed(run.status) then
    vim.notify("Workhorse: Run " .. label .. " is not running", vim.log.levels.INFO)
    return
  end
  builds_api.get_timeline(run.id, function(records, err)
    if not records then
      vim.notify("Workhorse: Failed to load the timeline: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    local waiting = builds_api.awaiting_permission(records)
    if #waiting == 0 then
      vim.notify("Workhorse: Run " .. label .. " is not waiting for a permission", vim.log.levels.INFO)
      return
    end
    -- The resources of every waiting checkpoint, once each
    local resources, seen, failed = {}, {}, nil
    local pending = #waiting
    for _, w in ipairs(waiting) do
      builds_api.missing_permissions(w.checkpoint.id, function(list, list_err)
        failed = failed or (not list and (list_err or "unknown error")) or nil
        for _, r in ipairs(list or {}) do
          local key = r.type .. ":" .. r.id
          if not seen[key] then
            seen[key] = true
            r.stage = w.stage and w.stage.name
            table.insert(resources, r)
          end
        end
        pending = pending - 1
        if pending > 0 then
          return
        end
        if #resources > 0 then
          confirm_permit(bufnr, run, resources)
        elseif failed then
          vim.notify("Workhorse: Failed to list the resources run " .. label .. " waits for: " .. failed,
            vim.log.levels.ERROR)
        else
          vim.notify("Workhorse: Run " .. label .. " waits for a permission, but no resource needing it was found"
            .. " (gb opens the run on the web)", vim.log.levels.WARN)
        end
      end)
    end
  end)
end

--- Context of the runs list `bufnr` ({ definition_id, definition_name, ... }), nil for any other
--- buffer
function M.runs_of(bufnr)
  local state = views[bufnr or vim.api.nvim_get_current_buf()]
  return state and state.kind == "runs" and state.ctx or nil
end

--- Pipeline of the build view `bufnr` (runs list, run tree or log): its id and name, nil for any
--- other buffer
function M.definition_of(bufnr)
  local state = views[bufnr or vim.api.nvim_get_current_buf()]
  local ctx = state and state.ctx
  if not ctx then
    return nil
  end
  local id = ctx.definition_id or (ctx.run and ctx.run.definition_id)
  return id, ctx.definition_name or (ctx.run and ctx.run.definition_name)
end

--- The pipeline `definition_id` was renamed: its runs list (when open) shows the new name
function M.set_definition_name(definition_id, name)
  local bufnr = buffers_by_key["runs:" .. definition_id]
  local state = bufnr and views[bufnr]
  if not state then
    return
  end
  state.ctx.definition_name = name
  if state.ctx.runs and vim.api.nvim_buf_is_valid(bufnr) then
    render_runs(bufnr)
  end
end

function M.is_build_buffer(bufnr)
  return views[bufnr or vim.api.nvim_get_current_buf()] ~= nil
end

return M
