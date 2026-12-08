-- Screen of one agent, opened by <CR> on the agent pools screen: one editable buffer styled like
-- the library screen, a "name" title (<CR> on it goes back to the list) and three sections, each
-- under its title line with its lines indented one level:
--
--   build-01                         online · idle · v4.248.0 · pool Default
--   ───── ◇ ─────           (virtual lines: never in the text; frozen while scrolling)
--   General
--     Enabled: yes
--
--   ───── ◇ ─────
--
--   Custom capabilities     (the agent's user capabilities: edited freely)
--     JAVA_HOME: /usr/lib/jvm/java-17
--
--   System capabilities     (what the agent found on its machine: read-only)
--     Agent.Name: build-01
--
-- Enabled is yes or no (completed; true/false and on/off are read too): a disabled agent takes no
-- new jobs. The custom capabilities are "name: value" lines (ui/variable_lines.lua): a new line
-- adds one, a deleted line removes it. The system capabilities are shown as the agent reported
-- them: edits there are flagged and never saved (<leader>R restores them). Saving (<leader><leader>)
-- lists the changes of both editable sections in one confirmation, then sets Enabled and replaces
-- the custom capabilities, in that order.
local M = {}

local agents_api = require("workhorse.api.agents")
local guides = require("workhorse.buffer_tree.guides")
local pinned = require("workhorse.ui.pinned")
local choices = require("workhorse.ui.choices")
local variable_lines = require("workhorse.ui.variable_lines")

local SECTIONS = { "general", "custom", "system" }
local LABELS = { general = "General", custom = "Custom capabilities", system = "System capabilities" }
local SECTION_OF_LABEL = {}
for _, section in ipairs(SECTIONS) do
  SECTION_OF_LABEL[LABELS[section]:lower()] = section
end

local ENABLED = "Enabled"
local FLAGS = {}
local NOUN = "capability"
local TRUE = { yes = true, ["true"] = true, on = true, enabled = true }
local FALSE = { no = true, ["false"] = true, off = true, disabled = true }

local ns = vim.api.nvim_create_namespace("workhorse_agent")
-- Separators, drawn apart so a resize redraws them alone
local rules_ns = vim.api.nvim_create_namespace("workhorse_agent_rules")

-- Per-buffer state: { pool, agent, loading, loaded, saving, system_lines (as rendered) }
local buffers = {}
-- ["pool id:agent id"] = bufnr
local screens = {}

local function notify(msg, level)
  vim.notify("Workhorse: " .. msg, level or vim.log.levels.INFO)
end

local function yes_no(enabled)
  return enabled and "yes" or "no"
end

-- Capabilities ({ [name] = value }) as variables ({ [name] = { value } }) and back
local function wrap(caps)
  local result = {}
  for name, value in pairs(caps or {}) do
    result[name] = { value = value }
  end
  return result
end

local function unwrap(variables)
  local result = {}
  for name, var in pairs(variables) do
    result[name] = var.value or ""
  end
  return result
end

-- Sections ----------------------------------------------------------------------

--- Section named by a header line (its title, unindented), nil for any other line
function M.parse_header(line)
  local label = (line or ""):match("^(%S.-)%s*$")
  return label and SECTION_OF_LABEL[label:lower()]
end

-- Section named by buffer line `lnum`, never the title (an agent may be named "General")
local function header_at(lnum, line)
  return lnum > 1 and M.parse_header(line) or nil
end

-- Line 1 is the title unless it was deleted (a blank line or a section header took its place)
local function is_title(bufnr, lnum)
  if lnum ~= 1 then
    return false
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] or ""
  local state = buffers[bufnr]
  return (state and line == state.agent.name) or (not line:match("^%s*$") and not M.parse_header(line))
end

