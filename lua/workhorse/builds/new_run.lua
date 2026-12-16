-- "Run new build" form: a buffer with the branch, the YAML runtime parameters and
-- the variables settable at queue time of a pipeline, one "name: value" line each.
-- <Tab>/<S-Tab> move between the values, typing in the branch or a field with choices
-- shows them, and <CR> (normal mode) or <leader><leader> queues the run after a confirmation.
-- Only values that differ from the pipeline's defaults are sent. The form engine (completion,
-- navigation, window) is builds/form.lua.
local M = {}

local builds_api = require("workhorse.api.builds")
local config = require("workhorse.config")
local yaml = require("workhorse.builds.yaml")
local forms = require("workhorse.builds.form")

local ns = vim.api.nvim_create_namespace("workhorse_new_run")

-- Section headers; "Branch:" sits above them
local PARAMETERS = "Parameters"
local VARIABLES = "Variables"

-- Form state (see forms.get): { definition, params, params_error, branches, environments,
-- all_tags, queuing, prev }

-- Text shown for a parameter value: defaults of object parameters become one-line JSON,
-- newlines in strings are shown as \n
local function display_value(value)
  if value == nil or value == vim.NIL then
    return ""
  elseif type(value) == "table" then
    return yaml.encode(value)
  end
  return (tostring(value):gsub("\n", "\\n"))
end

local function short_branch(ref)
  return (ref or ""):gsub("^refs/heads/", "")
end

-- Whether two branch names are the same branch (Azure Repos refs ignore case)
local function same_branch(a, b)
  return a ~= nil and b ~= nil and short_branch(a):lower() == short_branch(b):lower()
end

--- Whether the branches of the form's repository are known and `branch` is not one of them
function M.is_unknown_branch(form, branch)
  if not form.branches then
    return false
  end
  for _, b in ipairs(form.branches) do
    if same_branch(b, branch) then
      return false
    end
  end
  return true
end

-- Lines of the form, with the values of `values` ({ branch, params = {}, variables = {} })
-- winning over the defaults
local function build_lines(form, values)
  values = values or { params = {}, variables = {} }
  local lines = {
    "Run new build: " .. form.definition.name,
    "Branch: " .. (values.branch or short_branch(form.definition.repository.default_branch)),
  }
  if form.params_error then
    vim.list_extend(lines, { "", PARAMETERS, "# Could not read the runtime parameters: " .. form.params_error })
  elseif #form.params > 0 then
    vim.list_extend(lines, { "", PARAMETERS })
    for _, p in ipairs(form.params) do
      table.insert(lines, p.name .. ": " .. (values.params[p.name] or display_value(p.default)))
    end
  end
  if #form.definition.variables > 0 then
    vim.list_extend(lines, { "", VARIABLES })
    for _, v in ipairs(form.definition.variables) do
      table.insert(lines, v.name .. ": " .. (values.variables[v.name] or v.value))
    end
  end
  table.insert(lines, "")
  return lines
end

--- Parse the form lines (the title first) into { branch, params = { [name] = value },
--- variables = {...}, lnums = { [section .. name] = lnum }, unknown = { "line" } }
function M.parse_lines(lines)
  local result = { params = {}, variables = {}, lnums = {}, unknown = {} }
  local section
  for lnum, line in ipairs(lines) do
    if line == PARAMETERS then
      section = "params"
    elseif line == VARIABLES then
      section = "variables"
    elseif lnum > 1 and not line:match("^%s*$") and not line:match("^#") then
      local key, value = line:match("^([^:]+):%s?(.*)$")
      key = key and vim.trim(key)
      value = value and vim.trim(value)
      if not key then
        table.insert(result.unknown, line)
      elseif not section and key:lower() == "branch" then
        result.branch = value
        result.lnums.branch = lnum
      elseif section then
        result[section][key] = value
        result.lnums[section .. ":" .. key] = lnum
      else
        table.insert(result.unknown, line)
      end
    end
  end
  return result
end

local function param_by_name(form, name)
  for _, p in ipairs(form.params) do
    if p.name == name then
      return p
    end
  end
end

local function variable_by_name(form, name)
  for _, v in ipairs(form.definition.variables) do
    if v.name == name then
      return v
    end
  end
end

-- Special fields ----------------------------------------------------------------

