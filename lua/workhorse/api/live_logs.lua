-- Live console lines of running builds.
--
-- The build logs API serves a step's log only once the step has finished (the agent uploads it
-- then). While it runs, the agent posts its output to the timeline record feed instead, and the
-- server pushes it to the web UI over SignalR (classic ASP.NET SignalR, the "builddetailhub" hub
-- at /_signalr/{project}/signalr): WatchBuild(projectId, buildId) joins a run's group, then
-- "logConsoleLines" events carry { buildId, timelineId, timelineRecordId, stepRecordId, lines }.
--
-- Neovim has no WebSocket client, so this uses SignalR's long polling transport: plain HTTP
-- requests through the API client (PAT auth, curl config on stdin). One connection per run is
-- shared by the log views watching its steps; it is dropped when the last one unsubscribes.
local M = {}

local client = require("workhorse.api.client")
local config = require("workhorse.config")
local url_encode = require("workhorse.api.builds").url_encode

local HUB = "builddetailhub"
local CONNECTION_DATA = url_encode(vim.json.encode({ { name = HUB } }))
local PROTOCOL = "1.5"
-- Reconnections in a row before giving up on a run (log views keep polling the logs API)
local MAX_FAILURES = 3
local RETRY_DELAY = 5000

-- Run id -> connection: { run_id, project, token, message_id, groups_token, connected,
--   stopped, invocation, failures, generation, subscribers = { [id] = { step_id, on_lines } }, count }
local connections = {}
local next_subscriber = 0
-- Giving up is reported once per session: the logs API still shows each step once it finishes
local warned = false

local function lower(value)
  return type(value) == "string" and value:lower() or nil
end

-- What the feed did, newest last (`:Workhorse live trace`): requests, responses, the hub
-- messages received and the steps they were for. Connection tokens are left out.
local trace = {}
local TRACE_MAX = 300

local function note(conn, text)
  table.insert(trace, os.date("%H:%M:%S") .. " run " .. conn.run_id .. ": " .. text)
  if #trace > TRACE_MAX then
    table.remove(trace, 1)
  end
end

-- A value as short JSON, for the trace
local function sample(value)
  local ok, text = pcall(vim.json.encode, value)
  text = ok and text or vim.inspect(value)
  return #text > 300 and (text:sub(1, 300) .. "…") or text
end

local function request(conn, action, params, on_success, on_error, opts)
  local query = { "transport=longPolling", "clientProtocol=" .. PROTOCOL, "connectionData=" .. CONNECTION_DATA }
  if conn.token then
    table.insert(query, "connectionToken=" .. url_encode(conn.token))
  end
  for name, value in pairs(params or {}) do
    table.insert(query, name .. "=" .. url_encode(tostring(value)))
  end
  opts = opts or {}
  note(conn, "→ " .. (opts.method or "GET") .. " " .. action
    .. (params and params.messageId and (" messageId=" .. params.messageId) or "")
    .. (params and params.groupsToken and " (groups token)" or ""))
  client.request({
    path = "/_signalr/" .. url_encode(conn.project) .. "/signalr/" .. action .. "?" .. table.concat(query, "&"),
    method = opts.method or "GET",
    raw_body = opts.body,
    content_type = opts.content_type,
    silent = true,
    on_success = function(data, response)
      -- Negotiate's reply holds the connection token
      note(conn, "← " .. action .. " " .. (response and response.status or "?") .. " "
        .. (action == "negotiate" and "(connection token " .. (type(data) == "table" and data.ConnectionToken
          and "received" or "missing") .. ")" or sample(data)))
      if on_success then
        on_success(data, response)
      end
    end,
    on_error = function(err, response)
      note(conn, "← " .. action .. " failed: " .. tostring(err))
      -- Why the server refused: Azure DevOps names it in X-TFS-ServiceError (URL-encoded) and
      -- the auth challenges it accepts in WWW-Authenticate
      for _, header in ipairs(type(response) == "table" and response.headers or {}) do
        local name, value = header:match("^([^:]+):%s*(.*)$")
        local key = name and name:lower() or ""
        if key == "x-tfs-serviceerror" or key == "www-authenticate" or key:match("^x%-vss%-") then
          note(conn, "   " .. name .. ": " .. value:gsub("%%(%x%x)", function(hex)
            return string.char(tonumber(hex, 16))
          end))
        end
      end
      if type(response) == "table" and type(response.body) == "string" and response.body ~= "" then
        note(conn, "   body: " .. response.body:gsub("%s+", " "):sub(1, 300))
      end
      if on_error then
        on_error(err)
      end
    end,
  })
