-- workhorse.nvim's options as a steward.nvim screen (:Steward workhorse), read from and saved to
-- the table your Neovim config sets workhorse up with (require("workhorse").setup({ ... }), or a
-- lazy.nvim spec's opts): only that table is changed. Nothing here runs without steward.nvim.
--
-- The schema (steward/schemas/workhorse.schema.json) is made from the LuaCATS annotations and
-- the defaults in lua/workhorse/config.lua by :Steward sync workhorse; its x-steward parts
-- (completion of highlight groups, work item types and states, inline lists) are kept by hand
-- and survive a sync. A new option is annotated in config.lua, then synced.
local function home_short(path)
  return (vim.fn.fnamemodify(path, ":~"))
end

--- The keys of the maps of `value` named `names` (in order, without repeats)
local function keys_of(value, names)
  local result, seen = {}, {}
  for _, name in ipairs(names) do
    local map = type(value) == "table" and value[name]
    if type(map) == "table" then
      for _, key in ipairs(require("steward.json").keys(map)) do
        if type(key) == "string" and not seen[key] then
          seen[key] = true
          table.insert(result, key)
        end
      end
    end
  end
  return result
end

--- The defaults of workhorse's options (what the settings left out are)
local function defaults()
  local ok, config = pcall(require, "workhorse.config")
  if not ok then
    return {}
  end
  local file = vim.api.nvim_get_runtime_file("lua/workhorse/config.lua", false)[1]
  local handle = file and io.open(file, "rb")
  if not handle then
    return {}
  end
  local text = handle:read("*a")
  handle:close()
  return require("steward.source.lua").local_table(text, "defaults") or (config.get and config.get()) or {}
end

return {
  name = "workhorse",
  title = "Workhorse settings",
  order = 50,
  schema = "workhorse",
  reader = "workhorse",
  -- A value in the config may be any Lua expression (a variable, vim.env.X): !lua <expression>
  expressions = true,
  sources = {
    { name = "main", adapter = "lua", module = "workhorse", repo = "workhorse.nvim" },
  },
  generate = {
    luacats = { file = "lua/workhorse/config.lua", class = "workhorse.Config" },
    defaults = { file = "lua/workhorse/config.lua", ["local"] = "defaults" },
    base = { title = "Workhorse settings" },
  },
  providers = {
    -- The work item types the settings (or the defaults) name
    work_item_types = function(ctx)
      local types = keys_of(ctx.doc.value, { "available_states", "work_item_type_display" })
      for _, name in ipairs(keys_of(defaults(), { "available_states", "work_item_type_display" })) do
        if not vim.tbl_contains(types, name) then
          table.insert(types, name)
        end
      end
      return vim.tbl_map(function(name)
        return { word = name, menu = "work item type" }
      end, types)
    end,
    -- The states of every type, in the settings (or the defaults)
    states = function(ctx)
      local result, seen = {}, {}
      for _, source in ipairs({ ctx.doc.value, defaults() }) do
        local states = type(source) == "table" and source.available_states
        for _, name in ipairs(type(states) == "table" and require("steward.json").keys(states) or {}) do
          for _, state in ipairs(type(states[name]) == "table" and states[name] or {}) do
            if type(state) == "string" and not seen[state] then
              seen[state] = true
              table.insert(result, { word = state, menu = "state" })
            end
          end
        end
      end
      return result
    end,
  },
  on_saved = function(state, written)
    if #written > 0 then
      vim.notify(("Steward: saved %s (workhorse reads it on its next setup: restart Neovim, or :Lazy reload workhorse.nvim)")
        :format(home_short(written[1].file)))
      return true
    end
  end,
}
