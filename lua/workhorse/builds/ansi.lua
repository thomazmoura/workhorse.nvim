-- ANSI SGR escapes of the logs ("ESC[32;1m" ... "ESC[0m", as PowerShell and many tools write
-- them): removed from the text and turned into highlight spans. The ESC byte is optional, since
-- some feeds lose it and leave a bare "[32;1m".
local M = {}

-- Default palette (the terminal colors of Neovim when set), 0-7 normal, 8-15 bright
local palette = {
  "#000000", "#cd3131", "#0dbc79", "#e5e510", "#2472c8", "#bc3fbc", "#11a8cd", "#e5e5e5",
  "#666666", "#f14c4c", "#23d18b", "#f5f543", "#3b8eea", "#d670d6", "#29b8db", "#ffffff",
}

local function color_of(n)
  return vim.g["terminal_color_" .. n] or palette[n + 1]
end

local function color256(n)
  if n < 16 then
    return color_of(n)
  elseif n < 232 then
    n = n - 16
    local levels = { 0, 95, 135, 175, 215, 255 }
    return string.format("#%02x%02x%02x", levels[math.floor(n / 36) + 1], levels[math.floor(n / 6) % 6 + 1], levels[n % 6 + 1])
  end
  local v = 8 + (n - 232) * 10
  return string.format("#%02x%02x%02x", v, v, v)
end

local function new_state()
  return {}
end
M.new_state = new_state

-- Apply the parameters of one SGR sequence to `state` (fg, bg, bold, italic, underline, reverse)
local function apply(state, params)
  if params == "" then
    params = "0"
  end
  local codes = {}
  for p in (params .. ";"):gmatch("([^;]*);") do
    codes[#codes + 1] = tonumber(p) or 0
  end
  local i = 1
  while i <= #codes do
    local c = codes[i]
    if c == 0 then
      for k in pairs(state) do
        state[k] = nil
      end
    elseif c == 1 then
      state.bold = true
    elseif c == 3 then
      state.italic = true
    elseif c == 4 then
      state.underline = true
    elseif c == 7 then
      state.reverse = true
    elseif c == 22 then
      state.bold = nil
    elseif c == 23 then
      state.italic = nil
    elseif c == 24 then
      state.underline = nil
    elseif c == 27 then
      state.reverse = nil
    elseif c >= 30 and c <= 37 then
      state.fg = color_of(c - 30)
    elseif c == 39 then
      state.fg = nil
    elseif c >= 40 and c <= 47 then
      state.bg = color_of(c - 40)
    elseif c == 49 then
      state.bg = nil
    elseif c >= 90 and c <= 97 then
      state.fg = color_of(c - 90 + 8)
    elseif c >= 100 and c <= 107 then
      state.bg = color_of(c - 100 + 8)
    elseif c == 38 or c == 48 then
      local key = c == 38 and "fg" or "bg"
      if codes[i + 1] == 5 and codes[i + 2] then
        state[key] = color256(codes[i + 2])
        i = i + 2
      elseif codes[i + 1] == 2 and codes[i + 4] then
        state[key] = string.format("#%02x%02x%02x", codes[i + 2] % 256, codes[i + 3] % 256, codes[i + 4] % 256)
        i = i + 4
      end
    end
    i = i + 1
  end
end

local function empty(state)
  return next(state) == nil
end

-- The highlight group of a state, defined on first use
local function group_of(state)
  local name = string.format(
    "WorkhorseAnsi_%s_%s_%s%s%s%s",
    (state.fg or "x"):gsub("#", ""),
    (state.bg or "x"):gsub("#", ""),
    state.bold and "b" or "",
    state.italic and "i" or "",
    state.underline and "u" or "",
    state.reverse and "r" or ""
  )
  if vim.fn.hlexists(name) == 0 then
    vim.api.nvim_set_hl(0, name, {
      fg = state.fg,
      bg = state.bg,
      bold = state.bold,
      italic = state.italic,
      underline = state.underline,
      reverse = state.reverse,
    })
  end
  return name
end

-- Strip the escapes of `text`; returns the clean text and its spans { start, stop, group } (0-based
-- byte columns, stop exclusive). `state` carries the colors across the lines of one batch.
function M.parse(text, state)
  state = state or new_state()
  if not text:find("[", 1, true) then
    return text, {}, state
  end
  local out, spans = {}, {}
  local len = 0
  local pos = 1
  local open_at, open_state
  local function close()
    if open_at and len > open_at then
      spans[#spans + 1] = { open_at, len, open_state }
    end
    open_at = nil
  end
  local function open()
    if not empty(state) then
      open_at = len
      open_state = group_of(state)
    end
  end
  open()
  while pos <= #text do
    -- Next candidate: ESC [ params letter, or the bare form without ESC for "m"
    local s, e, params, final = text:find("\27%[([%d;:?]*)([%a@`])", pos)
    local bs, be, bparams = text:find("%[(%d[%d;]*)m", pos)
    if bs and (not s or bs < s) then
      s, e, params, final = bs, be, bparams, "m"
    end
    if not s then
      local rest = text:sub(pos)
      out[#out + 1] = rest
      len = len + #rest
      break
    end
    local chunk = text:sub(pos, s - 1)
    out[#out + 1] = chunk
    len = len + #chunk
    if final == "m" then
      close()
      apply(state, params)
      open()
    end
    -- Any other CSI sequence (cursor moves, erase) is dropped
    pos = e + 1
  end
  close()
  return table.concat(out), spans, state
end

return M