end

local connect

-- Drop the connection and, unless it was stopped, connect again after a while. `generation` is
-- the attempt the failure belongs to: requests of an earlier one (a start and a poll failing
-- together) reconnect only once
local function fail(conn, generation, err)
  if conn.stopped or generation ~= conn.generation then
    return
  end
  conn.generation = conn.generation + 1
  conn.failures = conn.failures + 1
  conn.token, conn.message_id, conn.groups_token, conn.connected = nil, nil, nil, false
  note(conn, "failure " .. conn.failures .. ": " .. tostring(err))
  if conn.failures > MAX_FAILURES then
    note(conn, "giving up")
    conn.stopped = true
    connections[conn.run_id] = nil
    if not warned then
      warned = true
      vim.notify("Workhorse: Live log lines unavailable (" .. (err or "unknown error")
        .. "); logs show once each step finishes", vim.log.levels.WARN)
    end
    return
  end
  vim.defer_fn(function()
    if not conn.stopped then
      connect(conn)
    end
  end, RETRY_DELAY)
end

local function dispatch(conn, payload)
  if type(payload) ~= "table" or type(payload.lines) ~= "table" then
    return
  end
  local step, record = lower(payload.stepRecordId), lower(payload.timelineRecordId)
  local lines = {}
  for _, line in ipairs(payload.lines) do
    if type(line) == "string" then
      table.insert(lines, line)
    end
  end
  local matched = false
  for _, sub in pairs(conn.subscribers) do
    if sub.step_id == step or (not step and sub.step_id == record) then
      matched = true
      sub.on_lines(lines)
    end
  end
  if not matched then
    local watching = {}
    for _, sub in pairs(conn.subscribers) do
      table.insert(watching, sub.step_id)
    end
    note(conn, ("%d lines for step %s (record %s) dropped: watching %s"):format(#lines, tostring(step),
      tostring(record), table.concat(watching, ", ")))
  end
end

