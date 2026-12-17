-- "Create release" form of a release pipeline (classic release definition): a description and
-- the version of each of its artifacts, as "name: value" lines on the form engine of the build
-- forms (builds/form.lua):
--
--   New release of MyApp-Deploy
--   Description: hotfix for the login page
--   _MyApp-CI: 20261216.3
--
-- Typing a version shows the versions the web's "Create a new release" offers for that artifact
-- (api/releases.lua artifact_versions); each one starts on its default version, or on the version
-- of the release it was opened from ("Create release" on a release). <CR> (normal mode) or
-- <leader><leader> creates the release after a confirmation, then opens it.
local M = {}

local releases_api = require("workhorse.api.releases")
local forms = require("workhorse.builds.form")

local ns = vim.api.nvim_create_namespace("workhorse_new_release")

local DESCRIPTION = "Description"

-- Form state (see forms.get): { definition_id, name, artifacts = { { alias, default, versions,
-- error } } (nil while loading), load_error, initial = { [alias] = version name }, creating }

local function hint(text, hl)
  return { "  " .. text, hl or "WorkhorseRunHint" }
end

-- The artifact of `alias` (case aside)
local function artifact_of(form, alias)
  alias = (alias or ""):lower()
  for _, a in ipairs(form.artifacts or {}) do
    if tostring(a.alias):lower() == alias then
      return a
    end
  end
end

-- The version of `artifact` named `name` (its build number, or its id)
local function version_of(artifact, name)
  for _, v in ipairs(artifact.versions or {}) do
    if v.name == name or v.id == name then
      return v
    end
  end
  if artifact.default and (artifact.default.name == name or artifact.default.id == name) then
    return artifact.default
  end
end

--- Parse the form lines (the title first): { description, versions = { [alias] = value },
--- lnums = { [key lowercased] = lnum }, unknown = { { lnum, line } } }
local function parse(form, lines)
  local result = { versions = {}, lnums = {}, unknown = {} }
  for lnum, line in ipairs(lines) do
    if lnum > 1 and not line:match("^%s*$") and not line:match("^#") then
      local key, value = line:match("^([^:]+):%s?(.*)$")
      key = key and vim.trim(key)
      if key and key:lower() == DESCRIPTION:lower() then
        result.description = vim.trim(value)
        result.lnums[key:lower()] = lnum
      elseif key and (not form.artifacts or artifact_of(form, key)) then
        result.versions[key:lower()] = vim.trim(value)
        result.lnums[key:lower()] = lnum
      else
        table.insert(result.unknown, { lnum, line })
      end
    end
  end
  return result
end

