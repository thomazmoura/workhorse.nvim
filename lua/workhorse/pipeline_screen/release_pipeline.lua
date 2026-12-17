-- Pipeline tab of the screen of a release pipeline (pipeline_screen/init.lua): how a release
-- flows, as a read-only tree drawn with the tree guides (buffer_tree/guides.lua):
--
--   MyApp-Deploy
--   ───── ◇ ─────
--   _MyApp-CI                 build · MyApp-CI · continuous deployment: main
--   ├─ Dev                    after release
--   │  ├─ QA                  after Dev
--   │  │  └─ Prod             after QA, UAT · scheduled weekdays 03:00 UTC
--   │  └─ UAT                 after Dev
--   │     └─ Prod             also after UAT
--   └─ Hotfix                 manual
--
-- The artifacts are the first level (the stages hang off the primary one): under it the stages
-- deployed when a release is created ("after release") or only by hand (manual, their connector
-- muted: WorkhorseTreeMuted), then under each stage the stages deployed after it. A stage waiting
-- for several stages shows under each of them; its own stages only under the first.
--
-- <CR> on an artifact opens the form of its continuous deployment trigger
-- (releases/artifact_trigger.lua), on a stage the form of its pre-deployment trigger
-- (releases/stage_trigger.lua); each form saves on its own, then the tree is reloaded.
local M = {}

local screen = require("workhorse.pipeline_screen")
local releases_api = require("workhorse.api.releases")
local guides = require("workhorse.buffer_tree.guides")
local text = require("workhorse.releases.trigger_text")

local ns = vim.api.nvim_create_namespace("workhorse_release_pipeline")

local notify = screen.notify

-- The tab is only changed by rendering it (pipeline_screen/init.lua keeps it unmodifiable)
M.readonly = true

-- Per-buffer state: { definition (shared with the screen), loading, loaded, rendered (the
-- definition revision rendered), nodes = { [lnum] = node } }; a node is { kind = "artifact",
-- artifact } or { kind = "stage", stage, repeated (shown already, under another stage), muted,
-- parent (stage name) }
local buffers = {}

-- Tree ---------------------------------------------------------------------------