-- Handle a connect/poll response: cursor, groups token, hub messages
local function receive(conn, data)
  if type(data) ~= "table" then
    return
  end
  if type(data.C) == "string" then
    conn.message_id = data.C
  end
  -- The groups the connection joined (the run's): sent back on every poll, or they are lost
  if type(data.G) == "string" then
    conn.groups_token = data.G
  end
  for _, message in ipairs(type(data.M) == "table" and data.M or {}) do
    note(conn, "message " .. (type(message) == "table" and tostring(message.H) .. "." .. tostring(message.M) .. " "
      .. sample(message.A) or sample(message)))
    if type(message) == "table" and lower(message.M) == "logconsolelines" and type(message.A) == "table" then
      for _, payload in ipairs(message.A) do
        dispatch(conn, payload)
      end
    end
  end
  return data.T == 1 or data.D == 1
end

local function invoke(conn, method, args, callback)
  conn.invocation = conn.invocation + 1
  note(conn, "invoke " .. method .. " " .. sample(args))
  local data = vim.json.encode({ H = HUB, M = method, A = args, I = conn.invocation })
  request(conn, "send", nil, function(response)
    callback(not (type(response) == "table" and response.E), type(response) == "table" and response.E or nil)
  end, function(err)
    callback(false, err)
  end, { method = "POST", body = "data=" .. url_encode(data),
    content_type = "application/x-www-form-urlencoded; charset=UTF-8" })
end

local function poll(conn, generation)
  if conn.stopped or generation ~= conn.generation then
    return
  end
  local params = { messageId = conn.message_id, groupsToken = conn.groups_token }
  request(conn, conn.connected and "poll" or "connect", params, function(data)
    if conn.stopped or generation ~= conn.generation then
      return
    end
    -- T: the server asks for a new connection; D: it dropped this one
    if receive(conn, data) then
      return fail(conn, generation, "disconnected by the server")
    end
    conn.failures = 0
    if not conn.connected then
      conn.connected = true
      request(conn, "start", nil, function()
        invoke(conn, "WatchBuild", { conn.project, conn.run_id }, function(ok, err)
          if not ok then
            fail(conn, generation, "WatchBuild: " .. (err or "failed"))
          end
        end)
      end, function(err)
        fail(conn, generation, "start: " .. (err or "failed"))
      end)
    end
    poll(conn, generation)
  end, function(err)
    fail(conn, generation, err)
  end)
end

function connect(conn)
  local generation = conn.generation
  request(conn, "negotiate", nil, function(data)
    if conn.stopped or generation ~= conn.generation then
      return
    end
    if type(data) ~= "table" or type(data.ConnectionToken) ~= "string" then
      return fail(conn, generation, "negotiate: no connection token")
    end
    conn.token = data.ConnectionToken
    poll(conn, generation)
  end, function(err)
    fail(conn, generation, "negotiate: " .. (err or "failed"))
  end)
end

local function stop(conn)
  note(conn, "stopped (no more subscribers)")
  conn.stopped = true
  connections[conn.run_id] = nil
  -- The poll in flight comes back on its own (and is ignored); abort frees the connection now
  if conn.token then
    request(conn, "abort", nil, nil, nil, { method = "POST", body = "" })
  end
end

--- Receive the console lines of step record `step_id` of `run` as they are written:
--- on_lines({ line }) on the main loop. Lines written before subscribing are not replayed.
--- Returns the function that unsubscribes.
function M.subscribe(run, step_id, on_lines)
  local conn = connections[run.id]
  if not conn then
    conn = {
      run_id = run.id,
      -- The project's id when the run carries it (the web UI's), its name otherwise
      project = run.project_id or config.get().project,
      invocation = 0,
      failures = 0,
      generation = 0,
      connected = false,
      subscribers = {},
      count = 0,
    }
    connections[run.id] = conn
  end
  next_subscriber = next_subscriber + 1
  local id = next_subscriber
  conn.subscribers[id] = { step_id = lower(step_id), on_lines = on_lines }
  conn.count = conn.count + 1
  note(conn, "subscribe step " .. tostring(lower(step_id)) .. " (project " .. conn.project .. ")")
  if conn.count == 1 then
    connect(conn)
  end
  return function()
    if conn.subscribers[id] then
      conn.subscribers[id] = nil
      conn.count = conn.count - 1
      note(conn, "unsubscribe step " .. tostring(lower(step_id)))
      if conn.count == 0 and not conn.stopped then
        stop(conn)
      end
    end
  end
end

--- Show the trace in a scratch buffer
function M.show_trace()
  local lines = { "Workhorse live log feed (newest last)", "" }
  if #trace == 0 then
    table.insert(lines, "Nothing yet: no log view of a running step has subscribed since Neovim started")
    -- Lazy: workhorse.builds requires this module
    table.insert(lines, "(live watching mode: " .. require("workhorse.builds").live_mode()
      .. "; only \"streaming\" subscribes)")
  end
  for _, line in ipairs(trace) do
    table.insert(lines, (line:gsub("\n", " ")))
  end
  vim.cmd("botright new")
  local bufnr = vim.api.nvim_get_current_buf()
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  vim.api.nvim_win_set_cursor(0, { #lines, 0 })
end

return M
