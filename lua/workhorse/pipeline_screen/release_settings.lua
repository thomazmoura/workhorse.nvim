-- Settings tab of the screen of a release pipeline (pipeline_screen/init.lua; its Variables tab
-- is the build pipelines' one): "Key: value" lines like the build pipelines' Settings tab
-- (pipeline_screen/settings.lua):
--
--   Name: MyApp-Deploy
--   Folder: \Infra
--   Status: enabled
--   Description: Deploys MyApp to the test and production servers
--
-- Status is enabled or disabled (a disabled release pipeline creates no releases); it is only
-- shown when the server has that setting. The description's line breaks show as "\n". A changed
-- value shows what it was ("[was ...]"); a missing line keeps the setting as it is. Saving lists
-- the changes, then puts the definition back with them (api/releases.lua update_definition).
local M = {}

local screen = require("workhorse.pipeline_screen")
local releases_api = require("workhorse.api.releases")
local fields = require("workhorse.builds.definition_fields")

local ns = vim.api.nvim_create_namespace("workhorse_release_settings")

local notify = screen.notify
local hint = fields.hint

local FIELDS = {
  { id = "name", key = "Name" },
  { id = "folder", key = "Folder" },
  { id = "status", key = "Status" },
  { id = "description", key = "Description" },
}
local FIELD_BY_KEY = {}
for _, field in ipairs(FIELDS) do
  FIELD_BY_KEY[field.key:lower()] = field.id
end

local STATUSES = { "enabled", "disabled" }

-- Per-buffer state: { definition (shared with the screen), folders, loading, loaded, saving }
local buffers = {}

-- Values -----------------------------------------------------------------------

-- Fields of the definition: Status only when the server has the setting
local function fields_of(definition)
  return vim.tbl_filter(function(field)
    return field.id ~= "status" or definition.disabled ~= nil
  end, FIELDS)
end

local function escape(text)
  return ((text or ""):gsub("\r\n", "\n"):gsub("\\", "\\\\"):gsub("\n", "\\n"))
end

local function unescape(text)
  return ((text or ""):gsub("\\(.)", function(c)
    return c == "n" and "\n" or c
  end))
end

-- The values of the definition, as the lines show them
local function originals(definition)
  return {
    name = definition.name or "",
    folder = definition.path or "\\",
    status = definition.disabled and "disabled" or "enabled",
    description = escape(definition.description),
  }
end

local function comparable(id, value)
  value = value or ""
  if id == "folder" then
    return fields.normalize_folder(value):lower()
  elseif id == "status" then
    return value:lower()
  end
  return value
end

--- Parse the lines below the title into { [field id] = value, lnums, unknown, unknown_lnums,
--- duplicates }
local function parse(bufnr)
  local lines, offset = screen.content_lines(bufnr)
  local result = { lnums = {}, unknown = {}, unknown_lnums = {} }
  for i, line in ipairs(lines) do
    local lnum = offset + i
    if not line:match("^%s*$") and not line:match("^#") then
      local key, value = line:match("^([^:]+):%s?(.*)$")
      local id = key and FIELD_BY_KEY[vim.trim(key):lower()]
      if id then
        if result.lnums[id] then
          result.duplicates = result.duplicates or {}
          table.insert(result.duplicates, lnum)
        end
        result[id] = vim.trim(value)
        result.lnums[id] = lnum
      else
        table.insert(result.unknown, line)
        table.insert(result.unknown_lnums, lnum)
      end
    end
  end
  return result
end

local function changed(definition, parsed, id)
  return parsed.lnums[id] ~= nil and comparable(id, parsed[id]) ~= comparable(id, originals(definition)[id])
end

local function render(bufnr)
  local state = buffers[bufnr]
  local values = originals(state.definition)
  local lines = {}
  for _, field in ipairs(fields_of(state.definition)) do
    table.insert(lines, field.key .. ": " .. values[field.id])
  end
  screen.set_content(bufnr, lines)
  state.loaded = true
  screen.update_modified(bufnr)
  screen.decorate(bufnr)
end

-- Changes ------------------------------------------------------------------------

-- The value to send for field `id`, or nil and an error
local function resolve(id, value)
  if id == "name" then
    if value == "" then
      return nil, "The name cannot be emptied"
    end
    return value
  elseif id == "folder" then
    return fields.normalize_folder(value)
  elseif id == "status" then
    value = value:lower()
    if not vim.tbl_contains(STATUSES, value) then
      return nil, "Status is enabled or disabled, not " .. (value ~= "" and value or "empty")
    end
    return value
  elseif id == "description" then
    return unescape(value)
  end
end

local function detect(bufnr)
  local state = buffers[bufnr]
  local definition = state.definition
  local parsed = parse(bufnr)
  local errors, changes = {}, {}
  for i, line in ipairs(parsed.unknown) do
    table.insert(errors, ("Line %d: not a setting: %s"):format(parsed.unknown_lnums[i], vim.trim(line)))
  end
  for _, lnum in ipairs(parsed.duplicates or {}) do
    table.insert(errors, ("Line %d: a setting given twice"):format(lnum))
  end
  local before = originals(definition)
  for _, field in ipairs(fields_of(definition)) do
    local id = field.id
    if changed(definition, parsed, id) then
      local value, err = resolve(id, parsed[id])
      if err then
        table.insert(errors, err)
      else
        table.insert(changes, { id = id, key = field.key, before = before[id], after = parsed[id], value = value })
      end
    end
  end
  return changes, errors
end

local function apply_changes(data, changes)
  for _, change in ipairs(changes) do
    if change.id == "name" then
      data.name = change.value
    elseif change.id == "folder" then
      data.path = change.value
    elseif change.id == "status" then
      data.isDisabled = change.value == "disabled"
    elseif change.id == "description" then
      data.description = change.value
    end
  end
end

-- Decoration ---------------------------------------------------------------------

function M.decorate(bufnr)
  local state = buffers[bufnr]
  if not state or not state.loaded then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local definition = state.definition
  local parsed = parse(bufnr)
  local before = originals(definition)
  local hints = {
    folder = { hint("\\ is the root") },
    status = { hint("a disabled release pipeline creates no releases") },
    description = { hint("\\n is a line break") },
  }
  if parsed.status and not vim.tbl_contains(STATUSES, parsed.status:lower()) then
    hints.status = { hint("enabled or disabled", "WorkhorseRunRequired") }
  end
  if (parsed.name or "") == "" then
    hints.name = { hint("cannot be emptied", "WorkhorseRunRequired") }
  end
  local function mark(lnum, opts)
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, lnum - 1, 0, opts)
  end
  for id, lnum in pairs(parsed.lnums) do
    local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
    local colon = line:find(":", 1, true)
    mark(lnum, { col = #line:match("^%s*"), end_col = colon, hl_group = "WorkhorseRunKey" })
    local virt = hints[id] or {}
    if changed(definition, parsed, id) then
      local was = before[id] ~= "" and before[id] or "none"
      virt = { { "  [was " .. was:sub(1, 60) .. "]", "DiagnosticWarn" } }
      for _, chunk in ipairs(hints[id] or {}) do
        if chunk[2] == "WorkhorseRunRequired" then
          table.insert(virt, chunk)
        end
      end
    end
    if #virt > 0 then
      mark(lnum, { virt_text = virt })
    end
  end
  for _, lnum in ipairs(parsed.unknown_lnums) do
    mark(lnum, { virt_text = { { "  not a setting", "DiagnosticError" } } })
  end
  for _, lnum in ipairs(parsed.duplicates or {}) do
    mark(lnum, { virt_text = { { "  given twice", "DiagnosticError" } } })
  end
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
    screen.update_definition(state.definition.id, fresh)
    render(bufnr)
  end)
end

-- Saving -------------------------------------------------------------------------

--- The changes of the tab to save: { entries, apply(callback) } (nil when there are none), or nil
--- and an error
function M.prepare(bufnr)
  local state = buffers[bufnr]
  if not state or (not state.loaded and not state.loading) then
    return nil
  end
  if state.loading then
    return nil, "The release pipeline is still loading"
  end
  if state.saving then
    return nil, "Already saving the settings"
  end
  local changes, errors = detect(bufnr)
  if #errors > 0 then
    return nil, table.concat(errors, "\n")
  end
  if #changes == 0 then
    return nil
  end
  local entries = {}
  for _, change in ipairs(changes) do
    table.insert(entries, {
      text = ("%s: %s → %s"):format(change.key, change.before ~= "" and change.before or "(none)",
        change.after ~= "" and change.after or "(none)"),
      hl = "DiagnosticWarn",
    })
  end
  local definition = state.definition
  local old_name, old_path = definition.name, definition.path
  local function apply(callback)
    state.saving = true
    releases_api.update_definition(definition.id, function(data)
      apply_changes(data, changes)
    end, function(updated, err)
      state.saving = false
      if updated then
        notify(("Saved the settings of %s (%d change%s)"):format(updated.name or definition.name, #changes,
          #changes == 1 and "" or "s"))
      else
        notify("Failed to save the settings: " .. tostring(err), vim.log.levels.ERROR)
      end
      if vim.api.nvim_buf_is_valid(bufnr) and buffers[bufnr] then
        if updated then
          releases_api.get_definition_full(definition.id, function(fresh)
            if fresh then
              screen.update_definition(definition.id, fresh)
              if fresh.name ~= old_name or fresh.path ~= old_path then
                screen.renamed(definition)
              end
            end
            if buffers[bufnr] and vim.api.nvim_buf_is_valid(bufnr) then
              render(bufnr)
            end
          end)
        else
          screen.update_modified(bufnr)
        end
      end
      callback()
    end)
  end
  return { entries = entries, apply = apply }
end

-- Buffer -------------------------------------------------------------------------

function M.pending(bufnr)
  local state = buffers[bufnr]
  if not state or not state.loaded or state.loading then
    return false
  end
  local changes, errors = detect(bufnr)
  return #changes > 0 or #errors > 0
end

function M.saving(bufnr)
  return buffers[bufnr] ~= nil and buffers[bufnr].saving == true
end

function M.reload(bufnr)
  load(bufnr)
end

-- Completion: the field's choices; the keys of the missing fields on a line without its ":"
function M.choices(bufnr, lnum)
  local state = buffers[bufnr]
  if not state then
    return nil
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
  local parsed = parse(bufnr)
  if not line:find(":", 1, true) then
    local keys = {}
    for _, field in ipairs(fields_of(state.definition)) do
      if not parsed.lnums[field.id] then
        table.insert(keys, field.key .. ": ")
      end
    end
    return keys
  end
  local id = FIELD_BY_KEY[vim.trim(line:match("^([^:]+)") or ""):lower()]
  if id == "status" then
    return STATUSES
  elseif id == "folder" then
    return state.folders or {}
  end
  return nil
end

function M.start(line)
  if not line:find(":", 1, true) then
    return #line:match("^%s*")
  end
end

--- Set up the Settings tab `bufnr` of release pipeline `definition` (loaded by M.reload)
function M.attach(bufnr, definition)
  local state = { definition = definition }
  buffers[bufnr] = state
  -- The folders of the release pipelines, for the Folder line
  releases_api.list_definitions(function(definitions)
    if buffers[bufnr] ~= state then
      return
    end
    local seen, folders = { ["\\"] = true }, { "\\" }
    for _, d in ipairs(definitions or {}) do
      if not seen[d.path] then
        seen[d.path] = true
        table.insert(folders, d.path)
      end
    end
    table.sort(folders, function(a, b)
      return a:lower() < b:lower()
    end)
    state.folders = folders
    require("workhorse.ui.choices").refresh(bufnr)
  end, { silent = true })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = bufnr,
    callback = function()
      buffers[bufnr] = nil
    end,
  })
end

return M
