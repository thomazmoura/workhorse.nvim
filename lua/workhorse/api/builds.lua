local M = {}

local client = require("workhorse.api.client")
local config = require("workhorse.config")

local function project_path(rest)
  return "/" .. config.get().project .. "/_apis/build/" .. rest
end

-- vim.json.decode turns JSON null into vim.NIL, which is truthy and ~= nil.
-- Timeline records use null heavily (parentId of stages, log of pending steps),
-- so drop those keys to make plain nil checks work.
function M.strip_nulls(tbl)
  for k, v in pairs(tbl) do
    if v == vim.NIL then
      tbl[k] = nil
    end
  end
  return tbl
end
local strip_nulls = M.strip_nulls

-- Queue-time variables of a run: the Build API returns them as a JSON string
local function decode_variables(parameters)
  if type(parameters) ~= "string" or parameters == "" then
    return {}
  end
  local ok, decoded = pcall(vim.json.decode, parameters)
  return ok and type(decoded) == "table" and strip_nulls(decoded) or {}
end

-- Errors and warnings found validating the run before it started (a broken YAML file, an
-- unknown template expression...): such a run fails with no stages, and the web UI shows them
-- in its Errors section. { { type = "error"|"warning", message } }
local function validation_issues(results)
  local issues = {}
  for _, v in ipairs(type(results) == "table" and results or {}) do
    if type(v) == "table" and (v.result == "error" or v.result == "warning")
      and type(v.message) == "string" and v.message ~= "" then
      table.insert(issues, { type = v.result, message = v.message })
    end
  end
  return issues
end

-- Login of an identity: its uniqueName without the domain ("ana.souza@contoso.com" or
-- "CONTOSO\ana.souza" -> "ana.souza"), else its display name (also for service identities,
-- whose uniqueName ends in a GUID: "Build\<guid>")
local function login_of(identity)
  if type(identity) ~= "table" then
    return nil
  end
  local unique = type(identity.uniqueName) == "string" and identity.uniqueName or ""
  local login = unique:match("^[^\\]*\\(.+)$") or unique:match("^([^@]+)@") or unique
  if login ~= "" and not login:match("^%x+%-%x+%-%x+%-%x+%-%x+$") then
    return login
  end
  return identity.displayName
end
M.login_of = login_of

local function map_run(b)
  strip_nulls(b)
  local trigger = b.triggerInfo or {}
  local repo = type(b.repository) == "table" and b.repository or {}
  return {
    id = b.id,
    build_number = b.buildNumber,
    -- The project's id (the live log feed is addressed by it)
    project_id = type(b.project) == "table" and type(b.project.id) == "string" and b.project.id or nil,
    definition_id = b.definition and b.definition.id,
    definition_name = b.definition and b.definition.name,
    definition_path = b.definition and type(b.definition.path) == "string" and b.definition.path or nil,
    -- The Azure Repos Git repository the run built (nil for other sources)
    repository_id = repo.type == "TfsGit" and type(repo.id) == "string" and repo.id or nil,
    status = b.status,
    result = b.result,
    source_branch = b.sourceBranch,
    source_version = b.sourceVersion,
    reason = b.reason,
    -- Who the run was requested for: their login (requested_for_name: their display name)
    requested_for = login_of(b.requestedFor),
    requested_for_name = b.requestedFor and b.requestedFor.displayName,
    message = trigger["ci.message"],
    queue_time = b.queueTime,
    start_time = b.startTime,
    finish_time = b.finishTime,
    url = b._links and b._links.web and b._links.web.href,
    -- Values the run was queued with (to queue it again): YAML runtime parameters and variables
    template_parameters = type(b.templateParameters) == "table" and strip_nulls(b.templateParameters) or {},
    variables = decode_variables(b.parameters),
    issues = validation_issues(b.validationResults),
  }
end

M.map_run = map_run

-- Commit titles ---------------------------------------------------------------

-- First line of the message of each commit, by commit id ("" when it could not be fetched).
-- Commits never change, so the session keeps them.
local commit_titles = {}
-- Callbacks waiting for the commits being fetched, by commit id: { [callback] = true }
local commit_waiters = {}

local function first_line(text)
  return vim.trim((type(text) == "string" and text or ""):match("^[^\r\n]*"))
end

-- Title (first line of the message) of the commit a run built, nil while unknown: the CI
-- trigger's message, else the commit fetched by fetch_commit_titles
function M.commit_title(run)
  local title = run.message and first_line(run.message) or ""
  if title == "" and run.source_version then
    title = commit_titles[run.source_version] or ""
  end
  return title ~= "" and title or nil