-- The lines (below the title) and their nodes
local function build(definition)
  local stages = definition.stages or {}
  local by_name = {}
  for _, stage in ipairs(stages) do
    by_name[tostring(stage.name):lower()] = stage
  end
  -- [stage name lowercased] = the stages deployed after it; roots: the others
  local children, roots = {}, {}
  for _, stage in ipairs(stages) do
    local placed = false
    if stage.trigger == "stage" then
      for _, name in ipairs(stage.after) do
        local key = name:lower()
        if by_name[key] and by_name[key] ~= stage then
          children[key] = children[key] or {}
          table.insert(children[key], stage)
          placed = true
        end
      end
    end
    -- Waiting for stages that are not there (or none): under the artifact, like the others
    if not placed then
      table.insert(roots, stage)
    end
  end

  local lines, nodes = {}, {}
  local expanded = {}
  local function walk(stage, level, parent)
    local repeated = expanded[stage.id] == true
    table.insert(lines, guides.prefix(level) .. stage.name)
    nodes[#lines] = { kind = "stage", stage = stage, repeated = repeated, muted = stage.trigger == "manual",
      parent = parent }
    if repeated then
      return
    end
    -- Marked before its children: a cycle ends on a repeat
    expanded[stage.id] = true
    for _, child in ipairs(children[tostring(stage.name):lower()] or {}) do
      walk(child, level + 1, stage.name)
    end
  end

  local artifacts = definition.artifacts or {}
  if #artifacts == 0 and #stages > 0 then
    table.insert(lines, "(no artifact)")
    nodes[#lines] = { kind = "none" }
  end
  for i, artifact in ipairs(artifacts) do
    table.insert(lines, artifact.alias)
    nodes[#lines] = { kind = "artifact", artifact = artifact }
    if i == 1 then
      for _, stage in ipairs(roots) do
        walk(stage, 1, nil)
      end
    end
  end
  if #artifacts == 0 and #stages > 0 then
    for _, stage in ipairs(roots) do
      walk(stage, 1, nil)
    end
  end
  return lines, nodes
end

local function render(bufnr)
  local state = buffers[bufnr]
  local lines, nodes = build(state.definition)
  -- Buffer line i + 1: line 1 is the title
  state.nodes = {}
  for i, node in pairs(nodes) do
    state.nodes[i + 1] = node
  end
  state.loaded = true
  state.rendered = state.definition.revision
  screen.set_content(bufnr, #lines > 0 and lines or { "" })
  screen.decorate(bufnr)
end

-- Decoration ---------------------------------------------------------------------

function M.decorate(bufnr)
  local state = buffers[bufnr]
  if not state or not state.loaded then
    return
  end
  -- The definition changed under it (the Settings tab saved, the other tab reloaded): render
  -- it again (which decorates)
  if state.definition.revision ~= state.rendered then
    return render(bufnr)
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local function mark(lnum, opts)
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, lnum - 1, 0, opts)
  end
  if not next(state.nodes) then
    screen.line_hint(bufnr, 2, "no artifacts and no stages")
  end
  for lnum, node in pairs(state.nodes) do
    local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
    local indent = #line:match("^%s*")
    if node.kind == "artifact" then
      mark(lnum, { col = indent, end_col = #line, hl_group = "WorkhorseBuildTitle" })
      mark(lnum, { virt_text = { { "  " .. text.cd_summary(node.artifact), "WorkhorseBuildMeta" } } })
    elseif node.kind == "stage" then
      if node.repeated then
        mark(lnum, { col = indent, end_col = #line, hl_group = "WorkhorseBuildMeta" })
        mark(lnum, { virt_text = { { "  also after " .. (node.parent or "?"), "WorkhorseBuildMeta" } } })
      else
        mark(lnum, { virt_text = { { "  " .. text.stage_summary(node.stage), "WorkhorseBuildMeta" } } })
      end
    elseif node.kind == "none" then
      mark(lnum, { col = 0, end_col = #line, hl_group = "WorkhorseBuildMeta" })
    end
  end
  guides.draw(bufnr, {
    boundary = function()
      return false
    end,
    muted = function(lnum)
      local node = state.nodes[lnum]
      return node ~= nil and node.muted == true
    end,
  })
end

-- Loading ------------------------------------------------------------------------

local function load(bufnr)
  local state = buffers[bufnr]
  state.loading = true
  releases_api.get_definition_full(state.definition.id, function(fresh, err)
    if not buffers[bufnr] or not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    state.loading = false
    if not fresh then
      notify("Failed to load the release pipeline " .. state.definition.name .. ": " .. tostring(err),
        vim.log.levels.ERROR)
      return
    end
    -- Rendered (and decorated) by the update: the definition's revision changed
    state.loaded = true
    state.rendered = nil
    screen.update_definition(state.definition.id, fresh)
    if state.rendered == nil then
      render(bufnr)
    end
  end)
end

-- <CR> ---------------------------------------------------------------------------

--- Open the form of the trigger of the node on line `lnum`
function M.enter(bufnr, lnum)
  local state = buffers[bufnr]
  local node = state and state.nodes and state.nodes[lnum]
  if not node or (node.kind ~= "artifact" and node.kind ~= "stage") then
    return
  end
  if state.loading then
    notify("The release pipeline is still loading")
    return
  end
  local function saved()
    if buffers[bufnr] and vim.api.nvim_buf_is_valid(bufnr) then
      load(bufnr)
    end
  end
  if node.kind == "artifact" then
    if tostring(node.artifact.type or ""):lower() ~= "build" then
      notify("Only the continuous deployment of build artifacts is edited here (this one is "
        .. tostring(node.artifact.type or "unknown") .. ")", vim.log.levels.WARN)
      return
    end
    require("workhorse.releases.artifact_trigger").open(state.definition, node.artifact, saved)
  else
    require("workhorse.releases.stage_trigger").open(state.definition, node.stage, saved)
  end
end

-- Tab interface (pipeline_screen/init.lua) ----------------------------------------

function M.prepare()
  return nil, "Nothing to send from this tab: <CR> on an artifact or a stage edits its trigger"
end

function M.pending()
  return false
end

function M.saving()
  return false
end

function M.reload(bufnr)
  load(bufnr)
end

function M.choices()
  return nil
end

function M.start()
  return nil
end

--- Set up the Pipeline tab `bufnr` of release pipeline `definition` (loaded by M.reload)
function M.attach(bufnr, definition)
  buffers[bufnr] = { definition = definition, nodes = {} }
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = bufnr,
    callback = function()
      buffers[bufnr] = nil
    end,
  })
end

return M
