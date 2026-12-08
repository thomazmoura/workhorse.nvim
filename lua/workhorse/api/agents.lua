-- Agent pools of the organization and their agents (distributedtask): listing the pools, the
-- agents of one (with the request each one runs and the last one it finished), one agent with
-- its capabilities, enabling or disabling an agent and replacing its user capabilities. Every
-- endpoint is organization-level: pools are shared by the projects (through their queues).
local M = {}

local client = require("workhorse.api.client")
local config = require("workhorse.config")
local builds_api = require("workhorse.api.builds")

local strip_nulls = builds_api.strip_nulls

local VERSION = "api-version=7.1"
local PREVIEW = "api-version=7.1-preview.1"

local READ_HINT = "the PAT needs the Agent Pools scope \"Read\""
local MANAGE_HINT = "the PAT needs the Agent Pools scope \"Read & manage\""

local function on_error(callback, hint)
  return function(err)
    if hint and tostring(err):match("^API Error: 40[13]") then
      err = err .. " (" .. hint .. ")"
    end
    callback(nil, err)
  end
end

local function str(value)
  return type(value) == "string" and value or nil
end

local function values(data)
  local islist = vim.islist or vim.tbl_islist
  return type(data) == "table" and (data.value or (islist(data) and data)) or {}
end

-- { name = value } of a capabilities object (non-string values as text)
local function map_capabilities(caps)
  local result = {}
  for name, value in pairs(type(caps) == "table" and caps or {}) do
    if value ~= vim.NIL then
      result[name] = type(value) == "string" and value or tostring(value)
    end
  end
  return result
end

-- What a job request (assigned or last completed) tells: the pipeline, the run (build number),
-- when it was assigned, when it finished and how
local function map_request(request)
  if type(request) ~= "table" then
    return nil
  end
  strip_nulls(request)
  local definition = type(request.definition) == "table" and request.definition or {}
  local owner = type(request.owner) == "table" and request.owner or {}
  return {
    id = request.requestId,
    definition = str(definition.name),
    run = str(owner.name),
    run_id = type(owner.id) == "number" and owner.id or nil,
    assign_time = str(request.assignTime),
    finish_time = str(request.finishTime),
    result = str(request.result),
  }
end

local function map_agent(a)
  strip_nulls(a)
  local agent = {
    id = a.id,
    name = str(a.name) or ("#" .. tostring(a.id)),
    version = str(a.version) or "",
    online = a.status == "online",
    enabled = a.enabled ~= false,
    status_changed = str(a.statusChangedOn),
    created = str(a.createdOn),
    os = str(a.osDescription),
    running = map_request(a.assignedRequest),
    last = map_request(a.lastCompletedRequest),
  }
  if a.systemCapabilities ~= nil or a.userCapabilities ~= nil then
    agent.system_capabilities = map_capabilities(a.systemCapabilities)
    agent.user_capabilities = map_capabilities(a.userCapabilities)
  end
  return agent
end

M.map_agent = map_agent

local function agents_path(pool_id, agent_id)
  return "/_apis/distributedtask/pools/" .. pool_id .. "/agents" .. (agent_id and ("/" .. agent_id) or "")
end

--- Agent pools of the organization, sorted by name: callback({ { id, name, hosted } }) or
--- callback(nil, err)
function M.list_pools(callback)
  client.get("/_apis/distributedtask/pools?" .. VERSION, {
    silent = true,
    on_success = function(data)
      local pools = {}
      for _, p in ipairs(values(data)) do
        if type(p) == "table" and p.id then
          strip_nulls(p)
          table.insert(pools, { id = p.id, name = str(p.name) or ("#" .. p.id), hosted = p.isHosted == true })
        end
      end
      table.sort(pools, function(a, b)
        return a.name:lower() < b.name:lower()
      end)
      callback(pools)
    end,
    on_error = on_error(callback, READ_HINT),
  })
end

--- Agents of a pool, with the request each one runs (running), the last one it finished (last)
--- and their capabilities: callback({ agent }) or callback(nil, err), agent = { id, name, version,
--- online, enabled, status_changed, running = { definition, run, run_id, assign_time } | nil, last =
--- { definition, run, finish_time, result } | nil, user_capabilities, system_capabilities }
function M.list_agents(pool_id, callback)
  client.get(agents_path(pool_id)
    .. "?includeCapabilities=true&includeAssignedRequest=true&includeLastCompletedRequest=true&" .. VERSION, {
    silent = true,
    on_success = function(data)
      local agents = {}
      for _, a in ipairs(values(data)) do
        if type(a) == "table" and a.id then
          table.insert(agents, map_agent(a))
        end
      end
      callback(agents)
    end,
    on_error = on_error(callback, READ_HINT),
  })
end

--- One agent of a pool, with its capabilities (system_capabilities, user_capabilities: { [name]
--- = value }): callback(agent) or callback(nil, err)
function M.get_agent(pool_id, agent_id, callback)
  client.get(agents_path(pool_id, agent_id)
    .. "?includeCapabilities=true&includeAssignedRequest=true&includeLastCompletedRequest=true&" .. VERSION, {
    silent = true,
    on_success = function(data)
      if type(data) ~= "table" or not data.id then
        return callback(nil, "agent #" .. agent_id .. " not found")
      end
      callback(map_agent(data))
    end,
    on_error = on_error(callback, READ_HINT),
  })
end

--- Enable or disable an agent (it takes no new jobs while disabled): callback(agent) or
--- callback(nil, err)
function M.set_enabled(pool_id, agent_id, enabled, callback)
  -- A plain JSON body (client.patch would send it as a JSON Patch document)
  client.request({
    method = "PATCH",
    path = agents_path(pool_id, agent_id) .. "?" .. VERSION,
    body = { id = agent_id, enabled = enabled },
    silent = true,
    on_success = function(data)
      callback(map_agent(type(data) == "table" and data or { id = agent_id, enabled = enabled }))
    end,
    on_error = on_error(callback, MANAGE_HINT),
  })
end

--- Replace the user capabilities of an agent with `capabilities` ({ [name] = value }; a name left
--- out is removed): callback(agent) or callback(nil, err). The agent of the reply may come without
--- its capabilities
function M.update_user_capabilities(pool_id, agent_id, capabilities, callback)
  local body = vim.empty_dict()
  for name, value in pairs(capabilities) do
    body[name] = value
  end
  local function send(version, retry)
    client.request({
      method = "PUT",
      path = agents_path(pool_id, agent_id) .. "/usercapabilities?" .. version,
      body = body,
      silent = true,
      on_success = function(data)
        callback(map_agent(type(data) == "table" and data or { id = agent_id }))
      end,
      on_error = function(err)
        -- Older servers only serve the route as a preview
        if retry and tostring(err):lower():find("preview", 1, true) then
          return send(PREVIEW, false)
        end
        on_error(callback, MANAGE_HINT)(err)
      end,
    })
  end
  send(VERSION, true)
end

local function org_url()
  return ((config.get().server_url or ""):gsub("/+$", ""))
end

--- Web page of a pool's agents, or of one agent's capabilities
function M.web_url(pool_id, agent_id)
  if not pool_id then
    return org_url() .. "/_settings/agentpools"
  end
  if agent_id then
    return ("%s/_settings/agentpools?agentId=%s&poolId=%s&view=capabilities"):format(org_url(), agent_id, pool_id)
  end
  return ("%s/_settings/agentpools?poolId=%s&view=agents"):format(org_url(), pool_id)
end

return M