-- Kinds of fields with special completion (builds.run_form.fields): "environment" picks a
-- deployment environment, "environment_tags" filters its resources (VMs) by tag, "agent" picks
-- an agent of the saved pool (the default one of the agent pools screen, else the one picked
-- last there)
local KINDS = { "environment", "environment_tags", "agent" }

-- Kind and prefix of a field, by name: a configured name, ignoring case, equal to it or ending
-- it ("environment_name" matches "sql_environment_name", prefix "sql_"); the longest match wins
local function field_kind(name)
  local fields = config.get().builds.run_form.fields or {}
  local lower = name:lower()
  local kind, length
  for _, k in ipairs(KINDS) do
    for _, entry in ipairs(fields[k] or {}) do
      entry = tostring(entry):lower()
      if entry ~= "" and lower:sub(-#entry) == entry and (not length or #entry > length) then
        kind, length = k, #entry
      end
    end
  end
  if kind then
    return kind, lower:sub(1, #lower - length)
  end
end

-- Whether the form has a field of one of these kinds
local function has_kind(form, kinds)
  for _, field in ipairs(vim.list_extend(vim.list_slice(form.params), form.definition.variables)) do
    if vim.tbl_contains(kinds, (field_kind(field.name))) then
      return true
    end
  end
  return false
end

-- Special fields of the parsed form, in line order: { { section, name, lnum, value, kind,
-- prefix } }
local function special_fields(parsed)
  local result = {}
  for _, section in ipairs({ "params", "variables" }) do
    for name, value in pairs(parsed[section]) do
      local kind, prefix = field_kind(name)
      if kind then
        table.insert(result, {
          section = section,
          name = name,
          lnum = parsed.lnums[section .. ":" .. name],
          value = value,
          kind = kind,
          prefix = prefix,
        })
      end
    end
  end
  table.sort(result, function(a, b)
    return a.lnum < b.lnum
  end)
  return result
end

-- Environment field a tags field filters: the one of the same prefix, else the nearest one
-- above it, else the first one
local function paired_environment_field(fields, tags_field)
  local above, first
  for _, f in ipairs(fields) do
    if f.kind == "environment" then
      if f.prefix == tags_field.prefix then
        return f
      end
      first = first or f
      if f.lnum < tags_field.lnum then
        above = f
      end
    end
  end
  return above or first
end

local function environment_by_name(form, name)
  for _, env in ipairs(form.environments or {}) do
    if env.name == name then
      return env
    end
  end
  for _, env in ipairs(form.environments or {}) do
    if env.name:lower() == name:lower() then
      return env
    end
  end
end

-- Environment named by the environment field paired with the tags field `name`, if known
local function sibling_environment(form, parsed, section, name)
  local fields = special_fields(parsed)
  for _, f in ipairs(fields) do
    if f.section == section and f.name == name then
      local env_field = paired_environment_field(fields, f)
      return env_field and environment_by_name(form, env_field.value)
    end
  end
end

-- Right-hand hint of a parameter: its type, allowed values and whether it is required
local function param_hint(p)
  local parts = { p.type }
  if p.values then
    local shown = {}
    for _, v in ipairs(p.values) do
      table.insert(shown, display_value(v))
    end
    table.insert(parts, table.concat(shown, " | "))
  end
  local chunks = { { "  " .. table.concat(parts, " · "), "WorkhorseRunHint" } }
  if p.default == nil then
    table.insert(chunks, { "  required", "WorkhorseRunRequired" })
  end
  return chunks
end

-- "Runs on" preview -------------------------------------------------------------

-- Tags a tags field filters by: its comma-separated items, empty ones and "-" (no filter) left out
local function filter_tags(value)
  local result = {}
  for _, item in ipairs(vim.split(value or "", ",", { plain = true })) do
    item = vim.trim(item)
    if item ~= "" and item ~= "-" then
      table.insert(result, item)
    end
  end
  return result
end

local function has_tag(tags, tag)
  tag = tag:lower()
  for _, t in ipairs(tags or {}) do
    if t:lower() == tag then
      return true
    end
  end
  return false
end

-- Columns the form's window has for text (80 when it is not shown)
local function text_width(bufnr)
  local win = vim.fn.bufwinid(bufnr)
  if win == -1 then
    return 80
  end
  local info = vim.fn.getwininfo(win)[1]
  return math.max(20, vim.api.nvim_win_get_width(win) - (info and info.textoff or 0))
end

-- Names as comma-separated virtual lines of at most `width` columns, each after `indent`
local function wrap_names(names, width, indent)
  local lines, line, used = {}, nil, 0
  for i, name in ipairs(names) do
    local text = name .. (i < #names and "," or "")
    local w = vim.fn.strdisplaywidth(text)
    if line and used + 1 + w > width then
      table.insert(lines, line)
      line = nil
    end
    if line then
      table.insert(line, { " " .. text })
      used = used + 1 + w
    else
      line = { { indent .. text } }
      used = #indent + w
    end
  end
  if line then
    table.insert(lines, line)
  end
  return lines
end

local function plural(n, word)
  return n .. " " .. word .. (n == 1 and "" or "s")
end

-- Preview of the resources an environment field (filtered by `tags_field`, if any) targets: the
-- ones of the environment that have every tag. `label` (a field name) tells blocks apart
local function environment_preview(form, env_field, tags_field, label, width)
  local head = { { "Runs on ", "WorkhorseRunHint" } }
  local function done(...)
    vim.list_extend(head, { ... })
    if label then
      table.insert(head, { "  (" .. label .. ")", "WorkhorseRunHint" })
    end
    return head
  end
  local value = env_field.value or ""
  if value == "" then
    return { done({ "no environment: " .. env_field.name .. " is empty", "WorkhorseRunHint" }) }
  elseif not form.environments then
    local status = form.environments_error and "could not load the environments" or "loading environments…"
    return { done({ value, "WorkhorseRunKey" }, { "  " .. status, "WorkhorseRunHint" }) }
  end
  local env = environment_by_name(form, value)
  if not env then
    return { done({ value, "WorkhorseRunKey" }, { "  no such environment", "WorkhorseRunRequired" }) }
  end

  local tags = tags_field and filter_tags(tags_field.value) or {}
  local unknown, machines = {}, {}
  for _, tag in ipairs(tags) do
    if not has_tag(env.tags, tag) then
      table.insert(unknown, tag)
    end
  end
  local resources = env.resources or {}
  for _, resource in ipairs(resources) do
    local matches = true
    for _, tag in ipairs(tags) do
      matches = matches and has_tag(resource.tags, tag)
    end
    if matches then
      table.insert(machines, resource.name)
    end
  end

  local chunks = { { env.name, "WorkhorseRunKey" } }
  if #tags > 0 then
    table.insert(chunks, { " · " .. table.concat(tags, ", "), "WorkhorseRunHint" })
  end
  if #resources == 0 then
    table.insert(chunks, { "  → no resources", "WorkhorseRunRequired" })
  elseif #machines == 0 then
    local which = #tags == 1 and ("tag " .. tags[1]) or ("all of " .. table.concat(tags, ", "))
    table.insert(chunks, { "  → no machine has " .. which, "WorkhorseRunRequired" })
  elseif #tags == 0 then
    local all = #machines == 1 and "its only machine" or ("all " .. #machines .. " machines")
    table.insert(chunks, { "  → " .. all, "WorkhorseRunHint" })
  else
    table.insert(chunks, { ("  → %d of %s"):format(#machines, plural(#resources, "machine")), "WorkhorseRunHint" })
  end
  if #unknown > 0 then
    table.insert(chunks, {
      "  " .. (#unknown == 1 and "unknown tag: " or "unknown tags: ") .. table.concat(unknown, ", "),
      "WorkhorseRunRequired",
    })
  end
  local lines = { done(unpack(chunks)) }
  vim.list_extend(lines, wrap_names(machines, width, "  "))
  return lines
end

-- Preview line of an agent field: the agent and its status
local function agent_preview(form, field, label)
  local head = { { "Agent ", "WorkhorseRunHint" } }
  local value = field.value or ""
  if not form.agent_list then
    if value ~= "" then
      table.insert(head, { value, "WorkhorseRunKey" })
    end
    local status = form.agents_error == "no pool" and "no saved agent pool (see the agent pools screen)"
      or form.agents_error and "could not load the agents"
      or "loading agents…"
    table.insert(head, { "  " .. status, "WorkhorseRunHint" })
  elseif value == "" then
    table.insert(head, { "any agent of " .. form.agent_pool.name, "WorkhorseRunHint" })
  else
    local agent
    for _, a in ipairs(form.agent_list) do
      if a.name:lower() == value:lower() then
        agent = a
        break
      end
    end
    if not agent then
      table.insert(head, { value, "WorkhorseRunKey" })
      table.insert(head, { "  not in pool " .. form.agent_pool.name, "WorkhorseRunRequired" })
    else
      table.insert(head, { agent.name, "WorkhorseRunKey" })
      if not agent.enabled then
        table.insert(head, { "  disabled", "WorkhorseRunRequired" })
      elseif not agent.online then
        table.insert(head, { "  offline", "WorkhorseRunRequired" })
      elseif agent.running then
        local job = agent.running.definition or agent.running.run or "a job"
        table.insert(head, { "  online · running " .. job, "WorkhorseRunHint" })
      else
        table.insert(head, { "  online · idle", "WorkhorseRunHint" })
      end
    end
  end
  if label then
    table.insert(head, { "  (" .. label .. ")", "WorkhorseRunHint" })
  end
  return { head }
end

-- Virtual lines of the "Runs on" preview: one block per environment field (and each tags field
-- paired with it) and one line per agent field, in the order of the fields
local function preview_lines(form, parsed, width)
  local fields = special_fields(parsed)
  local counts = { environment = 0, agent = 0 }
  for _, f in ipairs(fields) do
    counts[f.kind] = (counts[f.kind] or 0) + 1
  end
  local lines = {}
  for _, f in ipairs(fields) do
    if f.kind == "environment" then
      local tags_fields = {}
      for _, t in ipairs(fields) do
        if t.kind == "environment_tags" and paired_environment_field(fields, t) == f then
          table.insert(tags_fields, t)
        end
      end
      if #tags_fields == 0 then
        local label = counts.environment > 1 and f.name or nil
        vim.list_extend(lines, environment_preview(form, f, nil, label, width))
      end
      for _, t in ipairs(tags_fields) do
        local label = (counts.environment > 1 or #tags_fields > 1) and t.name or nil
        vim.list_extend(lines, environment_preview(form, f, t, label, width))
      end
    elseif f.kind == "agent" then
      vim.list_extend(lines, agent_preview(form, f, counts.agent > 1 and f.name or nil))
    end
  end
  return lines
end

-- Highlights and hints, recomputed on every change so they follow the lines
local function decorate(bufnr)
  local form = forms.get(bufnr)
  if not form then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local parsed = M.parse_lines(lines)
  local section
  -- Whose tags a tags field offers: its environment's, or all of them
  local function tags_hint(name)
    local kind = field_kind(name)
    if kind == "agent" and form.agent_pool then
      return { "  · agents of " .. form.agent_pool.name, "WorkhorseRunHint" }
    end
    if not form.environments or kind ~= "environment_tags" then
      return nil
    end
    local env = sibling_environment(form, parsed, section == VARIABLES and "variables" or "params", name)
    return { "  · tags of " .. (env and env.name or "any environment"), "WorkhorseRunHint" }
  end
  -- "Runs on" preview below the branch (the title when the branch line is gone). Frozen while
  -- typing in the form (insert or replace mode): redrawn on InsertLeave
  local typing = vim.api.nvim_get_current_buf() == bufnr and vim.api.nvim_get_mode().mode:match("^[iR]")
  local preview = typing and form.preview or preview_lines(form, parsed, text_width(bufnr))
  form.preview = preview
  if #preview > 0 then
    vim.api.nvim_buf_set_extmark(bufnr, ns, (parsed.lnums.branch or 1) - 1, 0, { virt_lines = preview })
  end
  for lnum, line in ipairs(lines) do
    local row = lnum - 1
    if lnum == 1 then
      vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { end_col = #line, hl_group = "WorkhorseBuildHeader" })
    elseif line == PARAMETERS or line == VARIABLES then
      section = line
      vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { end_col = #line, hl_group = "WorkhorseRunSection" })
    elseif line:match("^#") then
      vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { end_col = #line, hl_group = "WorkhorseRunHint" })
    else
      local key = line:match("^([^:#][^:]*):")
      if key then
        vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { end_col = #key + 1, hl_group = "WorkhorseRunKey" })
        local name = vim.trim(key)
        local p = section == PARAMETERS and param_by_name(form, name)
        local v = section == VARIABLES and variable_by_name(form, name)
        local hint = tags_hint(name)
        if p then
          local mark = { virt_text = param_hint(p) }
          if hint then
            table.insert(mark.virt_text, 2, hint)
          end
          if p.display_name and p.display_name ~= p.name then
            mark.virt_lines = { { { p.display_name, "WorkhorseRunHint" } } }
            mark.virt_lines_above = true
          end
          vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, mark)
        elseif v and v.secret then
          vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { virt_text = { { "  secret", "WorkhorseRunHint" } } })
        elseif v and hint then
          vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { virt_text = { hint } })
        elseif not section and name:lower() == "branch" then
          local chunks = {}
          if form.definition.repository.name then
            table.insert(chunks, { "  " .. form.definition.repository.name, "WorkhorseRunHint" })
          end
          local branch = parsed.branch or ""
          if form.params_loading then
            table.insert(chunks, { "  loading parameters…", "WorkhorseRunHint" })
          elseif branch ~= "" and not typing and M.is_unknown_branch(form, branch) then
            table.insert(chunks, { "  unknown branch", "WorkhorseRunRequired" })
          end
          if #chunks > 0 then
            vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { virt_text = chunks })
          end
        end
      end
    end
  end
end

-- Completion ------------------------------------------------------------------

-- Tags offered for a tags field: those of its environment (all of them when it names none),
-- minus the ones already listed before the last item, with the field's default (e.g. "-",
-- no filter) first
local function tag_choices(form, parsed, section, name, default)
  local env = sibling_environment(form, parsed, section, name)
  local listed = {}
  local items = vim.split(parsed[section][name], ",", { trimempty = false })
  for i = 1, #items - 1 do
    listed[vim.trim(items[i])] = true
  end
  local result = {}
  if default and default ~= "" then
    table.insert(result, default)
    listed[default] = true
  end
  for _, tag in ipairs(env and env.tags or form.all_tags) do
    if not listed[tag] then
      table.insert(result, tag)
    end
  end
  return result
end

-- Choices of the field on line `lnum`: branches, a parameter's allowed values, environments
-- or their tags; nil for a free-text field (or one whose choices are still loading). The
-- second result is true for a comma-separated list (tags), completed one item at a time
local function field_choices(bufnr, lnum)
  local form = forms.get(bufnr)
  local parsed = M.parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  if parsed.lnums.branch == lnum then
    return form.branches
  end
  for _, section in ipairs({ "params", "variables" }) do
    for name in pairs(parsed[section]) do
      if parsed.lnums[section .. ":" .. name] == lnum then
        local p = section == "params" and param_by_name(form, name)
        if p and p.values then
          return vim.tbl_map(display_value, p.values)
        elseif p and p.type == "boolean" then
          return { "true", "false" }
        end
        local kind = field_kind(name)
        if kind == "agent" then
          return form.agents
        elseif not kind or not form.environments then
          return nil
        elseif kind == "environment" then
          return vim.tbl_map(function(env)
            return env.name
          end, form.environments)
        end
        local v = not p and variable_by_name(form, name)
        local default = p and display_value(p.default) or (v and v.value)
        return tag_choices(form, parsed, section, name, default), true
      end
    end
  end
  return nil
end

-- Submit ----------------------------------------------------------------------

-- Values to send (only those changed from the defaults), or a list of errors
local function collect(form, parsed)
  local errors = {}
  for _, line in ipairs(parsed.unknown) do
    table.insert(errors, "Not a 'name: value' line: " .. line)
  end
  local branch = parsed.branch or ""
  if branch == "" then
    table.insert(errors, "Branch is empty")
  end

  local params = {}
  for name, value in pairs(parsed.params) do
    local p = param_by_name(form, name)
    if not p then
      table.insert(errors, "Unknown parameter: " .. name)
    elseif value == "" and p.default == nil then
      table.insert(errors, "Parameter " .. name .. " is required")
    elseif value ~= display_value(p.default) or p.default == nil then
      if p.type == "boolean" then
        if value:lower() ~= "true" and value:lower() ~= "false" then
          table.insert(errors, "Parameter " .. name .. " must be true or false")
        end
        value = value:lower()
      elseif p.type == "number" and not tonumber(value) then
        table.insert(errors, "Parameter " .. name .. " must be a number")
      end
      if p.values and not vim.tbl_contains(vim.tbl_map(display_value, p.values), value) then
        table.insert(errors, "Parameter " .. name .. " must be one of: " .. table.concat(vim.tbl_map(display_value, p.values), ", "))
      end
      params[name] = p.type == "object" and value or (value:gsub("\\n", "\n"))
    end
  end
  -- Removing a required parameter's line leaves it without a value
  for _, p in ipairs(form.params) do
    if p.default == nil and parsed.params[p.name] == nil then
      table.insert(errors, "Parameter " .. p.name .. " is required")
    end
  end

  local variables = {}
  for name, value in pairs(parsed.variables) do
    local v = variable_by_name(form, name)
    if not v then
      table.insert(errors, "Variable " .. name .. " cannot be set at queue time")
    elseif value ~= v.value then
      variables[name] = value
    end
  end

  if #errors > 0 then
    return nil, errors
  end
  if not branch:match("^refs/") then
    branch = "refs/heads/" .. branch
  end
  return { branch = branch, parameters = params, variables = variables }
end

--- Queue the run described by the current form, after a confirmation
function M.submit(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local form = forms.get(bufnr)
  if not form then
    return
  end
  if form.queuing then
    vim.notify("Workhorse: Already queuing this run", vim.log.levels.INFO)
    return
  end
  local parsed = M.parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  -- The parameters must be those of the branch to run on
  local branch = parsed.branch or ""
  if form.definition.yaml_file and branch ~= "" then
    if form.params_loading then
      vim.notify("Workhorse: Still loading the parameters of " .. form.params_loading, vim.log.levels.INFO)
      return
    elseif not same_branch(branch, form.params_branch) then
      vim.notify(
        "Workhorse: The branch changed: loading its parameters, check them and send again",
        vim.log.levels.INFO
      )
      M.reload(bufnr)
      return
    end
  end
  local opts, errors = collect(form, parsed)
  if not opts then
    vim.notify("Workhorse: Cannot queue the run:\n  " .. table.concat(errors, "\n  "), vim.log.levels.ERROR)
    return
  end

  local changed = vim.tbl_count(opts.parameters) + vim.tbl_count(opts.variables)
  local prompt = ("Run %s on %s%s?"):format(
    form.definition.name,
    short_branch(opts.branch),
    changed > 0 and (" with " .. changed .. " changed value" .. (changed == 1 and "" or "s")) or ""
  )
  if vim.fn.confirm(prompt, "&Yes\n&No", 1) ~= 1 then
    return
  end

  form.queuing = true
  local done = require("workhorse.progress").start("Queuing run")
  builds_api.queue_build(form.definition.id, opts, function(run, err)
    done(err ~= nil or not run)
    if forms.get(bufnr) then
      forms.get(bufnr).queuing = false
    end
    if err or not run then
      vim.notify("Workhorse: Failed to queue run: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    vim.notify("Workhorse: Queued run #" .. (run.build_number or run.id), vim.log.levels.INFO)
    forms.close(bufnr)
    run.definition_name = run.definition_name or form.definition.name
    require("workhorse.builds").open_run(run, nil, { watch = true })
  end)
end

-- Loading ---------------------------------------------------------------------

-- Runtime parameters of a YAML pipeline at `branch` (Azure Repos only);
-- callback(params, err) with params = {} for classic pipelines
local function load_params(definition, branch, callback)
  if not definition.yaml_file then
    callback({})
    return
  end
  if definition.repository.type ~= "TfsGit" then
    callback(nil, "the YAML file is not in Azure Repos (" .. tostring(definition.repository.type) .. ")")
    return
  end
  builds_api.get_file(definition.repository.id, definition.yaml_file, branch, function(text, err)
    if not text then
      callback(nil, definition.yaml_file .. " on " .. short_branch(branch) .. ": " .. (err or "not found"))
      return
    end
    local ok, params = pcall(yaml.parameters, text)
    if not ok then
      callback(nil, definition.yaml_file .. ": " .. tostring(params))
      return
    end
    callback(params)
  end)
end

-- Fetch the deployment environments and their VM tags (once per form) when it has an
-- environment name or tags field
local function load_environments(bufnr)
  local form = forms.get(bufnr)
  if not form or form.environments or form.loading_environments then
    return
  end
  if not has_kind(form, { "environment", "environment_tags" }) then
    return
  end
  form.loading_environments = true
  form.environments_error = nil
  builds_api.list_environments(function(envs)
    form.loading_environments = false
    if forms.get(bufnr) ~= form then
      return
    elseif not envs then
      form.environments_error = true
      decorate(bufnr)
      return
    end
    local all = {}
    for _, env in ipairs(envs) do
      for _, tag in ipairs(env.tags) do
        all[tag] = true
      end
    end
    form.all_tags = vim.tbl_keys(all)
    table.sort(form.all_tags, function(a, b)
      return a:lower() < b:lower()
    end)
    form.environments = envs
    decorate(bufnr)
  end)
end

-- Fetch the agents of the saved pool (once per form) when it has an agent name field
local function load_agents(bufnr)
  local form = forms.get(bufnr)
  if not form or form.agents or form.loading_agents then
    return
  end
  if not has_kind(form, { "agent" }) then
    return
  end
  form.loading_agents = true
  require("workhorse.agent_pools").saved_pool(function(pool)
    if not pool then
      form.loading_agents = false
      form.agents_error = "no pool"
      if forms.get(bufnr) == form then
        decorate(bufnr)
      end
      return
    end
    require("workhorse.api.agents").list_agents(pool.id, function(agents)
      form.loading_agents = false
      if forms.get(bufnr) ~= form then
        return
      elseif not agents then
        form.agents_error = true
        decorate(bufnr)
        return
      end
      table.sort(agents, function(a, b)
        return a.name:lower() < b.name:lower()
      end)
      local names = vim.tbl_map(function(agent)
        return agent.name
      end, agents)
      form.agent_pool, form.agents, form.agent_list = pool, names, agents
      decorate(bufnr)
      forms.refresh_completion(bufnr)
    end)
  end)
end

-- Key of the field on line `lnum` of the parsed form ("branch", "params:name", ...), if any
local function field_at(parsed, lnum)
  for key, l in pairs(parsed.lnums) do
    if l == lnum then
      return key
    end
  end
end

-- Re-read the parameters for the branch typed in the form, keeping the values entered
-- for parameters and variables that still exist. With opts.auto (the branch changed) no
-- notification says it is done
function M.reload(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  local form = forms.get(bufnr)
  if not form then
    return
  end
  local typed = M.parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)).branch
  local branch = (typed and typed ~= "") and typed or form.definition.repository.default_branch or "master"
  form.params_seq = (form.params_seq or 0) + 1
  local seq = form.params_seq
  form.params_loading = short_branch(branch)
  decorate(bufnr)
  load_params(form.definition, branch, function(params, err)
    if forms.get(bufnr) ~= form or not vim.api.nvim_buf_is_valid(bufnr) or form.params_seq ~= seq then
      return
    end
    form.params_loading = nil
    -- Read the form now, not when the request was sent, so the edits made meanwhile are kept
    local values = M.parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    if typed and typed ~= "" and not same_branch(values.branch, branch) then
      -- The branch changed again while loading: its own load follows
      decorate(bufnr)
      return
    end
    -- Keep only the values the user changed, so new defaults of the branch show up
    for name, value in pairs(values.params) do
      local p = param_by_name(form, name)
      if p and value == display_value(p.default) then
        values.params[name] = nil
      end
    end
    form.params, form.params_error = params or {}, err
    form.params_branch = short_branch(branch)

    -- The cursor goes back to the field it was on (the parameters may have moved), at the same column
    local win = vim.fn.win_findbuf(bufnr)[1]
    local cursor = win and vim.api.nvim_win_get_cursor(win)
    local key = cursor and field_at(values, cursor[1])
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, build_lines(form, values))
    decorate(bufnr)
    load_environments(bufnr)
    load_agents(bufnr)
    if cursor and vim.api.nvim_win_is_valid(win) then
      local row = key and M.parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)).lnums[key]
      row = row or math.min(cursor[1], vim.api.nvim_buf_line_count(bufnr))
      local length = #vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1]
      vim.api.nvim_win_set_cursor(win, { row, math.min(cursor[2], length) })
    end
    if not opts.auto then
      vim.notify("Workhorse: Parameters reloaded from " .. short_branch(branch), vim.log.levels.INFO)
    elseif err then
      vim.notify("Workhorse: Could not read the parameters of " .. short_branch(branch) .. ": " .. err, vim.log.levels.WARN)
    end
  end)
end

-- Load the parameters of the branch typed in the form once it is settled: not while typing on
-- its line (insert or replace mode), and only for a known branch (a typo keeps the parameters)
local function maybe_reload(bufnr)
  local form = forms.get(bufnr)
  if not form or not form.definition.yaml_file then
    return
  end
  local parsed = M.parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  local branch = parsed.branch or ""
  if branch == "" or same_branch(branch, form.params_loading or form.params_branch) then
    return
  end
  if vim.api.nvim_get_current_buf() == bufnr and vim.api.nvim_get_mode().mode:match("^[iR]")
    and vim.api.nvim_win_get_cursor(0)[1] == parsed.lnums.branch then
    return
  end
  if M.is_unknown_branch(form, branch) then
    return
  end
  M.reload(bufnr, { auto = true })
end

local spec = {
  title = " Workhorse: run new build ",
  submit_desc = "queue the run",
  choices = field_choices,
  decorate = decorate,
  submit = function(bufnr)
    M.submit(bufnr)
  end,
  keymaps = function(bufnr, with_desc)
    vim.keymap.set("n", "<leader>R", function()
      M.reload(bufnr)
    end, with_desc("reload parameters for the branch"))
    local function open_web()
      local form = forms.get(bufnr)
      require("workhorse.builds").open_definition_in_browser(form and form.definition.id)
    end
    vim.keymap.set("n", "gb", open_web, with_desc("open the pipeline in the browser"))
    require("workhorse.builds").map_yank(bufnr, open_web, "the pipeline")
  end,
}

--- Whether `bufnr` (default: current) is a "Run new build" form (the other build forms share the
--- form engine)
function M.is_form(bufnr)
  local form = forms.get(bufnr or vim.api.nvim_get_current_buf())
  return form ~= nil and form.spec == spec
end

-- Form values ({ branch, params, variables }) of a past run, to queue it again
local function values_of_run(run)
  local values = { branch = short_branch(run.source_branch), params = {}, variables = {} }
  for name, value in pairs(run.template_parameters or {}) do
    values.params[name] = display_value(value)
  end
  for name, value in pairs(run.variables or {}) do
    values.variables[name] = display_value(value)
  end
  return values
end

--- Open the form to queue a run of a pipeline (build definition). With `run` (a past run of
--- it), the form starts on that run's branch and with the values it was queued with.
function M.open(definition_id, definition_name, run)
  definition_id = tonumber(definition_id) or definition_id
  local done = require("workhorse.progress").start("Loading pipeline " .. (definition_name or definition_id))
  builds_api.get_definition(definition_id, function(definition, err)
    if err or not definition then
      done(true)
      vim.notify("Workhorse: Failed to load pipeline: " .. (err or "unknown error"), vim.log.levels.ERROR)
      return
    end
    definition.name = definition.name or definition_name or ("Pipeline " .. definition_id)
    local values = run and values_of_run(run)
    local branch = run and run.source_branch or definition.repository.default_branch or "master"
    load_params(definition, branch, function(params, params_err)
      done()
      local form = {
        definition = definition,
        params = params or {},
        params_error = params_err,
        params_branch = short_branch(branch),
        prev = vim.api.nvim_get_current_buf(),
      }
      local bufnr = forms.create(spec, form, "Workhorse|run|" .. definition.id, build_lines(form, values))
      -- Start on the branch value
      forms.show(bufnr, { 2, #vim.api.nvim_buf_get_lines(bufnr, 1, 2, false)[1] })
      load_environments(bufnr)
      load_agents(bufnr)

      -- Another branch may declare other parameters: load them once it is picked (leaving its
      -- line or insert mode, or changing it in normal mode). Buffer-local: gone with the form
      vim.api.nvim_create_autocmd({ "InsertLeave", "TextChanged", "CursorMoved", "CursorMovedI" }, {
        buffer = bufnr,
        callback = function()
          maybe_reload(bufnr)
        end,
      })

      if definition.repository.type == "TfsGit" and definition.repository.id then
        builds_api.list_branches(definition.repository.id, function(branches)
          if forms.get(bufnr) == form then
            form.branches = branches
            decorate(bufnr)
          end
        end)
      end
    end)
  end)
end

return M