local function dedent(line)
  return line:sub(math.min(#line:match("^ *"), guides.width()) + 1)
end

local function indent(lines)
  local prefix = guides.prefix(1)
  return vim.tbl_map(function(line)
    return line:match("^%s*$") and "" or prefix .. line
  end, lines)
end

-- { [section] = header lnum }
local function headers(bufnr)
  local result = {}
  for lnum, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
    local section = header_at(lnum, line)
    if section and not result[section] then
      result[section] = lnum
    end
  end
  return result
end

-- Lines first..last of `section` (after its header, up to the next header), nil when its header
-- is gone
local function section_range(bufnr, section)
  local all = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local first
  for lnum, line in ipairs(all) do
    local found = header_at(lnum, line)
    if first and found then
      return first, lnum - 1
    elseif found == section then
      first = lnum + 1
    end
  end
  if first then
    return first, #all
  end
end

-- Lines of `section` without their indent, and the buffer line number before the first one
local function section_lines(bufnr, section)
  local first, last = section_range(bufnr, section)
  if not first then
    return nil
  end
  return vim.tbl_map(dedent, vim.api.nvim_buf_get_lines(bufnr, first - 1, last, false)), first - 1
end

local function section_at(bufnr, lnum)
  local current
  for l, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, lnum, false)) do
    current = header_at(l, line) or current
  end
  return current
end

local function missing_header(section)
  return ("The %s line is missing (<leader>R reloads)"):format(LABELS[section])
end

-- Replace the lines of `section` (a blank line keeps it apart from the next one). A section
-- whose header was deleted gets it back
local function set_section(bufnr, section, lines)
  lines = indent(lines)
  local index = vim.fn.index(SECTIONS, section) + 1
  if index < #SECTIONS then
    table.insert(lines, "")
  end
  local first, last = section_range(bufnr, section)
  if first then
    vim.api.nvim_buf_set_lines(bufnr, first - 1, last, false, lines)
    return
  end
  local found = headers(bufnr)
  local row = vim.api.nvim_buf_line_count(bufnr)
  for i = index + 1, #SECTIONS do
    if found[SECTIONS[i]] then
      row = found[SECTIONS[i]] - 1
      break
    end
  end
  table.insert(lines, 1, LABELS[section])
  vim.api.nvim_buf_set_lines(bufnr, row, row, false, lines)
end

-- Content of each section, from the agent
local function content(section, agent)
  if section == "general" then
    return { ENABLED .. ": " .. yes_no(agent.enabled) }
  elseif section == "custom" then
    return variable_lines.render(wrap(agent.user_capabilities), FLAGS)
  end
  return variable_lines.render(wrap(agent.system_capabilities), FLAGS)
end

-- Parsing and changes -----------------------------------------------------------

-- The Enabled line: { lnum, enabled (nil when invalid), invalid }, plus errors
local function parse_general(bufnr)
  local lines, offset = section_lines(bufnr, "general")
  if not lines then
    return nil, { missing_header("general") }
  end
  local result, errors = {}, {}
  for i, line in ipairs(lines) do
    if not line:match("^%s*$") then
      local lnum = offset + i
      local key, value = line:match("^%s*([^:]-)%s*:%s*(.-)%s*$")
      if not key or key:lower() ~= ENABLED:lower() then
        table.insert(errors, ("Line %d: only \"%s: yes|no\" goes in the General section"):format(lnum, ENABLED))
      elseif result.lnum then
        table.insert(errors, ("Line %d: %s appears more than once"):format(lnum, ENABLED))
      else
        result.lnum = lnum
        local v = value:lower()
        if TRUE[v] then
          result.enabled = true
        elseif FALSE[v] then
          result.enabled = false
        else
          result.invalid = true
          table.insert(errors, ("Line %d: %s is yes or no, not \"%s\""):format(lnum, ENABLED, value))
        end
      end
    end
  end
  if not result.lnum and #errors == 0 then
    table.insert(errors, ("The %s line is missing (<leader>R reloads)"):format(ENABLED))
  end
  return result, errors
end

-- Changes of the buffer: { enabled = new value (nil when unchanged), caps = { variables = new
-- map, diffs } }, plus errors
local function detect(bufnr)
  local state = buffers[bufnr]
  local changes = {}
  local general, errors = parse_general(bufnr)
  if general and general.enabled ~= nil and general.enabled ~= state.agent.enabled then
    changes.enabled = general.enabled
  end
  local current = wrap(state.agent.user_capabilities)
  local lines, offset = section_lines(bufnr, "custom")
  if not lines then
    table.insert(errors, missing_header("custom"))
    changes.caps = { variables = current, diffs = {} }
  else
    local entries, parse_errors = variable_lines.parse(lines, offset, FLAGS, NOUN)
    vim.list_extend(errors, parse_errors)
    local caps, detect_errors = variable_lines.detect(current, entries)
    vim.list_extend(errors, detect_errors)
    changes.caps = caps
  end
  if not section_range(bufnr, "system") then
    table.insert(errors, missing_header("system"))
  end
  return changes, errors
