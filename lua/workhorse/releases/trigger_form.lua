-- The forms of the triggers of a release pipeline (releases/stage_trigger.lua,
-- releases/artifact_trigger.lua), on the form engine of the build forms (builds/form.lua):
-- "Key: value" lines under a heading, each field with its hint, its choices and its check; a
-- changed value shows what it was ([was ...]), a field that does not apply to the others' values
-- shows why it is ignored. <CR> / <leader><leader> lists the changes (ui/list_confirm.lua), then
-- puts the definition back with them (api/releases.lua update_definition: the definition as the
-- server has it then, changed by spec.apply).
local M = {}

local forms = require("workhorse.builds.form")
local releases_api = require("workhorse.api.releases")

local ns = vim.api.nvim_create_namespace("workhorse_release_trigger_form")

local function notify(msg, level)
  vim.notify("Workhorse: " .. msg, level or vim.log.levels.INFO)
end

local function hint(chunk_text, hl)
  return { "  " .. chunk_text, hl or "WorkhorseRunHint" }
end

-- Form state (forms.get): { spec (the form engine's), trigger_spec (M.open's), definition, fields = { field }, by_key = { [key lowercased] = field },
-- saving }. A field of the spec: { key, value (the original, as text), hint, choices = fn(form)
-- -> list, list (true: a comma-separated list), check = fn(value, values, form) -> error,
-- ignored = fn(values) -> why, same = fn(a, b) -> bool }

--- Parse the lines: { values = { [key lowercased] = value }, lnums = { [key lowercased] = lnum },
--- unknown = { lnum }, duplicates = { lnum } }
local function parse(form, lines)
  local result = { values = {}, lnums = {}, unknown = {}, duplicates = {} }
  for lnum, line in ipairs(lines) do
    if lnum > 1 and not line:match("^%s*$") and not line:match("^#") then
      local key, value = line:match("^([^:]+):%s?(.*)$")
      key = key and vim.trim(key):lower()
      if key and form.by_key[key] then
        if result.lnums[key] then
          table.insert(result.duplicates, lnum)
        end
        result.values[key] = vim.trim(value)
        result.lnums[key] = lnum
      else
        table.insert(result.unknown, lnum)
      end
    end
  end
  -- A missing line keeps the field as it was
  for key, field in pairs(form.by_key) do
    if result.values[key] == nil then
      result.values[key] = field.value
    end
  end
  return result
end

