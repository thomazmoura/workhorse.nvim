-- Classic release pipelines (release definitions) and their releases, through the Release
-- Management REST API. Its host is vsrm.dev.azure.com on Azure DevOps Services (and
-- {org}.vsrm.visualstudio.com on the old URLs); Azure DevOps Server serves it from the collection
-- URL itself.
--
-- The build views (builds/init.lua) show releases as they show runs: this module answers the
-- same calls as api/builds.lua (list_runs, get_build, get_timeline, get_log, cancel_build) with a
-- release mapped to a run, and its stages (environments), deploy phases, jobs and tasks mapped to
-- timeline records (Stage > Phase > Job > Task). Their ids are strings, "release:<id>" for the
-- release definitions and the releases, so they never meet the ids of the build definitions and
-- runs in the views' keys, caches and the last opened pipeline: M.owns tells them apart.
local M = {}

local client = require("workhorse.api.client")
local config = require("workhorse.config")
local builds_api = require("workhorse.api.builds")

local strip_nulls = builds_api.strip_nulls

M.PREFIX = "release:"

--- Whether `id` (of a pipeline or a run) is a release definition's or a release's
function M.owns(id)
  return type(id) == "string" and id:sub(1, #M.PREFIX) == M.PREFIX
end

--- The number behind a "release:<id>" id
function M.number(id)
  if type(id) == "number" then
    return id
  end
  return tonumber(tostring(id or ""):sub(#M.PREFIX + 1))
end

local function wrap(number)
  return M.PREFIX .. number
end

--- Root of the Release Management API: the vsrm host of the organization on Azure DevOps
--- Services, the collection URL on Azure DevOps Server
function M.base_url()
  local url = (config.get().server_url or ""):gsub("/+$", "")
  local org = url:match("^https?://dev%.azure%.com/(.+)$")
  if org then
    return "https://vsrm.dev.azure.com/" .. org
  end
  local account, rest = url:match("^https?://([^./]+)%.visualstudio%.com(.*)$")
  if account then
    return "https://" .. account .. ".vsrm.visualstudio.com" .. rest
  end
  return url
end

local function path(rest)
  return "/" .. config.get().project .. "/_apis/release/" .. rest
end

local function request(opts)
  opts.base_url = M.base_url()
  opts.method = opts.method or "GET"
  client.request(opts)
end

-- Value of a response header (case aside), nil when absent
local function header(response, name)
  name = name:lower()
  for _, line in ipairs(response and response.headers or {}) do
    local key, value = line:match("^([^:]+):%s*(.-)%s*$")
    if key and key:lower() == name then
      return value
    end
  end
end

--- Web page of release definition `id` (its releases)
function M.definition_url(id)
  local cfg = config.get()
  if not cfg.server_url then
    return nil
  end
  return cfg.server_url:gsub("/+$", "") .. "/" .. cfg.project .. "/_release?_a=releases&view=mine&definitionId="
    .. M.number(id)
end

-- Definitions -------------------------------------------------------------------

-- Release definitions listed this session (the pipeline picker shows them with the build ones)
local listed = nil

--- The release definitions listed last this session, nil before the first list
function M.cached_definitions()
  return listed
end

--- Release definitions of the project, in name order, every page of them: callback({ { id
--- ("release:<id>"), name, path, kind = "release" } }) or callback(nil, err). opts.silent
--- suppresses error notifications
function M.list_definitions(callback, opts)
  local result = {}
  local function page(token)
    request({
      path = path("definitions?queryOrder=nameAscending&$top=500"
        .. (token and ("&continuationToken=" .. builds_api.url_encode(token)) or "") .. "&api-version=7.1"),
      silent = opts and opts.silent,
      on_success = function(data, response)
        for _, d in ipairs(type(data) == "table" and data.value or {}) do
          strip_nulls(d)
          table.insert(result, {
            id = wrap(d.id),
            name = d.name,
            path = type(d.path) == "string" and d.path or "\\",
            kind = "release",
          })
        end
        local next_token = header(response, "x-ms-continuationtoken")
        if next_token and next_token ~= "" and next_token ~= token then
          return page(next_token)
        end
        table.sort(result, function(a, b)
          return tostring(a.name):lower() < tostring(b.name):lower()
        end)
        listed = result
        callback(result)
      end,
      on_error = function(err)
        callback(nil, err)
      end,
    })
  end
  page(nil)
end

-- Triggers ------------------------------------------------------------------------
--
-- What the Pipeline tab (pipeline_screen/release_pipeline.lua) shows and its forms edit
-- (releases/stage_trigger.lua, releases/artifact_trigger.lua):
--
-- * the pre-deployment trigger of a stage (environment): its conditions, `event`
--   "ReleaseStarted" (after release), `environmentState` <stage name> with the statuses it accepts
--   as a bitmask (4 succeeded, 128 partially succeeded: "after stage"), none of those (manual),
--   and `artifact` <alias> with a filter as JSON text; plus its schedules
-- * the continuous deployment trigger of an artifact: the `artifactSource` triggers of the
--   definition for that alias, with their branch filters (the same filter shape)
--
-- The enums come as names or numbers depending on the server: both are read, and written back in
-- the form the definition already used. A filter left as it was keeps its original JSON (and
-- whatever fields this module does not know).

local CONDITION_TYPES = { [1] = "event", [2] = "environmentstate", [4] = "artifact" }
local CONDITION_NUMBERS = { event = 1, environmentstate = 2, artifact = 4 }
local CONDITION_NAMES = { event = "event", environmentstate = "environmentState", artifact = "artifact" }

local STATUS_SUCCEEDED = 4
local STATUS_PARTIAL = 128

local function condition_type(c)
  local t = c.conditionType
  if type(t) == "number" then
    return CONDITION_TYPES[t]
  end
  return type(t) == "string" and t:lower() or nil
end

-- The conditionType to write, numeric when the definition's conditions are
local function write_type(kind, numeric)
  return numeric and CONDITION_NUMBERS[kind] or CONDITION_NAMES[kind]
end

local function uses_numbers(list, field)
  for _, item in ipairs(list or {}) do
    if type(item) == "table" and type(item[field]) == "number" then
      return true
    end
  end
  return false
end

--- A branch as filters compare it: without refs/heads/, case aside
local function branch_key(branch)
  return tostring(branch or ""):gsub("^refs/heads/", ""):lower()
end

--- The branch of a filter as stored: refs/heads/<name> unless already a ref
function M.full_branch(name)
  if name == "" or name:match("^refs/") or name:sub(1, 1) == "*" then
    return name
  end
  return "refs/heads/" .. name
end

-- A filter of the API ({ sourceBranch, tags, useBuildDefinitionBranch, ... }) as { branch
-- (without refs/heads/), exclude, tags, default_branch, raw }
local function read_filter(f, raw)
  f = type(f) == "table" and f or {}
  local source = type(f.sourceBranch) == "string" and f.sourceBranch or ""
  local exclude = source:sub(1, 1) == "-"
  source = source:gsub("^[%+%-]", "")
  local tags = {}
  for _, tag in ipairs(type(f.tags) == "table" and f.tags or {}) do
    if type(tag) == "string" then
      table.insert(tags, tag)
    end
  end
  return {
    branch = (source:gsub("^refs/heads/", "")),
    exclude = exclude,
    tags = tags,
    default_branch = f.useBuildDefinitionBranch == true,
    raw = raw,
  }
end

--- Key telling two filters apart (equal keys: the same filter)
function M.filter_key(f)
  local tags = vim.tbl_map(string.lower, f.tags or {})
  table.sort(tags)
  return (f.default_branch and "(default)" or branch_key(f.branch)) .. "|" .. tostring(f.exclude == true) .. "|"
    .. table.concat(tags, ",")
end

-- The filter as the API takes it (a new one)
local function write_filter(f)
  return {
    sourceBranch = f.default_branch and "" or ((f.exclude and "-" or "") .. M.full_branch(f.branch)),
    tags = vim.deepcopy(f.tags or {}),
    useBuildDefinitionBranch = f.default_branch == true,
    createReleaseOnBuildTagging = false,
  }
end

local DAYS = { "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday" }
M.DAYS = DAYS
local ALL_DAYS = 127

-- daysToRelease (a bitmask, or names: "monday, tuesday", "all") as a bitmask
local function days_mask(value)
  if type(value) == "number" then
    return value
  end
  local mask = 0
  for name in tostring(value or ""):lower():gmatch("%a+") do
    if name == "all" then
      return ALL_DAYS
    end
    for i, day in ipairs(DAYS) do
      if day == name then
        mask = bit.bor(mask, bit.lshift(1, i - 1))
      end
    end
  end
  return mask
end

local function days_value(mask, numeric)
  if numeric then
    return mask
  end
  if mask == ALL_DAYS then
    return "all"
  end
  local names = {}
  for i, day in ipairs(DAYS) do
    if bit.band(mask, bit.lshift(1, i - 1)) ~= 0 then
      table.insert(names, day)
    end
  end
  return #names > 0 and table.concat(names, ", ") or "none"
end

--- The pre-deployment trigger of an environment (as the API sends it): { trigger = "release" |
--- "stage" | "manual", after = { stage names }, partial (also after the stages partially
--- succeeded), filters = { [alias] = { filter } }, schedule = { days (bitmask, bit 0 Monday),
--- hour, minute, tz, raw } or nil }; a filter is { branch, exclude, tags, default_branch, raw }
function M.parse_stage_trigger(env)
  local result = { trigger = "manual", after = {}, partial = false, filters = {} }
  local released = false
  for _, c in ipairs(type(env.conditions) == "table" and env.conditions or {}) do
    if type(c) == "table" then
      local kind = condition_type(c)
      if kind == "event" then
        released = true
      elseif kind == "environmentstate" and type(c.name) == "string" then
        table.insert(result.after, c.name)
        local status = tonumber(c.value) or STATUS_SUCCEEDED
        if bit.band(status, STATUS_PARTIAL) ~= 0 then
          result.partial = true
        end
      elseif kind == "artifact" and type(c.name) == "string" then
        local ok, decoded = pcall(vim.json.decode, type(c.value) == "string" and c.value or "")
        result.filters[c.name] = result.filters[c.name] or {}
        table.insert(result.filters[c.name], read_filter(ok and decoded or nil, c))
      end
    end
  end
  if #result.after > 0 then
    result.trigger = "stage"
  elseif released then
    result.trigger = "release"
  end
  for _, s in ipairs(type(env.schedules) == "table" and env.schedules or {}) do
    if type(s) == "table" then
      local tz = s.timeZoneId
      result.schedule = {
        days = days_mask(s.daysToRelease),
        hour = tonumber(s.startHours) or 0,
        minute = tonumber(s.startMinutes) or 0,
        tz = type(tz) == "string" and tz or "UTC",
        raw = s,
      }
      break
    end
  end
  return result
end

-- The filters of `wanted` ({ filter }) as API objects, reusing the ones of `existing` (raw
-- objects keyed by filter_key) left as they were
local function reuse_filters(wanted, existing, wrap)
  local result = {}
  for _, f in ipairs(wanted or {}) do
    local old = existing[M.filter_key(f)]
    table.insert(result, old or wrap(write_filter(f)))
  end
  return result
end

--- Change the pre-deployment trigger of environment `env_id` of definition `data` (as the API
--- sent it, in place) to `trigger` (the shape of M.parse_stage_trigger; raw parts ignored). The
--- conditions of other kinds and the rest of the environment are kept. Returns false when the
--- environment is not there
function M.apply_stage_trigger(data, env_id, trigger)
  local env
  for _, e in ipairs(type(data.environments) == "table" and data.environments or {}) do
    if type(e) == "table" and e.id == env_id then
      env = e
    end
  end
  if not env then
    return false
  end
  local old = type(env.conditions) == "table" and env.conditions or {}
  local numeric = uses_numbers(old, "conditionType")
  local kept, events, states, artifacts = {}, {}, {}, {}
  for _, c in ipairs(old) do
    local kind = type(c) == "table" and condition_type(c) or nil
    if kind == "event" then
      table.insert(events, c)
    elseif kind == "environmentstate" then
      states[tostring(c.name):lower()] = c
    elseif kind == "artifact" then
      local ok, decoded = pcall(vim.json.decode, type(c.value) == "string" and c.value or "")
      artifacts[tostring(c.name):lower() .. "#" .. M.filter_key(read_filter(ok and decoded or nil))] = c
    else
      table.insert(kept, c)
    end
  end
  local conditions = {}
  if trigger.trigger == "release" then
    table.insert(conditions, events[1] or { name = "ReleaseStarted", conditionType = write_type("event", numeric), value = "" })
  elseif trigger.trigger == "stage" then
    local status = tostring(STATUS_SUCCEEDED + (trigger.partial and STATUS_PARTIAL or 0))
    for _, name in ipairs(trigger.after or {}) do
      local c = states[name:lower()] or { name = name, conditionType = write_type("environmentstate", numeric) }
      c.value = status
      table.insert(conditions, c)
    end
  end
  if trigger.trigger == "manual" then
    -- Not offered without an automatic trigger: left as they were
    for _, c in ipairs(old) do
      if type(c) == "table" and condition_type(c) == "artifact" then
        table.insert(conditions, c)
      end
    end
  else
    local aliases = vim.tbl_keys(trigger.filters or {})
    table.sort(aliases)
    for _, alias in ipairs(aliases) do
      local existing = {}
      for key, c in pairs(artifacts) do
        local prefix = alias:lower() .. "#"
        if key:sub(1, #prefix) == prefix then
          existing[key:sub(#prefix + 1)] = c
        end
      end
      vim.list_extend(conditions, reuse_filters(trigger.filters[alias], existing, function(f)
        return { name = alias, conditionType = write_type("artifact", numeric), value = vim.json.encode(f) }
      end))
    end
  end
  vim.list_extend(conditions, kept)
  env.conditions = conditions
  -- Schedules: only with an automatic trigger
  local schedule = trigger.trigger ~= "manual" and trigger.schedule or nil
  local old_schedules = type(env.schedules) == "table" and env.schedules or {}
  if schedule then
    local s = vim.deepcopy(type(old_schedules[1]) == "table" and old_schedules[1] or {})
    s.daysToRelease = days_value(schedule.days, uses_numbers(old_schedules, "daysToRelease"))
    s.startHours = schedule.hour
    s.startMinutes = schedule.minute
    s.timeZoneId = schedule.tz or "UTC"
    env.schedules = { s }
  else
    env.schedules = {}
  end
  return true
end

local function is_artifact_trigger(t)
  local kind = t.triggerType
  return kind == 1 or (type(kind) == "string" and kind:lower() == "artifactsource")
end

-- The artifactSource triggers of `alias` in definition `data`
local function cd_triggers(data, alias)
  local result = {}
  for _, t in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
    if type(t) == "table" and is_artifact_trigger(t) and tostring(t.artifactAlias):lower() == tostring(alias):lower() then
      table.insert(result, t)
    end
  end
  return result
end

--- The continuous deployment trigger of artifact `alias` of definition `data` (as the API sends
--- it): { enabled, branches = { filter } (none: any branch), default_branch (the build
--- pipeline's default branch filter) }
function M.parse_cd(data, alias)
  local result = { enabled = false, branches = {}, default_branch = false }
  for _, t in ipairs(cd_triggers(data, alias)) do
    result.enabled = true
    for _, c in ipairs(type(t.triggerConditions) == "table" and t.triggerConditions or {}) do
      if type(c) == "table" then
        local f = read_filter(c, c)
        if f.default_branch then
          result.default_branch = true
        else
          table.insert(result.branches, f)
        end
      end
    end
  end
  return result
end

--- Change the continuous deployment trigger of artifact `alias` of definition `data` (in place)
--- to `cd` (the shape of M.parse_cd)
function M.apply_cd(data, alias, cd)
  local olds = cd_triggers(data, alias)
  local existing = {}
  for _, t in ipairs(olds) do
    for _, c in ipairs(type(t.triggerConditions) == "table" and t.triggerConditions or {}) do
      if type(c) == "table" then
        existing[M.filter_key(read_filter(c))] = c
      end
    end
  end
  local triggers = {}
  for _, t in ipairs(type(data.triggers) == "table" and data.triggers or {}) do
    if not vim.tbl_contains(olds, t) then
      table.insert(triggers, t)
    end
  end
  if cd.enabled then
    local wanted = vim.deepcopy(cd.branches or {})
    if cd.default_branch then
      table.insert(wanted, 1, { branch = "", exclude = false, tags = {}, default_branch = true })
    end
    local t = olds[1] or {
      artifactAlias = alias,
      triggerType = uses_numbers(data.triggers, "triggerType") and 1 or "artifactSource",
    }
    t.triggerConditions = reuse_filters(wanted, existing, function(f)
      return f
    end)
    table.insert(triggers, t)
  end
  data.triggers = triggers
end

--- A release definition with what its Settings, Variables and Pipeline tabs edit: callback({ id,
--- name, path, revision, label, description, disabled (nil when the server has no such setting),
--- artifacts = { { alias, primary, type, definition_id, definition_name, project_id, project_name, cd (see
--- M.parse_cd) } } (the primary first), stages = { { id, name, rank, trigger, after, partial,
--- filters, schedule } } (see M.parse_stage_trigger; in pipeline order), variables = { [name] =
--- { value, secret, settable } } }) or callback(nil, err)
function M.get_definition_full(id, callback)
  request({
    path = path("definitions/" .. M.number(id) .. "?api-version=7.1"),
    silent = true,
    on_success = function(data)
      data = strip_nulls(type(data) == "table" and data or {})
      local variables = {}
      for name, v in pairs(type(data.variables) == "table" and data.variables or {}) do
        if type(v) == "table" then
          strip_nulls(v)
          variables[name] = {
            value = type(v.value) == "string" and v.value or (not v.isSecret and "" or nil),
            secret = v.isSecret == true,
            settable = v.allowOverride == true,
          }
        end
      end
      local artifacts = {}
      for _, a in ipairs(type(data.artifacts) == "table" and data.artifacts or {}) do
        strip_nulls(a)
        local ref = type(a.definitionReference) == "table" and a.definitionReference or {}
        local def = type(ref.definition) == "table" and ref.definition or {}
        local project = type(ref.project) == "table" and ref.project or {}
        table.insert(artifacts, {
          alias = a.alias,
          primary = a.isPrimary == true,
          type = a.type,
          definition_id = def.id ~= vim.NIL and def.id or nil,
          definition_name = def.name ~= vim.NIL and def.name or nil,
          project_id = project.id ~= vim.NIL and project.id or nil,
          project_name = project.name ~= vim.NIL and project.name or nil,
          cd = M.parse_cd(data, a.alias),
        })
      end
      -- The primary artifact first
      table.sort(artifacts, function(a, b)
        return a.primary and not b.primary
      end)
      local stages = {}
      for _, env in ipairs(type(data.environments) == "table" and data.environments or {}) do
        if type(env) == "table" then
          local stage = M.parse_stage_trigger(env)
          stage.id = env.id
          stage.name = env.name
          stage.rank = type(env.rank) == "number" and env.rank or 0
          table.insert(stages, stage)
        end
      end
      table.sort(stages, function(a, b)
        return a.rank < b.rank
      end)
      callback({
        id = wrap(data.id),
        name = data.name,
        path = type(data.path) == "string" and data.path or "\\",
        revision = data.revision,
        label = "release pipeline",
        description = type(data.description) == "string" and data.description or "",
        -- false (enabled) must survive: `cond and false or nil` would give nil
        disabled = (function()
          if type(data.isDisabled) == "boolean" then
            return data.isDisabled
          end
        end)(),
        artifacts = artifacts,
        stages = stages,
        variables = variables,
      })
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

--- Change release definition `id`, like api/builds.lua update_definition: `changes` is { name,
--- path } or a function changing the definition as the server sent it, in place; the whole
--- definition (with its revision) is put back. callback({ id, name, path }) or callback(nil, err)
function M.update_definition(id, changes, callback)
  request({
    path = path("definitions/" .. M.number(id) .. "?api-version=7.1"),
    silent = true,
    on_success = function(data)
      if type(data) ~= "table" then
        callback(nil, "empty definition")
        return
      end
      if type(changes) == "function" then
        changes(data)
      else
        data.name = changes.name or data.name
        data.path = changes.path or data.path
      end
      -- The definition goes back to the collection, its id in the body
      request({
        path = path("definitions?api-version=7.1"),
        method = "PUT",
        body = data,
        silent = true,
        on_success = function(updated)
          callback(updated and { id = wrap(updated.id), name = updated.name, path = updated.path })
        end,
        on_error = function(err)
          callback(nil, err)
        end,
      })
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Statuses ----------------------------------------------------------------------

-- A status of the Release API as a record's state and result (the build timeline's); the
-- statuses left out are pending
local STAGE_STATES = {
  inProgress = { "inProgress" },
  cancelling = { "inProgress" },
  succeeded = { "completed", "succeeded" },
  success = { "completed", "succeeded" },
  partiallySucceeded = { "completed", "succeededWithIssues" },
  rejected = { "completed", "failed" },
  failed = { "completed", "failed" },
  failure = { "completed", "failed" },
  canceled = { "completed", "canceled" },
  skipped = { "completed", "skipped" },
}

local function state_of(status)
  local s = STAGE_STATES[status]
  if s then
    return s[1], s[2]
  end
  return "pending", nil
end

-- Environments that are deploying, or waiting to (an approval, a gate, a schedule, an agent)
local ACTIVE = { inProgress = true, queued = true }

-- Status and result of a release, as those of a run: in progress while one of its stages deploys
-- or waits to; otherwise the worst outcome of its stages ("none" when none was deployed)
local function release_status(release)
  local result
  local rank = { failed = 5, canceled = 4, partiallySucceeded = 3, succeeded = 2 }
  local seen = {}
  for _, env in ipairs(type(release.environments) == "table" and release.environments or {}) do
    if ACTIVE[env.status] then
      return "inProgress", nil
    end
    local outcome = env.status == "rejected" and "failed" or env.status
    if rank[outcome] then
      seen[outcome] = true
    end
  end
  for outcome, r in pairs(rank) do
    if seen[outcome] and (not result or r > rank[result]) then
      result = outcome
    end
  end
  if not result then
    result = release.status == "abandoned" and "abandoned" or "none"
  end
  return "completed", result
end

-- Runs ----------------------------------------------------------------------------

-- The artifact versions a release was created with: { { alias, id, name } }
local function artifacts_of(release)
  local result = {}
  for _, a in ipairs(type(release.artifacts) == "table" and release.artifacts or {}) do
    local ref = type(a) == "table" and type(a.definitionReference) == "table" and a.definitionReference or {}
    local version = type(ref.version) == "table" and ref.version or {}
    if type(a.alias) == "string" and version.id ~= nil and version.id ~= vim.NIL then
      table.insert(result, {
        alias = a.alias,
        id = tostring(version.id),
        name = version.name ~= vim.NIL and version.name or nil,
      })
    end
  end
  return result
end

-- The primary artifact of a release (else its first): { alias, version, branch }
local function primary_artifact(release)
  local chosen
  for _, a in ipairs(type(release.artifacts) == "table" and release.artifacts or {}) do
    if type(a) == "table" and (not chosen or a.isPrimary) then
      chosen = a
      if a.isPrimary then
        break
      end
    end
  end
  if not chosen then
    return nil
  end
  local ref = type(chosen.definitionReference) == "table" and chosen.definitionReference or {}
  local version = type(ref.version) == "table" and ref.version or {}
  local branch = type(ref.branch) == "table" and ref.branch or {}
  return {
    alias = chosen.alias,
    version = version.name ~= vim.NIL and version.name or nil,
    branch = branch.id ~= vim.NIL and branch.id or (branch.name ~= vim.NIL and branch.name or nil),
  }
end

--- A release as a run of the build views (see api/builds.lua map_run)
function M.map_release(r)
  strip_nulls(r)
  local status, result = release_status(r)
  local def = type(r.releaseDefinition) == "table" and strip_nulls(r.releaseDefinition) or {}
  local artifact = primary_artifact(r)
  local description = type(r.description) == "string" and vim.trim(r.description) or ""
  local message = description
  if message == "" and artifact then
    message = table.concat(vim.tbl_filter(function(part)
      return part ~= nil and part ~= ""
    end, { artifact.alias, artifact.version }), " ")
  end
  return {
    id = wrap(r.id),
    release = true,
    release_id = r.id,
    build_number = r.name,
    definition_id = def.id and wrap(def.id),
    definition_name = def.name,
    definition_path = type(def.path) == "string" and def.path or nil,
    status = status,
    result = result,
    source_branch = artifact and artifact.branch,
    reason = r.reason,
    requested_for = builds_api.login_of(r.createdBy),
    requested_for_name = type(r.createdBy) == "table" and r.createdBy.displayName or nil,
    message = message ~= "" and message or nil,
    queue_time = r.createdOn,
    start_time = r.createdOn,
    -- A release has no finish time: its last change, once nothing deploys
    finish_time = status == "completed" and r.modifiedOn or nil,
    url = type(r._links) == "table" and type(r._links.web) == "table" and r._links.web.href or nil,
    template_parameters = {},
    variables = {},
    issues = {},
    -- What it was created with (to create another one like it)
    description = description,
    artifacts = artifacts_of(r),
  }
end

--- The newest releases of release definition `definition_id`: opts.top of them (default
--- builds.top); opts.silent suppresses error notifications. callback(runs) or callback(nil, err)
function M.list_runs(definition_id, callback, opts)
  opts = opts or {}
  local top = opts.top or config.get().builds.top
  request({
    path = path("releases?definitionId=" .. M.number(definition_id) .. "&$top=" .. top
      .. "&$expand=environments,artifacts&queryOrder=descending&api-version=7.1"),
    silent = opts.silent,
    on_success = function(data)
      local runs = {}
      for _, r in ipairs(type(data) == "table" and data.value or {}) do
        table.insert(runs, M.map_release(r))
      end
      callback(runs)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Releases fetched in the last moments, by number: the run tree asks for the run, then its
-- timeline, both in one release
local fetched = {}
local REUSE_MS = 2000

local function now_ms()
  return (vim.uv or vim.loop).hrtime() / 1e6
end

local function fetch_release(run_id, opts, callback)
  local number = M.number(run_id)
  local hit = fetched[number]
  if hit and now_ms() - hit.at < REUSE_MS then
    return vim.schedule(function()
      callback(hit.data)
    end)
  end
  request({
    path = path("releases/" .. number .. "?api-version=7.1"),
    silent = opts and opts.silent,
    on_success = function(data)
      if type(data) ~= "table" or data.id == nil then
        return callback(nil, "empty release")
      end
      fetched[number] = { at = now_ms(), data = data }
      callback(data)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

--- One release as a run (see M.map_release). opts.silent as in list_runs
function M.get_build(run_id, callback, opts)
  fetch_release(run_id, opts, function(data, err)
    if not data then
      return callback(nil, err)
    end
    callback(M.map_release(vim.deepcopy(data)))
  end)
end

-- Timeline ------------------------------------------------------------------------

-- The latest deployment attempt of an environment
local function latest_attempt(env)
  local latest
  for _, step in ipairs(type(env.deploySteps) == "table" and env.deploySteps or {}) do
    if type(step) == "table" and (not latest or (step.attempt or 0) >= (latest.attempt or 0)) then
      latest = step
    end
  end
  return latest
end

-- Why a stage that has not started waits
local function waiting_for(env)
  if env.status == "scheduled" then
    return "scheduled"
  elseif env.status ~= "queued" then
    return nil
  end
  for _, approval in ipairs(type(env.preDeployApprovals) == "table" and env.preDeployApprovals or {}) do
    if type(approval) == "table" and approval.status == "pending" then
      return "waiting for approval"
    end
  end
  return "queued"
end

local function issues_of(task)
  local issues = {}
  for _, issue in ipairs(type(task.issues) == "table" and task.issues or {}) do
    if type(issue) == "table" and type(issue.message) == "string" then
      table.insert(issues, { type = tostring(issue.issueType or ""):lower(), message = issue.message })
    end
  end
  return issues
end

--- The records of a release, as a build timeline: its stages (environments) as Stage records,
--- the deploy phases of their latest attempt as Phase records, their deployment jobs as Job
--- records and the tasks of those as Task records, each task's log addressed by
--- "<environment>/<deploy phase>/<task>"
function M.records_of(release)
  local records = {}
  for _, env in ipairs(type(release.environments) == "table" and release.environments or {}) do
    strip_nulls(env)
    local env_id = "env:" .. env.id
    local state, result = state_of(env.status)
    local attempt = latest_attempt(env)
    local waiting = waiting_for(env)
    local stage = {
      id = env_id,
      type = "Stage",
      env_id = env.id,
      env_status = env.status,
      name = env.name .. (waiting and (" · " .. waiting) or ""),
      order = env.rank,
      state = state,
      result = result,
    }
    table.insert(records, stage)
    for _, phase in ipairs(attempt and type(attempt.releaseDeployPhases) == "table" and attempt.releaseDeployPhases or {}) do
      strip_nulls(phase)
      local phase_id = "phase:" .. phase.id
      local phase_state, phase_result = state_of(phase.status)
      table.insert(records, {
        id = phase_id,
        type = "Phase",
        parentId = env_id,
        name = phase.name or "Phase",
        order = phase.rank,
        state = phase_state,
        result = phase_result,
        startTime = phase.startedOn,
      })
      stage.startTime = stage.startTime or phase.startedOn
      for index, deployment in ipairs(type(phase.deploymentJobs) == "table" and phase.deploymentJobs or {}) do
        local job = type(deployment.job) == "table" and strip_nulls(deployment.job) or {}
        local job_id = "job:" .. phase.id .. ":" .. (job.id or index)
        local job_state, job_result = state_of(job.status)
        table.insert(records, {
          id = job_id,
          type = "Job",
          parentId = phase_id,
          name = job.name or "Job",
          order = index,
          state = job_state,
          result = job_result,
          workerName = type(job.agentName) == "string" and job.agentName or nil,
          startTime = job.startTime,
          finishTime = job.finishTime,
        })
        if job.finishTime and state == "completed" and (not stage.finishTime or job.finishTime > stage.finishTime) then
          stage.finishTime = job.finishTime
        end
        for _, task in ipairs(type(deployment.tasks) == "table" and deployment.tasks or {}) do
          strip_nulls(task)
          local task_state, task_result = state_of(task.status)
          table.insert(records, {
            id = "task:" .. phase.id .. ":" .. (job.id or index) .. ":" .. task.id,
            type = "Task",
            parentId = job_id,
            name = task.name or "Task",
            order = task.rank,
            state = task_state,
            result = task_result,
            workerName = type(task.agentName) == "string" and task.agentName or nil,
            startTime = task.startTime,
            finishTime = task.finishTime,
            issues = issues_of(task),
            -- Started tasks have a log (served once uploaded)
            log = task_state ~= "pending" and { id = env.id .. "/" .. phase.id .. "/" .. task.id } or nil,
          })
        end
      end
    end
  end
  return records
end

--- The timeline records of a release (see M.records_of). opts.silent as in list_runs
function M.get_timeline(run_id, callback, opts)
  fetch_release(run_id, opts, function(data, err)
    if not data then
      return callback(nil, err)
    end
    callback(M.records_of(vim.deepcopy(data)))
  end)
end

--- Lines of the log of a task (log_id "<environment>/<deploy phase>/<task>"), from
--- opts.start_line (1-based) on. The API serves the whole log as text: the lines already shown
--- are dropped here
function M.get_log(run_id, log_id, callback, opts)
  opts = opts or {}
  local env, phase, task = tostring(log_id):match("^(%d+)/(%d+)/(%d+)$")
  if not env then
    return vim.schedule(function()
      callback(nil, "not a release task log: " .. tostring(log_id))
    end)
  end
  request({
    path = path("releases/" .. M.number(run_id) .. "/environments/" .. env .. "/deployPhases/" .. phase
      .. "/tasks/" .. task .. "/logs?api-version=7.1"),
    accept = "text/plain",
    raw = true,
    silent = opts.silent,
    on_success = function(text)
      local lines = vim.split((text or ""):gsub("\r\n", "\n"), "\n", { plain = true })
      if lines[#lines] == "" then
        table.remove(lines)
      end
      callback(vim.list_slice(lines, opts.start_line or 1))
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Deployments ---------------------------------------------------------------------

-- Change the status of an environment of a release (deploy: "inProgress", cancel: "canceled")
local function set_environment(release_number, env_id, status, comment, callback)
  request({
    path = path("releases/" .. release_number .. "/environments/" .. env_id .. "?api-version=7.1"),
    method = "PATCH",
    body = { status = status, comment = comment or vim.NIL, scheduledDeploymentTime = vim.NIL, variables = vim.empty_dict() },
    silent = true,
    on_success = function()
      fetched[release_number] = nil
      callback(true)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

--- Whether stage `stage` (a Stage record of M.records_of) can be deployed: it is neither
--- deploying nor waiting to
function M.can_deploy(stage)
  return stage.type == "Stage" and stage.env_id ~= nil and not ACTIVE[stage.env_status]
end

--- The stages of a release's records that can be deployed, in pipeline order
function M.deployable_stages(records)
  return vim.tbl_filter(M.can_deploy, builds_api.stages(records))
end

--- Deploy stage `stage` of release `run_id` (or deploy it again); callback(true) or
--- callback(nil, err)
function M.deploy(run_id, stage, callback)
  set_environment(M.number(run_id), stage.env_id, "inProgress", "Deployed from Workhorse", callback)
end

--- Cancel the deployments of release `run_id`: every stage deploying or waiting to;
--- callback(run) with the release as it is then, or callback(nil, err)
function M.cancel_build(run_id, callback)
  local number = M.number(run_id)
  fetched[number] = nil
  fetch_release(run_id, nil, function(data, err)
    if not data then
      return callback(nil, err)
    end
    local active = vim.tbl_filter(function(env)
      return type(env) == "table" and ACTIVE[env.status]
    end, type(data.environments) == "table" and data.environments or {})
    if #active == 0 then
      return callback(M.map_release(vim.deepcopy(data)))
    end
    local pending, failed = #active, nil
    for _, env in ipairs(active) do
      set_environment(number, env.id, "canceled", "Canceled from Workhorse", function(ok, set_err)
        failed = failed or (not ok and set_err) or nil
        pending = pending - 1
        if pending == 0 then
          if failed then
            return callback(nil, failed)
          end
          M.get_build(run_id, callback, { silent = true })
        end
      end)
    end
  end)
end

-- New releases --------------------------------------------------------------------

--- The versions each artifact of release definition `id` can be released with (what the web's
--- "Create a new release" offers): callback({ { alias, default = version, versions = { version },
--- error } }) with version = { id, name, branch }, or callback(nil, err)
function M.artifact_versions(id, callback)
  request({
    path = path("artifacts/versions?releaseDefinitionId=" .. M.number(id) .. "&api-version=7.1-preview.1"),
    silent = true,
    on_success = function(data)
      local function version(v)
        if type(v) ~= "table" then
          return nil
        end
        strip_nulls(v)
        return { id = v.id and tostring(v.id), name = v.name, branch = v.sourceBranch }
      end
      local result = {}
      for _, a in ipairs(type(data) == "table" and type(data.artifactVersions) == "table" and data.artifactVersions or {}) do
        strip_nulls(a)
        local versions = {}
        for _, v in ipairs(type(a.versions) == "table" and a.versions or {}) do
          local mapped = version(v)
          if mapped and mapped.id then
            table.insert(versions, mapped)
          end
        end
        table.insert(result, {
          alias = a.alias,
          default = version(a.defaultVersion),
          versions = versions,
          error = type(a.errorMessage) == "string" and a.errorMessage ~= "" and a.errorMessage or nil,
        })
      end
      callback(result)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

--- Create a release of release definition `id`. opts: { description, artifacts = { { alias, id,
--- name } } (the artifacts left out get their default version) }. callback(run) or
--- callback(nil, err)
function M.create_release(id, opts, callback)
  local artifacts = {}
  for _, a in ipairs(opts.artifacts or {}) do
    table.insert(artifacts, { alias = a.alias, instanceReference = { id = a.id, name = a.name or vim.NIL } })
  end
  request({
    path = path("releases?api-version=7.1"),
    method = "POST",
    body = {
      definitionId = M.number(id),
      description = opts.description or "",
      artifacts = #artifacts > 0 and artifacts or nil,
      isDraft = false,
      reason = "manual",
    },
    silent = true,
    on_success = function(data)
      callback(type(data) == "table" and M.map_release(data) or nil, type(data) ~= "table" and "empty response" or nil)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

return M
