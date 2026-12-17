-- Form of the pre-deployment trigger of a stage of a release pipeline (opened by <CR> on a stage
-- of the Pipeline tab, pipeline_screen/release_pipeline.lua), on releases/trigger_form.lua:
--
--   Trigger of QA (MyApp-Deploy)
--   Trigger: after stage                after release | after stage | manual
--   Stages: Dev, UAT                    the stages it waits for (after stage)
--   Partially succeeded: no             also when they partially succeed (after stage)
--   Filter _MyApp-CI: main, -old #hot   the artifact filters, one line per artifact
--   Schedule: weekdays 03:00 UTC        none | <days> HH:MM [time zone]
--
-- Only the trigger is edited: approvals, gates and the rest of the stage stay as they are
-- (api/releases.lua apply_stage_trigger). The filter and schedule syntax is
-- releases/trigger_text.lua's.
local M = {}

local releases_api = require("workhorse.api.releases")
local trigger_form = require("workhorse.releases.trigger_form")
local text = require("workhorse.releases.trigger_text")

local function split(list_text)
  local result = {}
  for item in (list_text or ""):gmatch("[^,]+") do
    item = vim.trim(item)
    if item ~= "" then
      table.insert(result, item)
    end
  end
  return result
end

-- The stages that wait (directly or through others) for stage `name`
local function dependents(definition, name)
  local result = {}
  local queue = { name:lower() }
  while #queue > 0 do
    local current = table.remove(queue)
    for _, s in ipairs(definition.stages or {}) do
      local key = tostring(s.name):lower()
      if s.trigger == "stage" and not result[key] then
        for _, after in ipairs(s.after) do
          if after:lower() == current then
            result[key] = s.name
            table.insert(queue, key)
            break
          end
        end
      end
    end
  end
  return result
end

-- The stages of a Stages value: { canonical name } or nil and an error
local function resolve_stages(definition, stage, value)
  local by_name = {}
  for _, s in ipairs(definition.stages or {}) do
    by_name[tostring(s.name):lower()] = s.name
  end
  local waiting = dependents(definition, stage.name)
  local result, seen = {}, {}
  for _, name in ipairs(split(value)) do
    local key = name:lower()
    local canonical = by_name[key]
    if not canonical then
      return nil, "no stage " .. name
    elseif key == tostring(stage.name):lower() then
      return nil, "a stage cannot wait for itself"
    elseif waiting[key] then
      return nil, canonical .. " already waits for " .. stage.name .. " (a cycle)"
    end
    if not seen[key] then
      seen[key] = true
      table.insert(result, canonical)
    end
  end
  return result
end

local function set_of(definition, stage, value)
  local names = resolve_stages(definition, stage, value) or split(value)
  local result = vim.tbl_map(string.lower, names)
  table.sort(result)
  return result
end

local function trigger_value(values)
  return text.trigger_of(values["trigger"])
end