end

local function count(changes)
  return (changes.enabled ~= nil and 1 or 0) + #changes.caps.diffs
end

local function update_modified(bufnr)
  local state = buffers[bufnr]
  if not state or not state.loaded or state.loading then
    return
  end
  local changes, errors = detect(bufnr)
  vim.bo[bufnr].modified = count(changes) > 0 or #errors > 0
end

-- Decoration --------------------------------------------------------------------

local function window_width(bufnr)
  local win = vim.fn.win_findbuf(bufnr)[1]
  local width = win and vim.api.nvim_win_get_width(win) or vim.o.columns
  if win then
    width = width - vim.fn.getwininfo(win)[1].textoff
  end
  return width
end

-- The separators: under the title, and above every section title but the first one
local function draw_rules(bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr, rules_ns, 0, -1)
  local rule = require("workhorse.ui.header").rule(window_width(bufnr))
  if is_title(bufnr, 1) then
    vim.api.nvim_buf_set_extmark(bufnr, rules_ns, 0, 0, { virt_lines = { rule } })
  end
  local found = headers(bufnr)
  local first
  for _, section in ipairs(SECTIONS) do
    if found[section] then
      first = first or section
      if section ~= first then
        vim.api.nvim_buf_set_extmark(bufnr, rules_ns, found[section] - 1, 0,
          { virt_lines = { rule, { { "" } } }, virt_lines_above = true })
      end
    end
  end
  pinned.schedule_refresh(bufnr)
end

-- Right side of the title: online or offline, what it does, its version and pool
local function title_meta(state)
  local agent = state.agent
  local list = require("workhorse.agent_pools")
  local chunks = {
    { list.CIRCLE .. (agent.online and " online" or " offline"), agent.online and "WorkhorseAgentOnline"
      or "WorkhorseAgentOffline" },
    { " · ", "WorkhorseBuildMeta" },
  }
  if agent.online or agent.running then
    vim.list_extend(chunks, list.activity(agent))
    table.insert(chunks, { " · ", "WorkhorseBuildMeta" })
  end
  local parts = {}
  if agent.version ~= "" then
    table.insert(parts, "v" .. agent.version)
  end
  table.insert(parts, "pool " .. state.pool.name)
  table.insert(chunks, { table.concat(parts, " · "), "WorkhorseBuildMeta" })
  return chunks
end

-- An extmark on buffer line `lnum`, at opts.col (default 0)
local function mark(bufnr, lnum, opts)
  local col = opts.col or 0
  opts = vim.tbl_extend("force", {}, opts)
  opts.col = nil
  pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, lnum - 1, col, opts)
end

-- Lines without the blank ones at their end
local function trim_end(lines)
  local result = vim.list_slice(lines)
  while #result > 0 and result[#result]:match("^%s*$") do
    table.remove(result)
  end
  return result
end