local function parse_buffer(bufnr)
  return parse(forms.get(bufnr), vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
end

-- The key of the line `lnum`, lowercased
local function key_at(parsed, lnum)
  for key, l in pairs(parsed.lnums) do
    if l == lnum then
      return key
    end
  end
end

-- Completion ------------------------------------------------------------------

local function field_choices(bufnr, lnum)
  local form = forms.get(bufnr)
  local key = key_at(parse_buffer(bufnr), lnum)
  local artifact = key and artifact_of(form, key)
  if not artifact then
    return nil
  end
  return vim.tbl_map(function(v)
    return v.name or v.id
  end, artifact.versions or {})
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
  if not form.artifacts then
    mark(1, { virt_text = { hint(form.load_error and ("versions not loaded: " .. form.load_error) or "loading the artifact versions...",
      form.load_error and "WorkhorseRunRequired" or nil) } })
  end
  for key, lnum in pairs(parsed.lnums) do
    local line = lines[lnum]
    local colon = line:find(":", 1, true)
    mark(lnum, { end_col = colon, hl_group = "WorkhorseRunKey" })
    local artifact = artifact_of(form, key)
    local virt
    if key == DESCRIPTION:lower() then
      virt = { hint("optional") }
    elseif artifact then
      local value = parsed.versions[key]
      local version = value ~= "" and version_of(artifact, value) or nil
      if artifact.error then
        virt = { hint(artifact.error, "WorkhorseRunRequired") }
      elseif value == "" then
        virt = { hint(artifact.default and ("empty: the default, " .. (artifact.default.name or artifact.default.id))
          or "required", artifact.default and nil or "WorkhorseRunRequired") }
      elseif not version then
        virt = { hint("unknown version", "WorkhorseRunRequired") }
      elseif version.branch then
        virt = { { "  " .. version.branch:gsub("^refs/heads/", ""), "WorkhorseBuildBranch" } }
      end
    end
    if virt then
      mark(lnum, { virt_text = virt })
    end
  end
  for _, entry in ipairs(parsed.unknown) do
    mark(entry[1], { virt_text = { { "  not an artifact of this release pipeline", "DiagnosticError" } } })
  end
end

-- Lines ---------------------------------------------------------------------------

-- The artifact lines, once the versions arrived: one per artifact, after the description (a
-- version typed meanwhile stays)
local function fill_artifacts(bufnr)
  local form = forms.get(bufnr)
  local parsed = parse_buffer(bufnr)
  local lines = {}
  for _, a in ipairs(form.artifacts or {}) do
    local typed = parsed.versions[tostring(a.alias):lower()]
    local value = typed or form.initial[tostring(a.alias):lower()] or (a.default and (a.default.name or a.default.id)) or ""
    table.insert(lines, a.alias .. ": " .. value)
  end
  local description_lnum = parsed.lnums[DESCRIPTION:lower()] or 1
  -- The lines after the description are the artifacts'
  vim.api.nvim_buf_set_lines(bufnr, description_lnum, -1, false, lines)
  vim.bo[bufnr].modified = false
end

-- Submit ----------------------------------------------------------------------

-- What to send, or a list of errors
local function collect(form, parsed)
  local errors = {}
  for _, entry in ipairs(parsed.unknown) do
    table.insert(errors, "Line " .. entry[1] .. ": not an artifact of this release pipeline: " .. entry[2])
  end
  local artifacts = {}
  for _, a in ipairs(form.artifacts or {}) do
    local value = parsed.versions[tostring(a.alias):lower()] or ""
    local version = value ~= "" and version_of(a, value) or (value == "" and a.default) or nil
    if version then
      table.insert(artifacts, { alias = a.alias, id = version.id, name = version.name })
    elseif value ~= "" then
      table.insert(errors, a.alias .. ": unknown version " .. value)
    elseif a.error then
      table.insert(errors, a.alias .. ": " .. a.error)
    else
      table.insert(errors, a.alias .. ": no version to release")
    end
  end
  if #errors > 0 then
    return nil, errors
  end
  return { description = parsed.description or "", artifacts = artifacts }
end

--- Create the release described by the form `bufnr`, after a confirmation
function M.submit(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local form = forms.get(bufnr)
  if not form then
    return
  end
  if form.creating then
    vim.notify("Workhorse: Already creating this release", vim.log.levels.INFO)
    return
  end
  if not form.artifacts and not form.load_error then
    vim.notify("Workhorse: The artifact versions are still loading", vim.log.levels.INFO)
    return
  end
  local opts, errors = collect(form, parse_buffer(bufnr))
  if not opts then
    vim.notify("Workhorse: Cannot create the release:\n  " .. table.concat(errors, "\n  "), vim.log.levels.ERROR)
    return
  end
  local versions = vim.tbl_map(function(a)
    return a.alias .. " " .. (a.name or a.id)
  end, opts.artifacts)
  local prompt = "Create a release of " .. form.name
    .. (#versions > 0 and (" with " .. table.concat(versions, ", ")) or "") .. "?"
  if vim.fn.confirm(prompt, "&Yes\n&No", 1) ~= 1 then
    return
  end
  form.creating = true
  local done = require("workhorse.progress").start("Creating the release")
  releases_api.create_release(form.definition_id, opts, function(run, err)
    done(err ~= nil or not run)
    if forms.get(bufnr) then
      forms.get(bufnr).creating = false
    end
    if not run then
      vim.notify("Workhorse: Failed to create the release: " .. tostring(err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    vim.notify("Workhorse: Created " .. (run.build_number or "the release") .. " of " .. form.name, vim.log.levels.INFO)
    forms.close(bufnr)
    run.definition_name = run.definition_name or form.name
    require("workhorse.builds").open_run(run, nil, { watch = true })
  end)
end

-- Open ------------------------------------------------------------------------

local spec = {
  title = " Workhorse: new release ",
  submit_desc = "create the release",
  choices = field_choices,
  decorate = decorate,
  submit = function(bufnr)
    M.submit(bufnr)
  end,
}

--- Open the form to create a release of release pipeline `definition_id` ("release:<id>").
--- `from` (optional): a release (a run of api/releases.lua) whose description and artifact
--- versions the form starts with
function M.open(definition_id, name, from)
  local initial = {}
  for _, a in ipairs(from and from.artifacts or {}) do
    initial[tostring(a.alias):lower()] = a.name or a.id
  end
  local form = {
    definition_id = definition_id,
    name = name or ("release pipeline " .. releases_api.number(definition_id)),
    initial = initial,
  }
  local lines = { "New release of " .. form.name, DESCRIPTION .. ": " .. (from and from.description or "") }
  local bufnr = forms.create(spec, form, "Workhorse|new-release", lines)
  forms.show(bufnr, { 2, #lines[2] })
  releases_api.artifact_versions(definition_id, function(artifacts, err)
    if forms.get(bufnr) ~= form then
      return
    end
    if not artifacts then
      form.load_error = tostring(err or "unknown error")
    else
      form.artifacts = artifacts
      fill_artifacts(bufnr)
    end
    decorate(bufnr)
    forms.refresh_completion(bufnr)
  end)
end

return M