local function parse_buffer(bufnr)
  return parse(forms.get(bufnr), vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
end

local function same(field, a, b)
  if field.same then
    return field.same(a, b)
  end
  return vim.trim(a or "") == vim.trim(b or "")
end

local function ignored(field, values)
  return field.ignored and field.ignored(values) or nil
end

local function check(form, field, values)
  if ignored(field, values) or not field.check then
    return nil
  end
  return field.check(values[field.key:lower()], values, form)
end

-- Decoration ------------------------------------------------------------------

local function decorate(bufnr)
  local form = forms.get(bufnr)
  if not form then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local parsed = parse(form, lines)
  local function mark(lnum, opts)
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, lnum - 1, 0, opts)
  end
  mark(1, { end_col = #lines[1], hl_group = "WorkhorseBuildHeader" })
  if form.loading_hint then
    mark(1, { virt_text = { hint(form.loading_hint) } })
  end
  for key, lnum in pairs(parsed.lnums) do
    local field = form.by_key[key]
    local line = lines[lnum]
    mark(lnum, { end_col = line:find(":", 1, true), hl_group = "WorkhorseRunKey" })
    local value = parsed.values[key]
    local why = ignored(field, parsed.values)
    local virt
    if why then
      virt = { hint("ignored: " .. why, "WorkhorseBuildMeta") }
    else
      local err = check(form, field, parsed.values)
      if err then
        virt = { hint(err, "WorkhorseRunRequired") }
      elseif not same(field, value, field.value) then
        virt = { { "  [was " .. (field.value ~= "" and field.value or "empty"):sub(1, 60) .. "]", "DiagnosticWarn" } }
      elseif field.hint then
        virt = { hint(field.hint) }
      end
    end
    if virt then
      mark(lnum, { virt_text = virt })
    end
  end
  for _, lnum in ipairs(parsed.unknown) do
    mark(lnum, { virt_text = { { "  not a field of this form", "DiagnosticError" } } })
  end
  for _, lnum in ipairs(parsed.duplicates) do
    mark(lnum, { virt_text = { { "  given twice", "DiagnosticError" } } })
  end
end

-- Completion ------------------------------------------------------------------

local function field_choices(bufnr, lnum)
  local form = forms.get(bufnr)
  local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
  local key = line:match("^([^:]+):")
  local field = key and form.by_key[vim.trim(key):lower()]
  if not field or not field.choices then
    return nil
  end
  return field.choices(form), field.list == true
end

-- Submit ----------------------------------------------------------------------

local function submit(bufnr)
  local form = forms.get(bufnr)
  if not form then
    return
  end
  if form.saving then
    notify("Already saving", vim.log.levels.INFO)
    return
  end
  local parsed = parse_buffer(bufnr)
  local errors = {}
  for _, lnum in ipairs(parsed.unknown) do
    table.insert(errors, ("Line %d: not a field of this form"):format(lnum))
  end
  for _, lnum in ipairs(parsed.duplicates) do
    table.insert(errors, ("Line %d: a field given twice"):format(lnum))
  end
  local entries = {}
  for _, field in ipairs(form.fields) do
    local err = check(form, field, parsed.values)
    if err then
      table.insert(errors, field.key .. ": " .. err)
    elseif not ignored(field, parsed.values) then
      local value = parsed.values[field.key:lower()]
      if not same(field, value, field.value) then
        table.insert(entries, {
          text = ("%s: %s → %s"):format(field.key, field.value ~= "" and field.value or "(empty)",
            value ~= "" and value or "(empty)"),
          hl = "DiagnosticWarn",
        })
      end
    end
  end
  if #errors > 0 then
    notify("Cannot save:\n  " .. table.concat(errors, "\n  "), vim.log.levels.ERROR)
    return
  end
  if #entries == 0 then
    notify("No changes to apply")
    return
  end
  local spec = form.trigger_spec
  local change = spec.build(parsed.values, form)
  require("workhorse.ui.list_confirm").show(spec.confirm_title, entries, function(confirmed)
    if not confirmed or not forms.get(bufnr) then
      return
    end
    form.saving = true
    local done = require("workhorse.progress").start("Saving " .. spec.what)
    local applied, apply_err = true, nil
    releases_api.update_definition(form.definition.id, function(data)
      applied, apply_err = spec.apply(data, change)
    end, function(updated, err)
      done(err ~= nil or not updated)
      form.saving = false
      if not updated then
        notify("Failed to save " .. spec.what .. ": " .. tostring(err), vim.log.levels.ERROR)
        return
      end
      if applied == false then
        notify("Did not save " .. spec.what .. ": " .. tostring(apply_err or "not found"), vim.log.levels.ERROR)
        return
      end
      notify(("Saved %s (%d change%s)"):format(spec.what, #entries, #entries == 1 and "" or "s"))
      if forms.get(bufnr) then
        forms.close(bufnr)
      end
      if spec.on_saved then
        spec.on_saved()
      end
    end)
  end)
end

-- Open ------------------------------------------------------------------------

--- Open a trigger form. `spec`: { title (of the float), heading (line 1), name (of the buffer),
--- what ("the trigger of QA", for the messages), confirm_title, definition (a definition of
--- get_definition_full), fields = { field } (see above), build = fn(values, form) -> change,
--- apply = fn(data, change) -> false, error when it could not, on_saved }. Returns the form
function M.open(spec)
  local form = { trigger_spec = spec, definition = spec.definition, fields = spec.fields, by_key = {} }
  local lines = { spec.heading }
  for _, field in ipairs(spec.fields) do
    form.by_key[field.key:lower()] = field
    table.insert(lines, field.key .. ": " .. field.value)
  end
  local engine_spec = {
    title = spec.title,
    submit_desc = "save " .. spec.what,
    choices = field_choices,
    decorate = decorate,
    submit = submit,
  }
  local bufnr = forms.create(engine_spec, form, spec.name, lines)
  forms.show(bufnr, { 2, #lines[2] })
  form.bufnr = bufnr
  return form
end

-- Branches of the repositories of build pipelines, this session: [definition id] = { branch }
local branches = {}

--- The branches of the repository of the build pipeline of `artifact` (a build artifact of
--- get_definition_full), for completion: callback(branches) (empty when they can't be known: the
--- pipeline of another project, or not an Azure Repos Git repository)
function M.branches_of(artifact, callback)
  local id = artifact.definition_id and tonumber(artifact.definition_id)
  local cached = id and branches[id]
  -- Only this project's pipelines can be looked up (the build API calls are the project's)
  local project = require("workhorse.config").get().project
  local other_project = artifact.project_name and tostring(artifact.project_name):lower() ~= tostring(project):lower()
  if not id or other_project or tostring(artifact.type or ""):lower() ~= "build" then
    return vim.schedule(function()
      callback({})
    end)
  end
  if cached then
    return vim.schedule(function()
      callback(cached)
    end)
  end
  local builds_api = require("workhorse.api.builds")
  builds_api.get_definition(id, function(definition)
    local repo = definition and definition.repository or {}
    if repo.type ~= "TfsGit" or not repo.id then
      return callback({})
    end
    builds_api.list_branches(repo.id, function(list)
      if list then
        table.sort(list, function(a, b)
          return a:lower() < b:lower()
        end)
        branches[id] = list
      end
      callback(list or {})
    end)
  end)
end

--- Redraw the form (e.g. its choices arrived)
function M.refresh(form)
  if form.bufnr and forms.get(form.bufnr) == form then
    decorate(form.bufnr)
    forms.refresh_completion(form.bufnr)
  end
end

return M