--- Open the trigger form of stage `stage` (of definition.stages) of release pipeline
--- `definition` (get_definition_full's); on_saved() runs once it was saved
function M.open(definition, stage, on_saved)
  local function only_after_stage(values)
    local kind = trigger_value(values)
    if kind and kind ~= "stage" then
      return "only after a stage"
    end
  end
  local function only_automatic(values)
    if trigger_value(values) == "manual" then
      return "manual stages deploy only by hand"
    end
  end

  local fields = {
    {
      key = "Trigger",
      value = text.trigger_text(stage.trigger),
      hint = "after release | after stage | manual",
      choices = function()
        return text.TRIGGERS
      end,
      check = function(value)
        if not text.trigger_of(value) then
          return "after release, after stage or manual"
        end
      end,
      same = function(a, b)
        return text.trigger_of(a) == text.trigger_of(b)
      end,
    },
    {
      key = "Stages",
      value = table.concat(stage.after, ", "),
      hint = "the stages it waits for, comma-separated",
      list = true,
      choices = function()
        local names = {}
        for _, s in ipairs(definition.stages or {}) do
          if s.id ~= stage.id then
            table.insert(names, s.name)
          end
        end
        return names
      end,
      ignored = only_after_stage,
      check = function(value)
        if #split(value) == 0 then
          return "the stages it waits for"
        end
        local _, err = resolve_stages(definition, stage, value)
        return err
      end,
      same = function(a, b)
        return vim.deep_equal(set_of(definition, stage, a), set_of(definition, stage, b))
      end,
    },
    {
      key = "Partially succeeded",
      value = stage.partial and "yes" or "no",
      hint = "yes: also when they partially succeed",
      choices = function()
        return { "yes", "no" }
      end,
      ignored = only_after_stage,
      check = function(value)
        if text.yes_no(value) == nil then
          return "yes or no"
        end
      end,
      same = function(a, b)
        return text.yes_no(a) == text.yes_no(b)
      end,
    },
  }

  -- One filter line per build artifact, and for each alias filtered already
  local aliases, seen = {}, {}
  for _, artifact in ipairs(definition.artifacts or {}) do
    if tostring(artifact.type or ""):lower() == "build" or stage.filters[artifact.alias] then
      table.insert(aliases, { alias = artifact.alias, artifact = artifact })
      seen[artifact.alias] = true
    end
  end
  for alias in pairs(stage.filters) do
    if not seen[alias] then
      table.insert(aliases, { alias = alias })
    end
  end
  local branch_choices = {}
  for _, entry in ipairs(aliases) do
    table.insert(fields, {
      key = "Filter " .. entry.alias,
      alias = entry.alias,
      value = text.format_filters(stage.filters[entry.alias]),
      hint = "empty: any build · -excludes · #tag · " .. text.DEFAULT,
      list = true,
      choices = function()
        local list = { text.DEFAULT }
        vim.list_extend(list, branch_choices[entry.alias] or {})
        return list
      end,
      ignored = only_automatic,
      check = function(value)
        local _, err = text.parse_filters(value)
        return err
      end,
      same = function(a, b)
        local fa, fb = text.parse_filters(a), text.parse_filters(b)
        return fa ~= nil and fb ~= nil and text.same_filters(fa, fb)
      end,
    })
  end

  table.insert(fields, {
    key = "Schedule",
    value = text.format_schedule(stage.schedule),
    hint = "none | weekdays 03:00 [time zone]",
    choices = function()
      local tz = stage.schedule and stage.schedule.tz or "UTC"
      return { "none", "weekdays 03:00 " .. tz, "daily 03:00 " .. tz }
    end,
    ignored = only_automatic,
    check = function(value)
      local schedule, err = text.parse_schedule(value)
      if schedule == nil then
        return err
      end
    end,
    same = function(a, b)
      local sa, sb = text.parse_schedule(a), text.parse_schedule(b)
      return sa ~= nil and sb ~= nil and text.same_schedule(sa, sb)
    end,
  })

  local form = trigger_form.open({
    title = " Workhorse: trigger of " .. stage.name .. " ",
    heading = "Trigger of " .. stage.name .. " (" .. definition.name .. ")",
    name = "Workhorse|stage-trigger",
    what = "the trigger of " .. stage.name,
    confirm_title = "Changes to the trigger of " .. stage.name,
    definition = definition,
    fields = fields,
    build = function(values)
      local change = {
        trigger = trigger_value(values),
        after = resolve_stages(definition, stage, values["stages"]) or {},
        partial = text.yes_no(values["partially succeeded"]) == true,
        filters = {},
        schedule = text.parse_schedule(values["schedule"]) or nil,
      }
      for _, entry in ipairs(aliases) do
        change.filters[entry.alias] = text.parse_filters(values[("Filter " .. entry.alias):lower()]) or {}
      end
      return change
    end,
    apply = function(data, change)
      if not releases_api.apply_stage_trigger(data, stage.id, change) then
        return false, stage.name .. " is no longer in the pipeline"
      end
    end,
    on_saved = on_saved,
  })

  -- The branches of the artifacts, for their filter lines
  for _, entry in ipairs(aliases) do
    if entry.artifact then
      trigger_form.branches_of(entry.artifact, function(list)
        branch_choices[entry.alias] = list
        trigger_form.refresh(form)
      end)
    end
  end
end

return M
