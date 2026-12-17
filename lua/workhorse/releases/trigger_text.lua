-- Text of the triggers of a release pipeline, as the Pipeline tab (pipeline_screen/
-- release_pipeline.lua) and its forms (releases/stage_trigger.lua, releases/artifact_trigger.lua)
-- show and read them:
--
--   filters   main, -release/old, hotfix/* #urgent #prod, (default)
--             a comma-separated list: a branch (without refs/heads/; a leading - excludes it, *
--             matches anything) or "(default)" (the build pipeline's default branch), then its
--             build tags as #tag
--   schedule  none | <days> HH:MM [time zone]
--             days: daily, weekdays, weekend, or days (mon tue ... sun) and ranges (mon-fri)
--             separated by commas or spaces; the time zone is a Windows id (UTC by default)
local M = {}

local DEFAULT = "(default)"
M.DEFAULT = DEFAULT

local SHORT = { "mon", "tue", "wed", "thu", "fri", "sat", "sun" }
M.SHORT_DAYS = SHORT
local ALL, WEEKDAYS, WEEKEND = 127, 31, 96

M.TRIGGERS = { "after release", "after stage", "manual" }
local TRIGGER_OF = { ["after release"] = "release", ["after stage"] = "stage", manual = "manual" }
local TRIGGER_TEXT = { release = "after release", stage = "after stage", manual = "manual" }

--- The trigger kind of a Trigger value ("after release" → "release"), nil when unknown
function M.trigger_of(text)
  text = vim.trim(text or ""):lower():gsub("%s+", " ")
  return TRIGGER_OF[text]
end

function M.trigger_text(kind)
  return TRIGGER_TEXT[kind] or kind
end

--- yes / no as a boolean, nil when neither
function M.yes_no(text)
  text = vim.trim(text or ""):lower()
  if text == "yes" or text == "y" or text == "true" then
    return true
  elseif text == "no" or text == "n" or text == "false" then
    return false
  end
end

-- Filters --------------------------------------------------------------------------

local function filter_text(f)
  local text = f.default_branch and DEFAULT or ((f.exclude and "-" or "") .. (f.branch ~= "" and f.branch or "*"))
  for _, tag in ipairs(f.tags or {}) do
    text = text .. " #" .. tag
  end
  return text
end

--- A list of filters ({ branch, exclude, tags, default_branch }) as text
function M.format_filters(filters)
  return table.concat(vim.tbl_map(filter_text, filters or {}), ", ")
end

--- The filters of a text: { filter } or nil and an error
function M.parse_filters(text)
  local result = {}
  for item in (text or ""):gmatch("[^,]+") do
    item = vim.trim(item)
    if item ~= "" then
      local f = { branch = "", exclude = false, tags = {}, default_branch = false }
      local branch
      for word in item:gmatch("%S+") do
        if word:sub(1, 1) == "#" then
          if #word == 1 then
            return nil, "an empty tag in " .. item
          end
          table.insert(f.tags, word:sub(2))
        elseif branch then
          return nil, "one branch per filter (separate them with commas): " .. item
        else
          branch = word
        end
      end
      if not branch then
        return nil, "a filter without a branch: " .. item .. " (* is any branch)"
      end
      if branch:lower() == DEFAULT then
        f.default_branch = true
      else
        f.exclude = branch:sub(1, 1) == "-"
        f.branch = branch:gsub("^[%+%-]", ""):gsub("^refs/heads/", "")
        if f.branch == "" then
          return nil, "a filter without a branch: " .. item
        end
      end
      table.insert(result, f)
    end
  end
  return result
end

--- Whether two lists of filters are the same (order aside)
function M.same_filters(a, b)
  local key = require("workhorse.api.releases").filter_key
  local ka, kb = vim.tbl_map(key, a or {}), vim.tbl_map(key, b or {})
  table.sort(ka)
  table.sort(kb)
  return vim.deep_equal(ka, kb)
end

-- Schedules ------------------------------------------------------------------------

local function days_text(mask)
  if mask == ALL then
    return "daily"
  elseif mask == WEEKDAYS then
    return "weekdays"
  elseif mask == WEEKEND then
    return "weekend"
  end
  local days = {}
  for i, day in ipairs(SHORT) do
    if bit.band(mask, bit.lshift(1, i - 1)) ~= 0 then
      table.insert(days, day)
    end
  end
  return table.concat(days, ",")
end

--- A schedule ({ days, hour, minute, tz }) as text, "none" for nil
function M.format_schedule(s)
  if not s then
    return "none"
  end
  return ("%s %02d:%02d%s"):format(days_text(s.days), s.hour, s.minute,
    (s.tz and s.tz ~= "") and (" " .. s.tz) or "")
end

local function day_index(word)
  word = word:lower():sub(1, 3)
  for i, day in ipairs(SHORT) do
    if day == word then
      return i
    end
  end
end

--- The schedule of a text: { days, hour, minute, tz }, false for none, or nil and an error
function M.parse_schedule(text)
  text = vim.trim(text or "")
  if text == "" or text:lower() == "none" then
    return false
  end
  local days_part, hour, minute, tz = text:match("^(.-)%s+(%d%d?):(%d%d)%s*(.*)$")
  if not days_part then
    return nil, "a schedule is <days> HH:MM [time zone], or none"
  end
  hour, minute = tonumber(hour), tonumber(minute)
  if hour > 23 or minute > 59 then
    return nil, "not a time: " .. text:match("%d%d?:%d%d")
  end
  local mask = 0
  local lower = vim.trim(days_part):lower()
  if lower == "daily" or lower == "every day" then
    mask = ALL
  elseif lower == "weekdays" then
    mask = WEEKDAYS
  elseif lower == "weekend" or lower == "weekends" then
    mask = WEEKEND
  else
    for word in lower:gmatch("[^,%s]+") do
      local from, to = word:match("^(%a+)%-(%a+)$")
      local a, b = day_index(from or word), day_index(to or word)
      if not a or not b then
        return nil, "not a day: " .. word .. " (mon tue wed thu fri sat sun, daily, weekdays, weekend)"
      end
      local i = a
      while true do
        mask = bit.bor(mask, bit.lshift(1, i - 1))
        if i == b then
          break
        end
        i = i % 7 + 1
      end
    end
  end
  if mask == 0 then
    return nil, "a schedule needs its days"
  end
  return { days = mask, hour = hour, minute = minute, tz = tz ~= "" and tz or "UTC" }
end

--- Whether two schedules (nil or false for none) are the same
function M.same_schedule(a, b)
  if not a or not b then
    return not a == not b
  end
  return a.days == b.days and a.hour == b.hour and a.minute == b.minute and (a.tz or "UTC") == (b.tz or "UTC")
end

-- Summaries (the Pipeline tab's hints) ----------------------------------------------

--- One line telling when a stage deploys (its trigger, filters and schedule)
function M.stage_summary(stage)
  local parts = {}
  if stage.trigger == "stage" then
    table.insert(parts, "after " .. table.concat(stage.after, ", ") .. (stage.partial and " (or partially succeeded)" or ""))
  else
    table.insert(parts, M.trigger_text(stage.trigger))
  end
  if stage.trigger ~= "manual" then
    local aliases = vim.tbl_keys(stage.filters or {})
    table.sort(aliases)
    for _, alias in ipairs(aliases) do
      if #stage.filters[alias] > 0 then
        table.insert(parts, "filter " .. alias .. ": " .. M.format_filters(stage.filters[alias]))
      end
    end
    if stage.schedule then
      table.insert(parts, "scheduled " .. M.format_schedule(stage.schedule))
    end
  end
  return table.concat(parts, " · ")
end

--- One line telling when an artifact creates releases (its continuous deployment trigger)
function M.cd_summary(artifact)
  local cd = artifact.cd
  local parts = { tostring(artifact.type or "artifact"):lower() }
  if artifact.definition_name then
    table.insert(parts, artifact.definition_name)
  end
  if not cd or not cd.enabled then
    table.insert(parts, "no continuous deployment")
  else
    local filters = vim.deepcopy(cd.branches)
    if cd.default_branch then
      table.insert(filters, 1, { default_branch = true, tags = {} })
    end
    table.insert(parts, "continuous deployment: " .. (#filters > 0 and M.format_filters(filters) or "any branch"))
  end
  return table.concat(parts, " · ")
end

return M