--- Highlights and hints of the whole buffer
function M.decorate(bufnr)
  local state = buffers[bufnr]
  if not state then
    return
  end
  guides.draw(bufnr, { boundary = M.parse_header })
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  if is_title(bufnr, 1) then
    local line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
    mark(bufnr, 1, { end_col = #line, hl_group = "WorkhorseBuildHeader" })
    mark(bufnr, 1, { virt_text = title_meta(state), virt_text_pos = "right_align" })
  end
  local found = headers(bufnr)
  for _, lnum in pairs(found) do
    local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
    mark(bufnr, lnum, { end_col = #line, hl_group = "WorkhorseRunSection" })
    mark(bufnr, lnum, { end_col = #line, hl_group = "WorkhorseBold", priority = 4097 })
  end
  draw_rules(bufnr)
  if not state.loaded then
    return
  end

  -- General: the Enabled line, and what it was
  local general = parse_general(bufnr)
  if general and general.lnum then
    local line = vim.api.nvim_buf_get_lines(bufnr, general.lnum - 1, general.lnum, false)[1]
    local col = #line:match("^%s*")
    local colon = line:find(":", 1, true)
    mark(bufnr, general.lnum, { col = col, end_col = colon - 1, hl_group = "WorkhorseRunKey" })
    local virt
    if general.invalid then
      virt = { "  yes or no", "DiagnosticError" }
    elseif general.enabled ~= state.agent.enabled then
      virt = { "  [was " .. yes_no(state.agent.enabled) .. "]", "DiagnosticWarn" }
    else
      virt = { general.enabled and "  takes new jobs" or "  takes no new jobs", "WorkhorseRunHint" }
    end
    mark(bufnr, general.lnum, { virt_text = { virt } })
  end

  -- Custom capabilities: [new] / [was ...] hints
  local lines, offset = section_lines(bufnr, "custom")
  if lines then
    local entries = variable_lines.parse(lines, offset, FLAGS, NOUN)
    if #entries == 0 then
      mark(bufnr, found.custom, { virt_text = { { "  none yet: add \"name: value\" lines", "WorkhorseRunHint" } } })
    end
    variable_lines.decorate(bufnr, ns, entries, wrap(state.agent.user_capabilities), { flags = FLAGS })
  end

  -- System capabilities: highlighted while untouched, flagged once edited
  local first, last = section_range(bufnr, "system")
  if first then
    local current = trim_end(vim.api.nvim_buf_get_lines(bufnr, first - 1, last, false))
    local expected = trim_end(state.system_lines or {})
    local edited = #current ~= #expected
    for i, text in ipairs(expected) do
      local lnum = first + i - 1
      if current[i] ~= text then
        edited = true
      else
        local col = #text:match("^%s*")
        local colon = text:find(":", col + 1, true)
        if colon then
          mark(bufnr, lnum, { col = col, end_col = colon - 1, hl_group = "WorkhorseRunKey" })
          mark(bufnr, lnum, { col = colon, end_col = #text, hl_group = "WorkhorsePolicyReadonly" })
        end
      end
    end
    local n = vim.tbl_count(state.agent.system_capabilities or {})
    local chunks = { { ("  %d · read-only"):format(n), "WorkhorseBuildMeta" } }
    if edited then
      table.insert(chunks, { "  [edits here are not saved: <leader>R restores]", "DiagnosticWarn" })
    end
    mark(bufnr, first - 1, { virt_text = chunks })
  end
end

-- Rendering ---------------------------------------------------------------------

-- The whole screen from the agent (the cursor stays where it was)
local function render(bufnr)
  local state = buffers[bufnr]
  local agent = state.agent
  local lines = { agent.name }
  for i, section in ipairs(SECTIONS) do
    table.insert(lines, LABELS[section])
    local section_content = indent(content(section, agent))
    if section == "system" then
      state.system_lines = section_content
    end
    vim.list_extend(lines, section_content)
    if i < #SECTIONS then
      table.insert(lines, "")
    end
  end
  local cursors = {}
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    cursors[win] = vim.api.nvim_win_get_cursor(win)
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  for win, cursor in pairs(cursors) do
    pcall(vim.api.nvim_win_set_cursor, win, cursor)
  end
  state.loaded = true
  vim.bo[bufnr].modified = false
  M.decorate(bufnr)
end

local function load(bufnr)
  local state = buffers[bufnr]
  state.loading = true
  agents_api.get_agent(state.pool.id, state.agent.id, function(fresh, err)
    if not buffers[bufnr] or not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    state.loading = false
    if not fresh then
      notify("Failed to load the agent " .. state.agent.name .. ": " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    state.agent = fresh
    render(bufnr)
  end)
end

-- Save --------------------------------------------------------------------------

--- Confirm the changes (Enabled and the custom capabilities) in one list, then apply them
function M.save(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = buffers[bufnr]
  if not state then
    return
  end
  if state.loading or not state.loaded then
    return notify("The agent is still loading", vim.log.levels.WARN)
  end
  if state.saving then
    return notify("Already saving the agent", vim.log.levels.WARN)
  end
  local changes, errors = detect(bufnr)
  if #errors > 0 then
    return notify("Fix errors before saving:\n" .. table.concat(errors, "\n"), vim.log.levels.WARN)
  end
  if count(changes) == 0 then
    vim.bo[bufnr].modified = false
    return notify("No changes to apply")
  end
  local agent, pool = state.agent, state.pool
  local entries = {}
  if changes.enabled ~= nil then
    table.insert(entries, { text = LABELS.general, hl = "WorkhorseBuildHeader" })
    table.insert(entries, { text = ("~ %s: %s → %s"):format(ENABLED, yes_no(agent.enabled), yes_no(changes.enabled)),
      hl = "DiagnosticWarn" })
  end
  if #changes.caps.diffs > 0 then
    table.insert(entries, { text = LABELS.custom, hl = "WorkhorseBuildHeader" })
    vim.list_extend(entries, variable_lines.confirm_entries(changes.caps.diffs, FLAGS))
  end
  require("workhorse.ui.list_confirm").show("Changes to " .. agent.name, entries, function(confirmed)
    if not confirmed then
      return
    end
    state.saving = true

    local function done()
      state.saving = false
      if vim.api.nvim_buf_is_valid(bufnr) then
        M.decorate(bufnr)
        update_modified(bufnr)
      end
      -- The list shows whether it is enabled
      require("workhorse.agent_pools").changed(pool.id)
    end

    local function save_capabilities()
      local n = #changes.caps.diffs
      if n == 0 then
        return done()
      end
      local capabilities = unwrap(changes.caps.variables)
      agents_api.update_user_capabilities(pool.id, agent.id, capabilities, function(saved, err)
        if not saved then
          notify("Failed to save the custom capabilities of " .. agent.name .. ": " .. tostring(err),
            vim.log.levels.ERROR)
          return done()
        end
        state.agent.user_capabilities = saved.user_capabilities or capabilities
        notify(("Saved the custom capabilities of %s (%d change%s)"):format(agent.name, n, n == 1 and "" or "s"))
        if vim.api.nvim_buf_is_valid(bufnr) then
          set_section(bufnr, "custom", content("custom", state.agent))
        end
        done()
      end)
    end

    if changes.enabled == nil then
      return save_capabilities()
    end
    agents_api.set_enabled(pool.id, agent.id, changes.enabled, function(saved, err)
      if not saved then
        -- The capabilities are not sent either: the confirmation listed both
        notify(("Failed to %s %s: %s"):format(changes.enabled and "enable" or "disable", agent.name, tostring(err)),
          vim.log.levels.ERROR)
        return done()
      end
      state.agent.enabled = changes.enabled
      notify(("%s %s"):format(changes.enabled and "Enabled" or "Disabled", agent.name))
      if vim.api.nvim_buf_is_valid(bufnr) then
        set_section(bufnr, "general", content("general", state.agent))
      end
      save_capabilities()
    end)
  end)
end

--- Reload the agent screen `bufnr` (default: current), asking first when there are unsaved
--- changes; false when it is not one
function M.refresh(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = buffers[bufnr]
  if not state then
    return false
  end
  if state.saving then
    notify("Wait for the save to finish", vim.log.levels.WARN)
    return true
  end
  if vim.bo[bufnr].modified and vim.fn.confirm("Discard the pending changes and reload?", "&Discard\n&Cancel", 2) ~= 1 then
    return true
  end
  load(bufnr)
  return true
end

-- Buffer ------------------------------------------------------------------------

-- Move the cursor `count` section headers down (or up with a negative count)
local function jump(bufnr, count_)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local lnums = vim.tbl_values(headers(bufnr))
  table.sort(lnums)
  if count_ < 0 then
    lnums = vim.fn.reverse(lnums)
  end
  local target
  local left = math.abs(count_)
  for _, lnum in ipairs(lnums) do
    if (count_ > 0 and lnum > row) or (count_ < 0 and lnum < row) then
      target = lnum
      left = left - 1
      if left == 0 then
        break
      end
    end
  end
  if target then
    vim.cmd("normal! m'")
    vim.api.nvim_win_set_cursor(0, { target, 0 })
  end
end

local function goto_section(bufnr, section)
  local lnum = headers(bufnr)[section]
  if lnum then
    vim.cmd("normal! m'")
    vim.api.nvim_win_set_cursor(0, { lnum, 0 })
    vim.cmd("normal! zt")
  end
end

local function back(bufnr)
  require("workhorse.agent_pools").show(buffers[bufnr].pool)
end

local function setup_keymaps(bufnr)
  local function map(lhs, fn, desc, mode)
    vim.keymap.set(mode or "n", lhs, fn, { buffer = bufnr, silent = true, desc = "Workhorse: " .. desc })
  end
  require("workhorse.ui.send").map(bufnr, function()
    M.save(bufnr)
  end, "apply the changes to the agent")
  map("<leader>R", function()
    M.refresh(bufnr)
  end, "reload the agent")
  -- <CR> goes back to the list on the title; elsewhere it moves down as usual
  map("<CR>", function()
    local count_ = vim.v.count1
    if is_title(bufnr, vim.api.nvim_win_get_cursor(0)[1]) then
      return back(bufnr)
    end
    vim.cmd("normal! " .. count_ .. "+")
  end, "back to the agents (on the title)")
  map("-", function()
    back(bufnr)
  end, "back to the agents")
  map("}", function()
    jump(bufnr, vim.v.count1)
  end, "next section", { "n", "x", "o" })
  map("{", function()
    jump(bufnr, -vim.v.count1)
  end, "previous section", { "n", "x", "o" })
  for i, section in ipairs(SECTIONS) do
    map("g" .. i, function()
      goto_section(bufnr, section)
    end, LABELS[section] .. " section")
  end
  local function open_web()
    local state = buffers[bufnr]
    require("workhorse.builds").open_url(agents_api.web_url(state.pool.id, state.agent.id))
  end
  map("gw", open_web, "open the agent in the browser")
  map("gb", open_web, "open the agent in the browser")
  require("workhorse.builds").map_yank(bufnr, open_web, "the agent")
  -- Accept a completion with <CR>; a plain new line otherwise
  vim.keymap.set("i", "<CR>", choices.insert_cr, { buffer = bufnr, silent = true, expr = true,
    desc = "Workhorse: accept the completion" })
end

local function setup_autocmds(bufnr)
  local group = vim.api.nvim_create_augroup("workhorse_agent_screen_" .. bufnr, { clear = true })
  -- :w does not send (an auto-save plugin must not apply anything): <leader><leader> does
  require("workhorse.ui.send").ignore_write(bufnr, group)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      M.decorate(bufnr)
      update_modified(bufnr)
    end,
  })
  -- The separators span the window
  vim.api.nvim_create_autocmd({ "BufWinEnter", "VimResized", "WinResized" }, {
    group = group,
    callback = function()
      if vim.api.nvim_buf_is_valid(bufnr) and #vim.fn.win_findbuf(bufnr) > 0 then
        draw_rules(bufnr)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      pcall(vim.api.nvim_del_augroup_by_id, group)
      local state = buffers[bufnr]
      buffers[bufnr] = nil
      if state then
        local key = state.pool.id .. ":" .. state.agent.id
        if screens[key] == bufnr then
          screens[key] = nil
        end
      end
    end,
  })
end

local function create(pool, agent)
  local bufnr = vim.api.nvim_create_buf(true, false)
  pcall(vim.api.nvim_buf_set_name, bufnr, ("Workhorse|agent|%s|%s"):format(pool.id, agent.id))
  -- acwrite: :w does nothing (BufWriteCmd) instead of writing a file
  vim.bo[bufnr].buftype = "acwrite"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].filetype = "workhorse-agent"
  buffers[bufnr] = { pool = pool, agent = agent }
  screens[pool.id .. ":" .. agent.id] = bufnr
  guides.setup_buffer(bufnr)
  choices.attach(bufnr, {
    choices = function(b, lnum)
      local line = vim.api.nvim_buf_get_lines(b, lnum - 1, lnum, false)[1] or ""
      if section_at(b, lnum) == "general" and not header_at(lnum, line) then
        return { "yes", "no" }
      end
    end,
  })
  setup_keymaps(bufnr)
  setup_autocmds(bufnr)
  pinned.attach(bufnr, function()
    return is_title(bufnr, 1) and 1 or 0
  end)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { agent.name, guides.prefix(1) .. "Loading the agent..." })
  vim.bo[bufnr].modified = false
  return bufnr
end

--- Open the screen of `agent` (of the agent pools list) of `pool` (its existing buffer, with its
--- pending edits, when there is one)
function M.open(pool, agent)
  local bufnr = screens[pool.id .. ":" .. agent.id]
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_win_set_buf(0, bufnr)
    M.decorate(bufnr)
    return bufnr
  end
  bufnr = create(pool, vim.deepcopy(agent))
  vim.api.nvim_win_set_buf(0, bufnr)
  M.decorate(bufnr)
  load(bufnr)
  return bufnr
end

return M
