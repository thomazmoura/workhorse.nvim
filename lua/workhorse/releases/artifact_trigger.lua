-- Form of the continuous deployment trigger of a build artifact of a release pipeline (opened by
-- <CR> on an artifact of the Pipeline tab, pipeline_screen/release_pipeline.lua), on
-- releases/trigger_form.lua:
--
--   Continuous deployment of _MyApp-CI (MyApp-Deploy)
--   Enabled: yes                      yes: every new build creates a release
--   Branches: main, -release/old      the builds that do (none: any branch)
--   Default branch: no                also the build pipeline's default branch
--
-- The branch syntax (- excludes, #tag) is releases/trigger_text.lua's; saving puts the
-- artifactSource triggers of the alias back (api/releases.lua apply_cd).
local M = {}

local releases_api = require("workhorse.api.releases")
local trigger_form = require("workhorse.releases.trigger_form")
local text = require("workhorse.releases.trigger_text")

--- Open the form of the continuous deployment trigger of `artifact` (of definition.artifacts) of
--- release pipeline `definition` (get_definition_full's); on_saved() runs once it was saved
function M.open(definition, artifact, on_saved)
  local cd = artifact.cd or { enabled = false, branches = {}, default_branch = false }
  local branches
  local function disabled(values)
    if text.yes_no(values["enabled"]) == false then
      return "continuous deployment is off"
    end
  end
  local function yes_no_field(key, value, hint)
    return {
      key = key,
      value = value and "yes" or "no",
      hint = hint,
      choices = function()
        return { "yes", "no" }
      end,
      check = function(v)
        if text.yes_no(v) == nil then
          return "yes or no"
        end
      end,
      same = function(a, b)
        return text.yes_no(a) == text.yes_no(b)
      end,
    }
  end

  local default_field = yes_no_field("Default branch", cd.default_branch, "yes: also the build pipeline's default branch")
  default_field.ignored = disabled
  local fields = {
    yes_no_field("Enabled", cd.enabled, "yes: every new build creates a release"),
    {
      key = "Branches",
      value = text.format_filters(cd.branches),
      hint = "empty: any branch · -excludes · #tag",
      list = true,
      choices = function()
        return branches or {}
      end,
      ignored = disabled,
      check = function(value)
        local filters, err = text.parse_filters(value)
        if not filters then
          return err
        end
        for _, f in ipairs(filters) do
          if f.default_branch then
            return "the default branch is the Default branch line"
          end
        end
      end,
      same = function(a, b)
        local fa, fb = text.parse_filters(a), text.parse_filters(b)
        return fa ~= nil and fb ~= nil and text.same_filters(fa, fb)
      end,
    },
    default_field,
  }

  local form = trigger_form.open({
    title = " Workhorse: continuous deployment of " .. artifact.alias .. " ",
    heading = "Continuous deployment of " .. artifact.alias .. " (" .. definition.name .. ")",
    name = "Workhorse|artifact-trigger",
    what = "the continuous deployment of " .. artifact.alias,
    confirm_title = "Changes to the continuous deployment of " .. artifact.alias,
    definition = definition,
    fields = fields,
    build = function(values)
      return {
        enabled = text.yes_no(values["enabled"]) == true,
        branches = text.parse_filters(values["branches"]) or {},
        default_branch = text.yes_no(values["default branch"]) == true,
      }
    end,
    apply = function(data, change)
      local found = false
      for _, a in ipairs(type(data.artifacts) == "table" and data.artifacts or {}) do
        if type(a) == "table" and tostring(a.alias):lower() == tostring(artifact.alias):lower() then
          found = true
        end
      end
      if not found then
        return false, artifact.alias .. " is no longer an artifact of the pipeline"
      end
      releases_api.apply_cd(data, artifact.alias, change)
    end,
    on_saved = on_saved,
  })

  trigger_form.branches_of(artifact, function(list)
    branches = list
    trigger_form.refresh(form)
  end)
end

return M
