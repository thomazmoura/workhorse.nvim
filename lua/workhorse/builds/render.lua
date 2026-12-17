local M = {}

local builds_api = require("workhorse.api.builds")
local releases_api = require("workhorse.api.releases")
local config = require("workhorse.config")
local ansi = require("workhorse.builds.ansi")

local ns = vim.api.nvim_create_namespace("workhorse_builds")
local pips_ns = vim.api.nvim_create_namespace("workhorse_builds_pips")

-- A view is { lines = {...}, hls = { {line, col_start, col_end, group} }, virt = { [line] = chunks },
-- overlay = { [line] = chunks }, items = { [line] = item } }. `virt` is right-aligned virtual
-- text, `overlay` is drawn over the line from column 0.
-- Lines are 1-based in `items`/`virt`/`overlay` keys and 0-based in `hls`, matching the APIs they feed.
function M.new_view()
  return { lines = {}, hls = {}, virt = {}, overlay = {}, items = {} }
end
local new_view = M.new_view

-- Append a line built from { text, hl } segments; returns its 1-based line number
function M.add_line(view, segments, item, virt)
  local text = ""
  local lnum = #view.lines
  for _, seg in ipairs(segments) do
    if seg[2] then
      table.insert(view.hls, { lnum, #text, #text + #seg[1], seg[2] })
    end
    text = text .. seg[1]
  end
  table.insert(view.lines, text)
  view.items[lnum + 1] = item
  view.virt[lnum + 1] = virt
  return lnum + 1
end
local add_line = M.add_line

local function short_branch(ref)
  return (ref or ""):gsub("^refs/heads/", "")
end

local function duration_virt(record)
  local d = builds_api.format_duration(record.startTime or record.start_time, record.finishTime or record.finish_time)
  if d == "" then
    return nil
  end
  return { { d, "WorkhorseBuildMeta" } }
end

-- Display width of virtual text chunks
local function chunks_width(chunks)
  local width = 0
  for _, chunk in ipairs(chunks) do
    width = width + vim.fn.strdisplaywidth(chunk[1])
  end
  return width
end

local MACHINE_ICON = "󰒋" -- nf-md-server

-- Fewest columns a list of machines is cut down to (when it is longer)
local MIN_MACHINES = 10

-- Text of a list of machines: "󰒋 agent-01, agent-02"
local function machines_text(machines)
  return MACHINE_ICON .. " " .. table.concat(machines, ", ")
end

-- Machines (agents) as virtual text: "󰒋 agent-01, agent-02"; empty without any. `room`: the
-- columns it may take (cut with an ellipsis to fit, but never below MIN_MACHINES)
function M.machines(machines, room)
  if not machines or #machines == 0 then
    return {}
  end
  local text = machines_text(machines)
  if room then
    text = M.truncate(text, math.max(room, MIN_MACHINES))
  end
  return { { text, "WorkhorseBuildMachine" } }
end

-- Columns left to the machines of a line when the rest of it takes `free` columns less (what the
-- left-aligned text leaves, minus the other virtual text): all they need when it fits, else what is
-- free, but at least MIN_MACHINES (or all they need, when less). nil without machines
local function machines_room(machines, free)
  if not machines or #machines == 0 then
    return nil
  end
  local wanted = vim.fn.strdisplaywidth(machines_text(machines))
  return math.max(math.min(wanted, free), math.min(wanted, MIN_MACHINES))
end

-- Virtual text in the order every build screen uses: [machines] [duration] [status], two spaces
-- apart, empty parts left out. `room`: the columns the machines may take (see M.machines)
local function in_order(machines, duration, status, room)
  local chunks = {}
  for _, part in ipairs({ M.machines(machines, room), duration or {}, status or {} }) do
    if #part > 0 then
      if #chunks > 0 then
        table.insert(chunks, { "  " })
      end
      vim.list_extend(chunks, part)
    end
  end
  return chunks
end

-- Virtual text of a job line: the machine it ran on (when known), then its duration
local function job_virt(job, machine)
  local chunks = in_order(machine and { machine }, duration_virt(job))
  return #chunks > 0 and chunks or nil
end

-- Right-aligned virtual text of a run line in the runs list: the machines its running jobs are on
-- (every machine it ran on, in stage order, once it completed),
-- how long it has been running (or took), then its stage pips. Computed when drawn, so a running
-- run's time stays current. `room`: the columns the machines may take (see M.machines)
function M.run_pips(run, pips, machines, room)
  local duration = builds_api.format_duration(run.start_time, run.finish_time)
  return in_order(machines, duration ~= "" and { { duration, "WorkhorseBuildMeta" } } or nil, pips, room)
end

-- Status of a run as right-aligned virtual text: the machines (opts.machines: those of its running
-- jobs, or every one it ran on once completed), while it is running the elapsed time, then its
-- icon, branch and queue date.
-- opts.branch = false leaves the branch out; opts.free: the columns the left-aligned text leaves
-- free, which the machines are cut to (down to MIN_MACHINES) once the rest is drawn
function M.run_status(run, opts)
  if not run then
    return { { "no runs", "WorkhorseBuildMeta" } }
  end
  opts = opts or {}
  local icon, hl = builds_api.status_icon(run.status, run.result)
  local status = { { icon, hl } }
  if opts.branch ~= false then
    table.insert(status, { " " .. short_branch(run.source_branch), "WorkhorseBuildBranch" })
  end
  table.insert(status, { " (" .. builds_api.format_date(run.queue_time or run.start_time) .. ")", "WorkhorseBuildDate" })
  local elapsed = not builds_api.is_completed(run.status) and builds_api.format_duration(run.start_time, nil) or ""
  local duration = elapsed ~= "" and { { elapsed, "WorkhorseBuildMeta" } } or nil
  local room
  if opts.free then
    -- The other parts, plus the two spaces before them
    local rest = chunks_width(in_order(nil, duration, status)) + 2
    room = machines_room(opts.machines, opts.free - rest)
  end
  return in_order(opts.machines, duration, status, room)
end

-- Stage pips (one status icon per stage, dash-separated) for a run, as virtual text chunks,
-- after a warning when a stage waits for a pipeline permission
function M.stage_pips(records)
  local chunks = {}
  if #builds_api.awaiting_permission(records) > 0 then
    table.insert(chunks, { "needs permission ", "WorkhorseBuildRetry" })
  end
  for i, stage in ipairs(builds_api.stages(records)) do
    if i > 1 then
      table.insert(chunks, { "-", "WorkhorseBuildMeta" })
    end
    local icon, hl = builds_api.status_icon(stage.state, stage.result)
    table.insert(chunks, { icon, hl })
  end
  return chunks
end

-- Each tree level is indented by two more spaces
local function indent(level)
  return string.rep("  ", level)
end

-- Columns kept free on the right for the pips/duration virtual text
local RIGHT_RESERVE = 12
local MIN_TITLE_WIDTH = 20

-- Cut text to `max` display columns, marking the cut with an ellipsis
function M.truncate(text, max)
  if max < 2 then
    return ""
  end
  if vim.fn.strdisplaywidth(text) <= max then
    return text
  end
  local chars = vim.fn.strchars(text)
  local out = text
  while chars > 0 and vim.fn.strdisplaywidth(out) > max - 1 do
    chars = chars - 1
    out = vim.fn.strcharpart(text, 0, chars)
  end
  return out .. "…"
end
local truncate = M.truncate

-- Title of a run: the title of the commit it built (builds_api.commit_title), else its number
local function run_title(run)
  return builds_api.commit_title(run) or ("#" .. (run.build_number or run.id))
end

-- Run info: status, branch (date), author and, when given, the machine (agent) it ran on
local function run_info(run, level, machine)
  local icon, hl = builds_api.status_icon(run.status, run.result)
  local segments = {
    { indent(level) },
    { icon, hl },
    { " " .. short_branch(run.source_branch), "WorkhorseBuildBranch" },
    { " (" .. builds_api.format_date(run.queue_time or run.start_time) .. ")", "WorkhorseBuildDate" },
    { "  " .. (run.requested_for or ""), "WorkhorseBuildAuthor" },
  }
  if machine then
    table.insert(segments, { "  " .. MACHINE_ICON .. " " .. machine, "WorkhorseBuildMachine" })
  end
  return segments
end

-- Line of a run in the runs list: its info, then as much of its title as fits before its duration
-- and stage pips (`pips`, right-aligned; RIGHT_RESERVE columns are kept for them while unknown).
-- They win: the line never wraps, the title is cut or left out instead. The machines before them
-- (`machines`) take what the whole title leaves, cut to fit, but MIN_MACHINES columns at least:
-- only those cut the title. Returns the segments and the right-aligned virtual text
local function run_list_layout(run, width, pips, machines)
  local segments = run_info(run, 1)
  local right = chunks_width(M.run_pips(run, pips))
  local reserve = pips and (right + 1) or (RIGHT_RESERVE + right)
  local room = width - chunks_width(segments) - 2 - reserve
  local title = run_title(run)
  local gap = right > 0 and 2 or 0
  local machine_room = machines_room(machines, room - vim.fn.strdisplaywidth(title) - 2 - gap)
  if machine_room then
    room = room - machine_room - gap
  end
  title = truncate(title, room)
  if title ~= "" then
    table.insert(segments, { "  " .. title, "WorkhorseBuildMessage" })
  end
  return segments, M.run_pips(run, pips, machines, machine_room)
end

local function run_list_segments(run, width, pips, machines)
  return (run_list_layout(run, width, pips, machines))
end

--- Right-aligned virtual text of a run line in the runs list drawn `width` columns wide: its
--- machines (cut to leave its title room, see run_list_layout), duration and stage pips
function M.run_list_virt(run, width, pips, machines)
  local _, virt = run_list_layout(run, width, pips, machines)
  return virt
end

-- Title line of the run header, under the run info: aligned with the branch, cut to fit `width`
local function run_title_segments(run, width)
  local icon = builds_api.status_icon(run.status, run.result)
  local pad = indent(1) .. string.rep(" ", vim.fn.strdisplaywidth(icon) + 1)
  return { { pad }, { truncate(run_title(run), width - #pad), "WorkhorseBuildMessage" } }
end

-- Stage/job/step line at a tree level
-- Header path line (stage/job/step); the name is trimmed so the line never wraps
local function record_segments(record, level, width)
  local icon, hl = builds_api.status_icon(record.state, record.result)
  local used = vim.fn.strdisplaywidth(indent(level) .. icon .. " ")
  local name = truncate(record.name or "", math.max(width - used - RIGHT_RESERVE, MIN_TITLE_WIDTH))
  return { { indent(level) }, { icon, hl }, { " " .. name } }
end

-- View each header path level links back to: stage and job -> the run tree, step -> log
local path_targets = { "stages", "stages", "log" }

-- Markview-style horizontal rule: "───── ◇ ─────" across the window (ui/header.lua), drawn as
-- an overlay on an empty line so it never ends up in yanks or searches. Under a header the
-- content starts right below it; `opts.gap` adds a blank line after it (rules between sections).
-- `view.rule` remembers where the header ends.
function M.add_separator(view, width, opts)
  local lnum = add_line(view, { { "" } })
  view.overlay[lnum] = require("workhorse.ui.header").rule(width)
  view.rule = lnum
  if opts and opts.gap then
    add_line(view, { { "" } })
  end
end
local add_separator = M.add_separator

-- Shared header: "Definition", then the path from the run down to the current
-- level (path = { stage, job, step }, each one level deeper). Every header line is
-- a "nav" item linking back to the buffer of its level. `machine`: the agent the run (or the
-- job of the path) ran on, shown after the author. `rerun` offers rerunning a stage
-- of the finished run (the run tree picks which, a log reruns its own); `permit`, permitting the
-- pipeline to use the resources a stage of the running run waits for. `release`: the pipeline is a
-- release pipeline (api/releases.lua), whose runs are releases: they are created, and their stages
-- deployed (`rerun`: a stage can be, also while another one deploys)
local function add_header(view, definition_name, run, path, width, live, rerun, permit, machine, release)
  local title = definition_name
  add_line(view, { { title, "WorkhorseBuildHeader" } }, { kind = "nav", target = "runs" })
  if run then
    add_line(view, run_info(run, 1, machine), { kind = "nav", target = "stages", run = run }, duration_virt(run))
    add_line(view, run_title_segments(run, width), { kind = "nav", target = "stages", run = run })
  end
  for i, record in ipairs(path or {}) do
    -- The job line (second level) also shows the machine it ran on
    local virt = i == 2 and job_virt(record, machine) or duration_virt(record)
    add_line(view, record_segments(record, i + 1, width), { kind = "nav", target = path_targets[i], record = record },
      virt)
  end
  -- The runs list offers queuing a new run; <CR> on the line opens the form
  if not run then
    add_line(view, { { "" } }, { kind = "nav", target = "new_run" },
      { { release and " Create release" or " Run new build", "WorkhorseBuildRunning" } })
  end
  if run and builds_api.is_completed(run.status) then
    -- A finished run offers queuing it again with the same values, and a failed one
    -- rerunning its failed jobs (a release, creating another one, or deploying a stage again)
    add_line(view, { { "" } }, { kind = "nav", target = "run_again" },
      { { release and " Create release" or " Run new", "WorkhorseBuildRunning" } })
    if run.result == "failed" and not release then
      add_line(view, { { "" } }, { kind = "nav", target = "retry" }, { { " Rerun failed jobs", "WorkhorseBuildRetry" } })
    end
    if rerun then
      add_line(view, { { "" } }, { kind = "nav", target = "rerun_stage" },
        { { release and " Deploy stage" or " Rerun stage", "WorkhorseBuildRetry" } })
    end
  elseif run then
    -- The other stages of a release can be deployed while one deploys
    if release and rerun then
      add_line(view, { { "" } }, { kind = "nav", target = "rerun_stage" }, { { " Deploy stage", "WorkhorseBuildRetry" } })
    end
    -- A stage waits for a pipeline permission: <CR> on the line lists the resources to permit
    if permit then
      add_line(view, { { "" } }, { kind = "nav", target = "permit" },
        { { " Waiting for permission: Permit access", "WorkhorseBuildRetry" } })
    end
    -- Live watching mode of a running run (`live`: "off", "completed" or "streaming"), right-aligned
    -- on its own line; <CR> anywhere on it picks another
    local status = live == "streaming" and { " Live watching: streaming", "WorkhorseBuildLive" }
      or live == "completed" and { " Live watching: completed steps", "WorkhorseBuildLive" }
      or { " Live watching disabled", "WorkhorseBuildMeta" }
    add_line(view, { { "" } }, { kind = "nav", target = "live" }, { status })
    -- A running run offers cancelling it; <CR> on the line asks for confirmation
    if run.status == "cancelling" then
      add_line(view, { { "" } }, nil, { { " Cancelling…", "WorkhorseBuildMeta" } })
    else
      add_line(view, { { "" } }, { kind = "nav", target = "cancel" },
        { { release and " Cancel deployment" or " Cancel build", "WorkhorseBuildFailed" } })
    end
  end
end

local function definition_of(run)
  return run.definition_name or ("Pipeline " .. (run.definition_id or "?"))
end

-- `pips`: the stage pips known so far, by run id; `machines`: the machines of their running jobs;
-- `repo_pipelines`: offer the picker of the other pipelines of the repository Neovim is in;
-- `more`: older runs were left out, an empty last line offers loading them ("loading": they are
-- on their way); `release`: the runs are releases of a release pipeline
function M.render_runs(definition_name, runs, width, pips, machines, repo_pipelines, more, release)
  local view = new_view()
  add_header(view, definition_name, nil, nil, width, nil, nil, nil, nil, release)
  if repo_pipelines then
    add_line(view, { { "" } }, { kind = "nav", target = "repo_pipelines" },
      { { " Open other pipelines of this project", "WorkhorseBuildMeta" } })
  end
  add_separator(view, width)
  for _, run in ipairs(runs) do
    add_line(view, run_list_segments(run, width, pips and pips[run.id], machines and machines[run.id]),
      { kind = "run", run = run })
  end
  if #runs == 0 then
    add_line(view, { { indent(1) .. "No runs found", "WorkhorseBuildMeta" } })
  elseif more then
    -- Its text is virtual, so it never ends up in yanks or searches; <CR> on it loads more
    add_line(view, { { "" } }, { kind = "nav", target = "load_more" }, {
      more == "loading" and { "\u{f110} Loading…", "WorkhorseBuildMeta" } -- nf-fa-spinner
        or { release and "\u{f063} Load more releases..." or "\u{f063} Load more builds...", "WorkhorseBuildRunning" }, -- nf-fa-arrow_down
    })
  end
  return view
end

-- Tree line: the fold marker sits in the two columns before the icon, so children
-- (indented two more) line up their marker under the parent's icon
local function tree_segments(record, level, children_count, expanded, name_hl)
  local marker = children_count == 0 and "  " or (expanded and "▾ " or "▸ ")
  local icon, hl = builds_api.status_icon(record.state, record.result)
  return { { indent(level) }, { marker, "WorkhorseBuildMeta" }, { icon, hl }, { " " .. record.name, name_hl } }
end

-- Split `text` into lines of at most `max` display columns, breaking between words (a word
-- longer than a line, such as a URL, gets a line of its own)
local function wrap(text, max)
  local lines, current = {}, ""
  for word in text:gmatch("%S+") do
    local candidate = current == "" and word or (current .. " " .. word)
    if current ~= "" and vim.fn.strdisplaywidth(candidate) > max then
      table.insert(lines, current)
      current = word
    else
      current = candidate
    end
  end
  if current ~= "" then
    table.insert(lines, current)
  end
  return lines
end

-- "Errors" section of a run (like the summary on the web): its validation errors, e.g. the
-- broken YAML that kept a run from starting, each message wrapped under its icon
local function add_issues(view, issues, width)
  local errors = #vim.tbl_filter(function(i) return i.type == "error" end, issues)
  local title = errors > 0 and "Errors" or "Warnings"
  add_line(view, { { indent(1) .. title, "WorkhorseBuildTitle" }, { " " .. #issues, "WorkhorseBuildMeta" } })
  for _, issue in ipairs(issues) do
    local icon, hl = builds_api.status_icon("completed", issue.type == "error" and "failed" or "succeededWithIssues")
    local lead = indent(2) .. icon .. " "
    local pad = indent(2) .. string.rep(" ", vim.fn.strdisplaywidth(icon) + 1)
    local text_hl = issue.type == "error" and "WorkhorseLogError" or "WorkhorseLogWarning"
    local max = math.max(width - vim.fn.strdisplaywidth(lead) - 1, MIN_TITLE_WIDTH)
    for i, line in ipairs(wrap(issue.message, max)) do
      if i == 1 then
        add_line(view, { { indent(2) }, { icon, hl }, { " " }, { line, text_hl } })
      else
        add_line(view, { { pad }, { line, text_hl } })
      end
    end
  end
end

-- Run tree: stages > jobs > steps. `expanded` is a set of record ids whose
-- children are shown; the tree opens with its stages expanded to their jobs (builds/init.lua).
function M.render_stages(run, records, width, expanded, live)
  local streaming = live == "streaming"
  local view = new_view()
  local waiting = {}
  for _, w in ipairs(builds_api.awaiting_permission(records)) do
    if w.stage then
      waiting[w.stage.id] = true
    end
  end
  -- A finished run offers picking one of its stages to rerun (e.g. its deploy, for a rollback)
  -- The run info line names the machine only when the whole run ran on one; else each job line does
  -- A release offers deploying one of its stages instead
  local rerun = run.release and #releases_api.deployable_stages(records) > 0
    or (not run.release and #builds_api.rerunnable_stages(records) > 0)
  add_header(view, definition_of(run), run, nil, width, live, rerun, next(waiting) ~= nil,
    builds_api.run_machine(records), run.release)
  add_separator(view, width)
  local stages = builds_api.stages(records)
  local issues = builds_api.run_issues(run, records)
  if #issues > 0 then
    add_issues(view, issues, width)
    if #stages > 0 then
      add_line(view, { { "" } })
    end
  end
  for _, stage in ipairs(stages) do
    local jobs = builds_api.jobs_of_stage(records, stage)
    local stage_open = expanded[stage.id]
    local virt = duration_virt(stage)
    if waiting[stage.id] then
      virt = vim.list_extend({ { "needs permission ", "WorkhorseBuildRetry" } }, virt or {})
    end
    add_line(view, tree_segments(stage, 2, #jobs, stage_open, "WorkhorseBuildTitle"),
      { kind = "stage", record = stage, has_children = #jobs > 0 }, virt)
    if stage_open then
      for _, job in ipairs(jobs) do
        local steps = builds_api.steps_of_job(records, job)
        local job_open = expanded[job.id]
        add_line(view, tree_segments(job, 3, #steps, job_open),
          { kind = "job", record = job, has_children = #steps > 0 }, job_virt(job, builds_api.machine_of(records, job)))
        if job_open then
          for _, step in ipairs(steps) do
            local name_hl = not builds_api.has_log_view(step, streaming) and "WorkhorseBuildPending" or nil
            add_line(view, tree_segments(step, 4, 0, false, name_hl), { kind = "step", record = step, job = job },
              duration_virt(step))
          end
        end
      end
    end
  end
  return view
end

-- Header of the log view, at the top of the log buffer. `permit`: a stage of the run waits for a
-- pipeline permission
function M.render_log_header(run, stage, job, step, width, live, permit)
  local view = new_view()
  -- The log's stage can be rerun (classic pipelines pass a phase, which cannot), or deployed (a
  -- release's)
  local rerun = stage ~= nil
    and (run.release and releases_api.can_deploy(stage) or (not run.release and builds_api.can_rerun_stage(stage)))
  local machine = (job and job.workerName ~= "" and job.workerName) or (step and step.workerName ~= "" and step.workerName)
    or nil
  add_header(view, definition_of(run), run, { stage, job, step }, width, live, rerun, permit, machine, run.release)
  add_separator(view, width)
  return view
end

local log_markers = {
  { "##%[error%]", "WorkhorseLogError" },
  { "##%[warning%]", "WorkhorseLogWarning" },
  { "##%[section%]", "WorkhorseLogSection" },
  { "##%[command%]", "WorkhorseLogCommand" },
  { "##%[debug%]", "WorkhorseLogDebug" },
  { "##%[group%]", "WorkhorseLogSection" },
}

-- Render raw log lines, appended to `view` when given (e.g. a header)
function M.render_log(raw_lines, view)
  view = view or new_view()
  local strip = config.get().builds.strip_timestamps
  local ansi_state = ansi.new_state()
  for _, raw in ipairs(raw_lines) do
    local text = strip and raw:gsub("^%d+%-%d+%-%d+T[%d:%.]+Z ", "", 1) or raw
    -- ANSI color escapes (PowerShell, most CLI tools) become highlights and are not shown
    local spans
    text, spans, ansi_state = ansi.parse(text, ansi_state)
    local group
    for _, marker in ipairs(log_markers) do
      if text:find(marker[1]) then
        group = marker[2]
        break
      end
    end
    local lnum = add_line(view, { { text, group } })
    for _, span in ipairs(spans) do
      table.insert(view.hls, { lnum - 1, span[1], span[2], span[3] })
    end
  end
  return view
end

local function apply_decorations(bufnr, view, first_line)
  first_line = first_line or 0
  for _, h in ipairs(view.hls) do
    -- `h[5]` is an optional priority (e.g. word emphasis drawn over syntax colors)
    vim.api.nvim_buf_set_extmark(bufnr, ns, first_line + h[1], h[2], { end_col = h[3], hl_group = h[4], priority = h[5] })
  end
  -- Whole-line backgrounds (diff added/removed lines)
  for lnum, group in pairs(view.line_hls or {}) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, first_line + lnum - 1, 0, { line_hl_group = group, priority = 50 })
  end
  -- Virtual text inserted before the line's text (diff line numbers)
  for lnum, chunks in pairs(view.inline or {}) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, first_line + lnum - 1, 0, { virt_text = chunks, virt_text_pos = "inline" })
  end
  -- Virtual lines below a line (comment threads under a diff line)
  for lnum, lines in pairs(view.virt_lines or {}) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, first_line + lnum - 1, 0, { virt_lines = lines })
  end
  for lnum, chunks in pairs(view.virt) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, first_line + lnum - 1, 0, { virt_text = chunks, virt_text_pos = "right_align" })
  end
  for lnum, chunks in pairs(view.overlay or {}) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, first_line + lnum - 1, 0, { virt_text = chunks, virt_text_pos = "overlay" })
  end
end

-- Write `lines` over the buffer's, only the range where they differ (nothing when they are the
-- same); true when something was written. opts.join joins the change to the previous undo block,
-- opts.forget keeps it out of the undo history (clearing it)
local function write_changed(bufnr, lines, opts)
  local current = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local first = 1
  while first <= #current and first <= #lines and current[first] == lines[first] do
    first = first + 1
  end
  local last_current, last_new = #current, #lines
  while last_current >= first and last_new >= first and current[last_current] == lines[last_new] do
    last_current, last_new = last_current - 1, last_new - 1
  end
  if first > last_current and first > last_new then
    return false
  end
  local undolevels = vim.bo[bufnr].undolevels
  if opts.forget then
    vim.bo[bufnr].undolevels = -1
  elseif opts.join and vim.api.nvim_get_current_buf() == bufnr then
    -- Fails right after an undo (E790): then it is a change of its own
    pcall(vim.cmd.undojoin)
  end
  vim.api.nvim_buf_set_lines(bufnr, first - 1, last_current, false, vim.list_slice(lines, first, last_new))
  if opts.forget then
    vim.bo[bufnr].undolevels = undolevels
  end
  return true
end

-- Replace the whole buffer content with a view. opts.editable leaves the buffer modifiable and
-- writes only the lines that changed (see write_changed: opts.join, opts.forget), so the undo
-- history keeps the user's edits
function M.apply(bufnr, view, opts)
  opts = opts or {}
  vim.bo[bufnr].modifiable = true
  if opts.editable then
    write_changed(bufnr, view.lines, opts)
  else
    -- A read-only view has nothing to undo: kept out of the history
    local undolevels = vim.bo[bufnr].undolevels
    vim.bo[bufnr].undolevels = -1
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, view.lines)
    vim.bo[bufnr].undolevels = undolevels
    vim.bo[bufnr].modifiable = false
  end
  vim.bo[bufnr].modified = false
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(bufnr, pips_ns, 0, -1)
  apply_decorations(bufnr, view)
end

-- Replace lines [first, last) (0-based, end-exclusive; -1 for the end) with a view
function M.replace(bufnr, view, first, last)
  vim.api.nvim_buf_clear_namespace(bufnr, ns, first, last)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, first, last, false, view.lines)
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].modified = false
  apply_decorations(bufnr, view, first)
end

-- Append a view at the end of the buffer (used for streaming logs)
function M.append(bufnr, view)
  local count = vim.api.nvim_buf_line_count(bufnr)
  local empty = count == 1 and vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] == ""
  local first = empty and 0 or count
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, first, -1, false, view.lines)
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].modified = false
  apply_decorations(bufnr, view, first)
end

-- Set the stage pips of one run line
function M.set_pips(bufnr, lnum, chunks)
  if not vim.api.nvim_buf_is_valid(bufnr) or lnum > vim.api.nvim_buf_line_count(bufnr) or #chunks == 0 then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, pips_ns, lnum - 1, lnum)
  vim.api.nvim_buf_set_extmark(bufnr, pips_ns, lnum - 1, 0, { virt_text = chunks, virt_text_pos = "right_align" })
end

-- Redraw the line of a run in the runs list with its stage pips (and the machines of its running
-- jobs), its title cut to leave them room
function M.set_run_pips(bufnr, lnum, run, width, chunks, machines)
  if not vim.api.nvim_buf_is_valid(bufnr) or lnum > vim.api.nvim_buf_line_count(bufnr) then
    return
  end
  local view = new_view()
  add_line(view, run_list_segments(run, width, chunks, machines), { kind = "run", run = run })
  if vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] ~= view.lines[1] then
    M.replace(bufnr, view, lnum - 1, lnum)
  end
  M.set_pips(bufnr, lnum, M.run_list_virt(run, width, chunks, machines))
end

return M