end

-- Fetch the commit titles `runs` miss, one request per Azure Repos Git repository;
-- callback() once some arrived (never when there was nothing to fetch)
function M.fetch_commit_titles(runs, callback)
  local by_repo = {}
  for _, run in ipairs(runs or {}) do
    local sha = run.source_version
    if sha and run.repository_id and commit_titles[sha] == nil and not M.commit_title(run) then
      if commit_waiters[sha] then
        commit_waiters[sha][callback] = true
      else
        commit_waiters[sha] = { [callback] = true }
        by_repo[run.repository_id] = by_repo[run.repository_id] or {}
        table.insert(by_repo[run.repository_id], sha)
      end
    end
  end
  for repo, ids in pairs(by_repo) do
    local function settle(titles)
      local callbacks = {}
      for _, sha in ipairs(ids) do
        -- A commit the server did not return is not asked for again
        commit_titles[sha] = titles[sha] or ""
        for cb in pairs(commit_waiters[sha] or {}) do
          callbacks[cb] = true
        end
        commit_waiters[sha] = nil
      end
      for cb in pairs(callbacks) do
        cb()
      end
    end
    client.post("/" .. config.get().project .. "/_apis/git/repositories/" .. repo .. "/commitsbatch?api-version=7.1",
      { ids = ids, ["$top"] = #ids }, {
        silent = true,
        on_success = function(data)
          local titles = {}
          for _, c in ipairs(data and type(data.value) == "table" and data.value or {}) do
            if type(c) == "table" and type(c.commitId) == "string" then
              titles[c.commitId] = first_line(c.comment)
            end
          end
          settle(titles)
        end,
        on_error = function()
          settle({})
        end,
      })
  end
end

-- List build (pipeline) definitions of the project
function M.list_definitions(callback)
  client.get(project_path("definitions?queryOrder=definitionNameAscending&api-version=7.1"), {
    on_success = function(data)
      local defs = {}
      for _, d in ipairs(data and data.value or {}) do
        table.insert(defs, { id = d.id, name = d.name, path = d.path or "\\" })
      end
      callback(defs)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Build definitions of the project with their Azure Repos Git repository:
-- callback({ { id, name, path, repository_id, classic } }) (repository_id nil for other sources;
-- classic: a designer pipeline, its process not a YAML file)
function M.list_definitions_full(callback)
  client.get(project_path("definitions?includeAllProperties=true&queryOrder=definitionNameAscending&api-version=7.1"), {
    on_success = function(data)
      local defs = {}
      for _, d in ipairs(data and data.value or {}) do
        local repo = type(d.repository) == "table" and d.repository or {}
        table.insert(defs, {
          id = d.id,
          name = d.name,
          path = type(d.path) == "string" and d.path or "\\",
          repository_id = repo.type == "TfsGit" and type(repo.id) == "string" and repo.id or nil,
          classic = type(d.process) == "table" and d.process.type == 1 or nil,
        })
      end
      callback(defs)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Runs of every pipeline of the project, newest first: `top` of them queued before `max_time`
-- (ISO date, nil for the newest). opts.silent suppresses error notifications
function M.recent_builds(max_time, top, callback, opts)
  local path = project_path("builds?queryOrder=queueTimeDescending&$top=" .. top
    .. (max_time and ("&maxTime=" .. M.url_encode(max_time)) or "") .. "&api-version=7.1")
  client.get(path, {
    silent = opts and opts.silent,
    on_success = function(data)
      local runs = {}
      for _, b in ipairs(data and data.value or {}) do
        table.insert(runs, map_run(b))
      end
      callback(runs)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- List the most recent runs of a definition: opts.top of them (default builds.top); opts.silent
-- suppresses error notifications
function M.list_runs(definition_id, callback, opts)
  opts = opts or {}
  local top = opts.top or config.get().builds.top
  local path = project_path(
    "builds?definitions=" .. definition_id .. "&$top=" .. top .. "&queryOrder=queueTimeDescending&api-version=7.1"
  )
  client.get(path, {
    silent = opts.silent,
    on_success = function(data)
      local runs = {}
      for _, b in ipairs(data and data.value or {}) do
        table.insert(runs, map_run(b))
      end
      callback(runs)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Latest run of each of `definition_ids`, in one request: callback({ [definition_id] = run })
-- (definitions without runs are absent). opts.silent suppresses error notifications
function M.latest_runs(definition_ids, callback, opts)
  local path = project_path(
    "builds?definitions=" .. table.concat(definition_ids, ",")
      .. "&maxBuildsPerDefinition=1&queryOrder=queueTimeDescending&api-version=7.1"
  )
  client.get(path, {
    silent = opts and opts.silent,
    on_success = function(data)
      local latest = {}
      for _, b in ipairs(data and data.value or {}) do
        local run = map_run(b)
        -- Keep the newest should the server return more than one per definition
        if run.definition_id and not latest[run.definition_id] then
          latest[run.definition_id] = run
        end
      end
      callback(latest)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Get a single run. opts.silent suppresses error notifications (used while polling)
function M.get_build(build_id, callback, opts)
  client.get(project_path("builds/" .. build_id .. "?api-version=7.1"), {
    silent = opts and opts.silent,
    on_success = function(data)
      callback(map_run(data))
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Get a definition with what queuing a run needs: its repository (id, type,
-- default branch), YAML file (nil for classic pipelines) and the variables that
-- can be set at queue time (allowOverride), as { name, value, secret }
function M.get_definition(definition_id, callback)
  client.get(project_path("definitions/" .. definition_id .. "?api-version=7.1"), {
    on_success = function(data)
      data = strip_nulls(data or {})
      local repo = data.repository or {}
      local process = data.process or {}
      local variables = {}
      for name, v in pairs(type(data.variables) == "table" and data.variables or {}) do
        strip_nulls(v)
        if v.allowOverride then
          table.insert(variables, { name = name, value = v.value or "", secret = v.isSecret == true })
        end
      end
      table.sort(variables, function(a, b)
        return a.name:lower() < b.name:lower()
      end)
      callback({
        id = data.id,
        name = data.name,
        repository = { id = repo.id, type = repo.type, name = repo.name, default_branch = repo.defaultBranch },
        yaml_file = process.yamlFilename ~= vim.NIL and process.yamlFilename or nil,
        variables = variables,
      })
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Percent-encode a query string value (slashes kept, as in file paths)
function M.url_encode(text)
  return (text:gsub("[^%w%-%._~/]", function(c)
    return string.format("%%%02X", c:byte())
  end))
end
local url_encode = M.url_encode

-- Content of a file of an Azure Repos Git repository at a branch
function M.get_file(repository_id, path, branch, callback)
  local url = "/" .. config.get().project .. "/_apis/git/repositories/" .. repository_id .. "/items?path="
    .. url_encode("/" .. path:gsub("^/", ""))
    .. "&versionDescriptor.version=" .. url_encode((branch:gsub("^refs/heads/", "")))
    .. "&versionDescriptor.versionType=branch&includeContent=true&api-version=7.1"
  client.get(url, {
    silent = true,
    on_success = function(data)
      callback(data and data.content or "")
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Branch names (without refs/heads/) of an Azure Repos Git repository
function M.list_branches(repository_id, callback)
  client.get("/" .. config.get().project .. "/_apis/git/repositories/" .. repository_id
    .. "/refs?filter=heads/&api-version=7.1", {
    silent = true,
    on_success = function(data)
      local branches = {}
      for _, ref in ipairs(data and data.value or {}) do
        table.insert(branches, (ref.name:gsub("^refs/heads/", "")))
      end
      callback(branches)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

local function sort_ci(list)
  table.sort(list, function(a, b)
    return a:lower() < b:lower()
  end)
  return list
end

-- Git repositories of the project: callback({ { id, name, default_branch } }) sorted by name,
-- disabled ones left out
function M.list_repositories(callback)
  client.get("/" .. config.get().project .. "/_apis/git/repositories?api-version=7.1", {
    silent = true,
    on_success = function(data)
      local repos = {}
      for _, r in ipairs(data and data.value or {}) do
        strip_nulls(r)
        if not r.isDisabled then
          table.insert(repos, { id = r.id, name = r.name, default_branch = r.defaultBranch })
        end
      end
      table.sort(repos, function(a, b)
        return a.name:lower() < b.name:lower()
      end)
      callback(repos)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Paths (without the leading slash) of the YAML files of an Azure Repos Git repository at a
-- branch, sorted
function M.list_yaml_files(repository_id, branch, callback)
  client.get("/" .. config.get().project .. "/_apis/git/repositories/" .. repository_id
    .. "/items?scopePath=/&recursionLevel=Full"
    .. "&versionDescriptor.version=" .. url_encode((branch:gsub("^refs/heads/", "")))
    .. "&versionDescriptor.versionType=branch&api-version=7.1", {
    silent = true,
    on_success = function(data)
      local files = {}
      for _, item in ipairs(data and data.value or {}) do
        local path = type(item.path) == "string" and item.path or ""
        if item.isFolder ~= true and path:lower():match("%.ya?ml$") then
          table.insert(files, (path:gsub("^/", "")))
        end
      end
      callback(sort_ci(files))
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Agent queues of the project: callback({ { id, name } }) sorted by name
function M.list_queues(callback)
  client.get("/" .. config.get().project .. "/_apis/distributedtask/queues?api-version=7.1-preview.1", {
    silent = true,
    on_success = function(data)
      local queues = {}
      for _, q in ipairs(data and data.value or {}) do
        table.insert(queues, { id = q.id, name = q.name })
      end
      table.sort(queues, function(a, b)
        return a.name:lower() < b.name:lower()
      end)
      callback(queues)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Create a YAML pipeline (build definition). opts: { name, folder = "\\...", repository =
-- { id, name }, branch = "refs/heads/...", yaml_file, queue_id (optional) };
-- callback({ id, name }) or callback(nil, err)
function M.create_definition(opts, callback)
  local body = {
    name = opts.name,
    path = opts.folder,
    type = "build",
    quality = "definition",
    repository = {
      id = opts.repository.id,
      name = opts.repository.name,
      type = "TfsGit",
      defaultBranch = opts.branch,
    },
    -- 2 = YAML process
    process = { type = 2, yamlFilename = opts.yaml_file },
    -- Without a trigger in the definition the YAML's `trigger:` is ignored; settingsSourceType
    -- 2 makes it follow the YAML file
    triggers = {
      {
        triggerType = "continuousIntegration",
        settingsSourceType = 2,
        branchFilters = {},
        pathFilters = {},
        batchChanges = false,
        maxConcurrentBuildsPerBranch = 1,
      },
    },
  }
  if opts.queue_id then
    body.queue = { id = opts.queue_id }
  end
  client.post(project_path("definitions?api-version=7.1"), body, {
    on_success = function(data)
      callback(data and { id = data.id, name = data.name, path = data.path })
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- A definition with everything its Settings and Variables tabs edit: callback({ id, name, path,
-- revision, repository = { id, name, type, default_branch }, yaml_file (nil for classic
-- pipelines), queue = { id, name } or nil, queue_status ("enabled", "paused" or "disabled"),
-- variables = { [name] = { value, secret, settable } } })
-- or callback(nil, err). A secret's value is never sent by the server (nil)
function M.get_definition_full(definition_id, callback)
  client.get(project_path("definitions/" .. definition_id .. "?api-version=7.1"), {
    silent = true,
    on_success = function(data)
      data = strip_nulls(type(data) == "table" and data or {})
      local repo = type(data.repository) == "table" and strip_nulls(data.repository) or {}
      local process = type(data.process) == "table" and strip_nulls(data.process) or {}
      local queue = type(data.queue) == "table" and strip_nulls(data.queue) or nil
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
      callback({
        id = data.id,
        name = data.name,
        path = type(data.path) == "string" and data.path or "\\",
        revision = data.revision,
        repository = { id = repo.id, name = repo.name, type = repo.type, default_branch = repo.defaultBranch },
        yaml_file = process.type == 2 and type(process.yamlFilename) == "string" and process.yamlFilename or nil,
        queue = queue and queue.id and { id = queue.id, name = queue.name } or nil,
        -- Older API versions send the enum's number
        queue_status = type(data.queueStatus) == "string" and data.queueStatus
          or ({ [0] = "enabled", [1] = "paused", [2] = "disabled" })[data.queueStatus] or "enabled",
        variables = variables,
      })
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Change a definition. `changes`: { name, path = "\\..." } (rename and/or move), or a function
-- changing the definition as the server sent it (its JSON fields, e.g. data.variables) in place;
-- callback({ id, name, path }) or callback(nil, err). Definitions have no PATCH: the whole
-- definition is read and put back (with its revision) with only those fields changed. It is kept
-- as decoded, without strip_nulls, so the nulls, empty objects and arrays go back as they came
function M.update_definition(definition_id, changes, callback)
  local path = project_path("definitions/" .. definition_id .. "?api-version=7.1")
  client.get(path, {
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
      client.request({
        path = path,
        method = "PUT",
        body = data,
        silent = true,
        on_success = function(updated)
          callback(updated and { id = updated.id, name = updated.name, path = updated.path })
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

-- Delete a definition (and its runs); callback(true) or callback(nil, err)
function M.delete_definition(definition_id, callback)
  client.request({
    path = project_path("definitions/" .. definition_id .. "?api-version=7.1"),
    method = "DELETE",
    silent = true,
    on_success = function()
      callback(true)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Deployment environments of the project with the tags of their resources (VMs):
-- callback({ { name, tags = { "WEB", ... }, resources = { { name, tags } } } }) sorted by name
-- (resources too), environments sharing a name merged
function M.list_environments(callback)
  local base = "/" .. config.get().project .. "/_apis/distributedtask/environments"
  client.get(base .. "?$top=1000&api-version=7.1-preview.1", {
    silent = true,
    on_success = function(data)
      local envs = data and data.value or {}
      local by_name, resources_of, pending = {}, {}, #envs
      local function done()
        local result = {}
        for name, tags in pairs(by_name) do
          local resources = resources_of[name]
          table.sort(resources, function(a, b)
            return a.name:lower() < b.name:lower()
          end)
          table.insert(result, { name = name, tags = sort_ci(vim.tbl_keys(tags)), resources = resources })
        end
        table.sort(result, function(a, b)
          return a.name:lower() < b.name:lower()
        end)
        callback(result)
      end
      if pending == 0 then
        return done()
      end
      for _, env in ipairs(envs) do
        by_name[env.name] = by_name[env.name] or {}
        resources_of[env.name] = resources_of[env.name] or {}
        -- One request per environment: the list does not include the resources
        client.get(base .. "/" .. env.id .. "?expands=resourceReferences&api-version=7.1-preview.1", {
          silent = true,
          on_success = function(detail)
            for _, resource in ipairs(detail and detail.resources or {}) do
              local tags = type(resource.tags) == "table" and resource.tags or {}
              for _, tag in ipairs(tags) do
                by_name[env.name][tag] = true
              end
              if type(resource.name) == "string" then
                table.insert(resources_of[env.name], { name = resource.name, tags = tags })
              end
            end
            pending = pending - 1
            if pending == 0 then
              done()
            end
          end,
          on_error = function()
            pending = pending - 1
            if pending == 0 then
              done()
            end
          end,
        })
      end
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Queue a run of a definition. opts: { branch = "refs/heads/...", variables = { name = value },
-- parameters = { name = value } } (parameters are the YAML runtime parameters)
function M.queue_build(definition_id, opts, callback)
  local body = { definition = { id = definition_id }, sourceBranch = opts.branch }
  if opts.variables and next(opts.variables) then
    -- The Build API takes queue-time variables as a JSON string
    body.parameters = vim.json.encode(opts.variables)
  end
  if opts.parameters and next(opts.parameters) then
    body.templateParameters = opts.parameters
  end
  client.post(project_path("builds?api-version=7.1"), body, {
    on_success = function(data)
      callback(data and map_run(data))
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Request cancellation of a running build; the run moves to "cancelling", then completes as canceled
function M.cancel_build(build_id, callback)
  client.request({
    path = project_path("builds/" .. build_id .. "?api-version=7.1"),
    method = "PATCH",
    body = { status = "cancelling" },
    on_success = function(data)
      callback(data and map_run(data))
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Rerun the failed jobs of a completed run, as a new attempt of the same run (like
-- "Rerun failed jobs" on the web); callback(run) with the run back in progress
function M.retry_build(build_id, callback)
  client.request({
    path = project_path("builds/" .. build_id .. "?retry=true&api-version=7.1"),
    method = "PATCH",
    -- vim.json.encode({}) gives "[]"; the API wants an (empty) object
    raw_body = "{}",
    on_success = function(data)
      callback(data and map_run(data))
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Rerun one stage of a run with all its jobs, as a new attempt of the same run (like "Rerun
-- stage" on the web). The run keeps its sources and the artifacts of its other stages, so
-- rerunning the deploy stage of an older run redeploys that version. `stage_ref` is the stage's
-- identifier (the timeline record's `identifier`, not its display name); callback(true)
function M.rerun_stage(build_id, stage_ref, callback)
  client.request({
    path = project_path("builds/" .. build_id .. "/stages/" .. stage_ref .. "?api-version=7.1"),
    method = "PATCH",
    -- Without forceRetryAllJobs a stage that succeeded has nothing to retry
    body = { state = "retry", forceRetryAllJobs = true },
    silent = true,
    on_success = function()
      callback(true)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Get the timeline (stages, phases, jobs, tasks) of a run as a flat record list
function M.get_timeline(build_id, callback, opts)
  client.get(project_path("builds/" .. build_id .. "/timeline?api-version=7.1"), {
    silent = opts and opts.silent,
    on_success = function(data)
      local records = data and data.records
      if type(records) ~= "table" then
        records = {}
      end
      for _, r in ipairs(records) do
        strip_nulls(r)
      end
      callback(records)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Get log lines of a run.
-- opts.start_line is 1-based and inclusive (nil = from the beginning); opts.silent as in get_build
function M.get_log(build_id, log_id, callback, opts)
  opts = opts or {}
  local path = "builds/" .. build_id .. "/logs/" .. log_id .. "?api-version=7.1"
  if opts.start_line then
    path = path .. "&startLine=" .. opts.start_line
  end
  client.get(project_path(path), {
    silent = opts.silent,
    on_success = function(data)
      callback(data and data.value or {})
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Timeline helpers ---------------------------------------------------------

local function by_order(a, b)
  return (a.order or math.huge) < (b.order or math.huge)
end

-- Direct children of a record, optionally filtered by type, sorted by order
function M.children(records, parent_id, record_type)
  local result = {}
  for _, r in ipairs(records) do
    if r.parentId == parent_id and (not record_type or r.type == record_type) then
      table.insert(result, r)
    end
  end
  table.sort(result, by_order)
  return result
end

-- Top-level stages. Classic (non-YAML) pipelines have no Stage records, so
-- their top-level phases stand in for stages.
function M.stages(records)
  local stages = M.children(records, nil, "Stage")
  if #stages == 0 then
    stages = M.children(records, nil, "Phase")
  end
  return stages
end

-- Issues to show above the run tree: the run's validation errors and, when the run has no
-- stages to show them under, the issues of its timeline records. Errors first, duplicates dropped.
function M.run_issues(run, records)
  local list, seen = {}, {}
  local function add(issue_type, message)
    if (issue_type == "error" or issue_type == "warning") and type(message) == "string"
      and message ~= "" and not seen[message] then
      seen[message] = true
      table.insert(list, { type = issue_type, message = message })
    end
  end
  for _, issue in ipairs(run.issues or {}) do
    add(issue.type, issue.message)
  end
  if #M.stages(records) == 0 then
    for _, record in ipairs(records) do
      for _, issue in ipairs(type(record.issues) == "table" and record.issues or {}) do
        if type(issue) == "table" then
          add(issue.type, issue.message)
        end
      end
    end
  end
  -- Errors first, each kind in its original order (table.sort is not stable)
  local sorted = vim.tbl_filter(function(i) return i.type == "error" end, list)
  return vim.list_extend(sorted, vim.tbl_filter(function(i) return i.type ~= "error" end, list))
end

-- Whether a stage can be rerun on its own: a finished YAML stage (classic pipelines only have
-- phases, which cannot)
function M.can_rerun_stage(stage)
  return stage.type == "Stage" and stage.identifier ~= nil and stage.state == "completed"
end

-- Stages of a run that can be rerun, in pipeline order
function M.rerunnable_stages(records)
  return vim.tbl_filter(M.can_rerun_stage, M.stages(records))
end

-- Jobs of a stage, flattening the Phase level in between. A phase that never
-- produced jobs (e.g. skipped) is listed itself so the stage is not empty.
function M.jobs_of_stage(records, stage)
  local jobs = {}
  local phases = stage.type == "Phase" and { stage } or M.children(records, stage.id, "Phase")
  for _, phase in ipairs(phases) do
    local phase_jobs = M.children(records, phase.id, "Job")
    if #phase_jobs == 0 then
      table.insert(jobs, phase)
    else
      vim.list_extend(jobs, phase_jobs)
    end
  end
  return jobs
end

-- Steps (tasks) of a job
function M.steps_of_job(records, job)
  return M.children(records, job.id, "Task")
end

-- Machine (agent) a job ran on: its workerName, else the first one of its steps; nil when it never
-- got an agent (skipped, waiting, or a phase standing in for its jobs)
function M.machine_of(records, job)
  if job.workerName and job.workerName ~= "" then
    return job.workerName
  end
  for _, step in ipairs(M.steps_of_job(records, job)) do
    if step.workerName and step.workerName ~= "" then
      return step.workerName
    end
  end
end

-- Machines of the jobs in progress, each once, in timeline order (empty when nothing runs)
function M.running_machines(records)
  local machines, seen = {}, {}
  for _, r in ipairs(records) do
    if r.type == "Job" and r.state == "inProgress" then
      local m = M.machine_of(records, r)
      if m and not seen[m] then
        seen[m] = true
        table.insert(machines, m)
      end
    end
  end
  return machines
end

-- Machines of every job that got an agent, each once, stage by stage in pipeline order (a build
-- stage's machine, then a SQL deploy's, then each app deploy's)
function M.all_machines(records)
  local jobs = {}
  for _, stage in ipairs(M.stages(records)) do
    vim.list_extend(jobs, M.jobs_of_stage(records, stage))
  end
  if #jobs == 0 then
    jobs = vim.tbl_filter(function(r)
      return r.type == "Job"
    end, records)
  end
  local machines, seen = {}, {}
  for _, job in ipairs(jobs) do
    local m = M.machine_of(records, job)
    if m and not seen[m] then
      seen[m] = true
      table.insert(machines, m)
    end
  end
  return machines
end

--- Machines shown with a run: those of its running jobs while it runs, every one it ran on (in
--- stage order) once it has completed
function M.run_machines(run, records)
  if M.is_completed(run.status) then
    return M.all_machines(records)
  end
  return M.running_machines(records)
end

-- The machine of a run when every job that got an agent ran on the same one, else nil
function M.run_machine(records)
  local machine
  for _, r in ipairs(records) do
    if r.type == "Job" then
      local m = M.machine_of(records, r)
      if m then
        if machine and machine ~= m then
          return nil
        end
        machine = m
      end
    end
  end
  return machine
end

-- Find a record by id
function M.find(records, id)
  for _, r in ipairs(records) do
    if r.id == id then
      return r
    end
  end
end

-- Top-level ancestor of a record (its stage, or top-level phase in classic pipelines)
function M.stage_of(records, record)
  local current = record
  while current and current.parentId do
    local parent = M.find(records, current.parentId)
    if not parent then
      break
    end
    current = parent
  end
  return current
end

-- Pipeline permissions -------------------------------------------------------

-- Checkpoints of a run waiting for a pipeline permission: before a stage starts, its Checkpoint
-- record's Checkpoint.Authorization child stays in progress until the pipeline is permitted to
-- use the protected resources the stage needs (agent queue, service connection, environment...).
-- Returns { { checkpoint = record, stage = record } }
function M.awaiting_permission(records)
  local result = {}
  for _, r in ipairs(records or {}) do
    if r.type == "Checkpoint.Authorization" and r.state == "inProgress" then
      local checkpoint = r.parentId and M.find(records, r.parentId)
      if checkpoint then
        table.insert(result, { checkpoint = checkpoint, stage = M.stage_of(records, checkpoint) })
      end
    end
  end
  return result
end

-- Statuses of a check run that is over
local CHECK_DONE = { approved = true, rejected = true, canceled = true, timedOut = true, failed = true }

-- Resources a waiting checkpoint needs permission to use: the pending Authorization checks of its
-- check suite (the suite id is the Checkpoint record's id; $expand names the resources).
-- callback({ { type, id, name } })
function M.missing_permissions(checkpoint_id, callback)
  client.get("/" .. config.get().project .. "/_apis/pipelines/checks/runs/" .. checkpoint_id
    .. "?$expand=1&api-version=7.1-preview.1", {
    on_success = function(data)
      local resources = {}
      for _, check in ipairs(type(data) == "table" and type(data.checkRuns) == "table" and data.checkRuns or {}) do
        local ref = type(check.checkConfigurationRef) == "table" and check.checkConfigurationRef or {}
        local resource = type(ref.resource) == "table" and ref.resource or nil
        if type(ref.type) == "table" and ref.type.name == "Authorization" and resource and resource.type
          and not CHECK_DONE[check.status] then
          table.insert(resources, {
            type = resource.type,
            id = tostring(resource.id),
            name = type(resource.name) == "string" and resource.name or nil,
          })
        end
      end
      callback(resources)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Permit the pipeline `definition_id` to use `resources` ({ { type, id } }), in this run and the
-- next ones ("Permit" on the web): the waiting checkpoints then pass. callback(true)
function M.permit_resources(definition_id, resources, callback)
  local body = {}
  for _, r in ipairs(resources) do
    table.insert(body, {
      resource = { type = r.type, id = r.id },
      pipelines = { { id = definition_id, authorized = true } },
    })
  end
  client.request({
    path = "/" .. config.get().project .. "/_apis/pipelines/pipelinePermissions?api-version=7.1-preview.1",
    method = "PATCH",
    body = body,
    on_success = function()
      callback(true)
    end,
    on_error = function(err)
      callback(nil, err)
    end,
  })
end

-- Formatting helpers -------------------------------------------------------

-- Parse an ISO-8601 UTC timestamp into seconds. The value is interpreted as
-- local time by os.time, which is fine because we only ever take differences
-- against values parsed the same way (see utc_now).
local function parse_time(iso)
  if type(iso) ~= "string" then
    return nil
  end
  local y, mo, d, h, mi, s, frac = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)%.?(%d*)")
  if not y then
    return nil
  end
  local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s, isdst = false })
  if frac ~= "" then
    t = t + tonumber("0." .. frac)
  end
  return t
end

local function utc_now()
  local now = os.date("!*t")
  now.isdst = false
  return os.time(now)
end

-- Local date of a timestamp, e.g. "03/10/26 00:06"
function M.format_date(iso)
  local t = parse_time(iso)
  if not t then
    return ""
  end
  -- parse_time and utc_now both read UTC fields as local time, so the difference
  -- between the real clock and utc_now is the local UTC offset
  local offset = os.time() - utc_now()
  return os.date("%d/%m/%y %H:%M", math.floor(t + offset))
end

-- Duration between two timestamps; a missing finish means "still running"
function M.format_duration(start_iso, finish_iso)
  local start = parse_time(start_iso)
  if not start then
    return ""
  end
  local finish = parse_time(finish_iso) or utc_now()
  local secs = math.max(0, finish - start)
  if secs < 1 then
    return "<1s"
  end
  secs = math.floor(secs)
  local h = math.floor(secs / 3600)
  local m = math.floor((secs % 3600) / 60)
  local s = secs % 60
  if h > 0 then
    return string.format("%dh%dm", h, m)
  elseif m > 0 then
    return string.format("%dm%ds", m, s)
  end
  return s .. "s"
end

-- How long ago a timestamp was, e.g. "just now", "5m ago", "3h ago", "2d ago" ("" without one)
function M.format_ago(iso)
  local t = parse_time(iso)
  if not t then
    return ""
  end
  local secs = math.max(0, utc_now() - t)
  if secs < 60 then
    return "just now"
  elseif secs < 3600 then
    return math.floor(secs / 60) .. "m ago"
  elseif secs < 86400 then
    return math.floor(secs / 3600) .. "h ago"
  elseif secs < 86400 * 60 then
    return math.floor(secs / 86400) .. "d ago"
  end
  return math.floor(secs / (86400 * 30)) .. "mo ago"
end

-- Nerd Font circle icons: outlined for success/warning, solid for failure.
-- Font Awesome 4 has no outlined exclamation circle, so the warning uses Material Design
local CHECK = "" -- nf-fa-check_circle_o
local WARN = "󰗖" -- nf-md-alert_circle_outline
local FAIL = "" -- nf-fa-times_circle
local SKIP = "" -- nf-fa-minus_circle
local RUNNING = "" -- nf-fa-play_circle
local PENDING = "" -- nf-fa-circle_o

local icons = {
  succeeded = { CHECK, "WorkhorseBuildSucceeded" },
  partiallySucceeded = { WARN, "WorkhorseBuildWarning" },
  succeededWithIssues = { WARN, "WorkhorseBuildWarning" },
  failed = { FAIL, "WorkhorseBuildFailed" },
  canceled = { SKIP, "WorkhorseBuildCanceled" },
  abandoned = { SKIP, "WorkhorseBuildCanceled" },
  skipped = { SKIP, "WorkhorseBuildCanceled" },
  running = { RUNNING, "WorkhorseBuildRunning" },
  pending = { PENDING, "WorkhorseBuildPending" },
}

-- Icon and highlight for a run (status/result) or timeline record (state/result)
function M.status_icon(status, result)
  if status == "completed" and result and icons[result] then
    return icons[result][1], icons[result][2]
  elseif status == "inProgress" or status == "cancelling" then
    return icons.running[1], icons.running[2]
  end
  return icons.pending[1], icons.pending[2]
end

-- Whether a run or record is finished
function M.is_completed(status)
  return status == "completed"
end

-- A step has a log view once it has a log, or while it runs when `streaming` (the "streaming"
-- live watching mode): the timeline gives a step its log only once the step finished (uploaded),
-- and until then its lines stream from the live feed
function M.has_log_view(step, streaming)
  return step.log ~= nil or (streaming and step.state == "inProgress") or false
end

return M
