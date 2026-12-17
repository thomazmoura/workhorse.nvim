-- Repository cache: every Git repository the PAT can see (with its clone URLs) and the pipelines
-- of the configured project (with the repository each one builds). It backs the repository and
-- pipeline pickers, and finds the repository of Neovim's working directory from its git remotes.
-- It also keeps the pipelines hidden from the pickers (hidden in the All tab of the pipelines
-- screen) and the main pipeline of each repository (starred in the pipeline picker, listed first). Kept in memory, and also on disk in the locksmith.nvim store (see store.lua), so a
-- new session reads it without querying Azure DevOps. M.update replaces it, keeping the hidden and main pipelines.
local M = {}

local async = require("workhorse.async")
local config = require("workhorse.config")
local store = require("workhorse.store")

local CACHE_NAME = "repos"

-- { server_url, project, fetched_at, repos = { repo }, definitions = { { id, name, path,
-- repository_id } }, hidden = { definition id }, main = { [repository id] = definition id } }
local data = nil
-- Callbacks of the load or update in flight
local waiting = nil
-- Ends the progress indicator of the query in flight
local progress_done = nil

local function notify(msg, level)
  vim.notify("Workhorse: " .. msg, level or vim.log.levels.INFO)
end

-- The cache belongs to one organization and project
local function matches_config(cached)
  local cfg = config.get()
  return type(cached) == "table" and cached.server_url == cfg.server_url and cached.project == cfg.project
    and type(cached.repos) == "table" and type(cached.definitions) == "table"
end

local function finish(result, err)
  if progress_done then
    progress_done(err ~= nil)
    progress_done = nil
  end
  local callbacks = waiting or {}
  waiting = nil
  for _, cb in ipairs(callbacks) do
    cb(result, err)
  end
end

local function fetch(retry_key, previous)
  local prs_api = require("workhorse.api.pullrequests")
  local builds_api = require("workhorse.api.builds")
  local repos, definitions, failed
  local function joined()
    if failed then
      return finish(nil, failed)
    end
    if not repos or not definitions then
      return
    end
    local cfg = config.get()
    -- The hidden pipelines that still exist stay hidden
    local exists, hidden = {}, {}
    for _, d in ipairs(definitions) do
      exists[d.id] = true
    end
    for _, id in ipairs(previous and previous.hidden or {}) do
      if exists[id] then
        table.insert(hidden, id)
      end
    end
    -- And the main pipelines too
    local main = {}
    for repo_id, id in pairs(previous and previous.main or {}) do
      if exists[id] then
        main[repo_id] = id
      end
    end
    data = {
      server_url = cfg.server_url,
      project = cfg.project,
      fetched_at = os.time(),
      repos = repos,
      definitions = definitions,
      hidden = hidden,
      main = main,
    }
    store.save(CACHE_NAME, data, function(saved, err)
      if err then
        notify("Could not save the repository cache: " .. err, vim.log.levels.WARN)
      end
      notify(("Repository cache updated: %d repositories, %d pipelines (%s)"):format(#repos, #definitions,
        saved and "encrypted on disk" or "in memory"))
      finish(data)
    end, retry_key)
  end
  prs_api.list_repositories(function(result, err)
    if not result then
      failed = failed or ("failed to list the repositories: " .. tostring(err or "unknown error"))
    end
    repos = result
    joined()
  end)
  builds_api.list_definitions_full(function(result, err)
    if not result then
      failed = failed or ("failed to list the pipelines: " .. tostring(err or "unknown error"))
    end
    definitions = result
    joined()
  end)
end

--- Query Azure DevOps and replace the cache (in memory, and on disk when there is a key)
---@param callback function|nil Callback(data, error)
function M.update(callback)
  if waiting then
    table.insert(waiting, callback or function() end)
    return
  end
  waiting = { callback or function() end }
  progress_done = require("workhorse.progress").start("Updating the repository cache")
  -- An explicit update asks the store's password again when it was declined this session
  if data and matches_config(data) then
    return fetch(true, data)
  end
  -- Not loaded yet: the hidden pipelines are kept from the cache on disk
  store.load(CACHE_NAME, function(cached)
    fetch(true, cached and matches_config(cached) and cached or nil)
  end, true)
end

--- The cache: from memory, else from disk, else queried from Azure DevOps
---@param callback function Callback(data, error)
function M.get(callback)
  if data and matches_config(data) then
    vim.schedule(function()
      callback(data)
    end)
    return
  end
  if waiting then
    table.insert(waiting, callback)
    return
  end
  waiting = { callback }
  store.load(CACHE_NAME, function(cached, err)
    if err then
      notify(err .. ": querying Azure DevOps again", vim.log.levels.WARN)
    end
    if cached and matches_config(cached) then
      data = cached
      return finish(data)
    end
    progress_done = require("workhorse.progress").start("Loading the repositories")
    fetch(false, cached and matches_config(cached) and cached or nil)
  end)
end

--- Pipelines (definitions) building `repo`
function M.pipelines_of(cache, repo)
  local result = {}
  for _, d in ipairs(cache.definitions) do
    if d.repository_id == repo.id then
      table.insert(result, d)
    end
  end
  return result
end

--- Set of the hidden pipeline ids: { [id] = true }
function M.hidden_set(cache)
  local result = {}
  for _, id in ipairs(cache and cache.hidden or {}) do
    result[id] = true
  end
  return result
end

--- The `definitions` (default: every cached one) that are not hidden
function M.visible(cache, definitions)
  local hidden = M.hidden_set(cache)
  return vim.tbl_filter(function(d)
    return not hidden[d.id]
  end, definitions or cache.definitions)
end

--- Id of the main pipeline of the repository `repository_id` (starred in the picker), or nil
function M.main_of(cache, repository_id)
  return repository_id and cache and cache.main and cache.main[repository_id] or nil
end

--- Make `definition` the main pipeline of its repository (or, when `main` is false, no longer its
--- main pipeline), and save the cache
---@param callback function|nil Callback(cache, error): cache nil when the cache failed
function M.set_main(definition, main, callback)
  callback = callback or function() end
  M.get(function(cache, err)
    if not cache then
      callback(nil, err)
      return
    end
    local repo_id = definition.repository_id
    cache.main = cache.main or {}
    if main then
      cache.main[repo_id] = definition.id
    elseif cache.main[repo_id] == definition.id then
      cache.main[repo_id] = nil
    end
    store.save(CACHE_NAME, cache, function(_, save_err)
      if save_err then
        notify("Could not save the repository cache: " .. save_err, vim.log.levels.WARN)
      end
      callback(cache)
    end)
  end)
end

--- Hide the pipelines `ids` from the pickers (or show them again when `hidden` is false), and save
--- the cache
---@param callback function|nil Callback(hidden_set, error): hidden_set nil when the cache failed
function M.set_hidden(ids, hidden, callback)
  callback = callback or function() end
  M.get(function(cache, err)
    if not cache then
      callback(nil, err)
      return
    end
    local set = M.hidden_set(cache)
    for _, id in ipairs(ids) do
      set[id] = hidden or nil
    end
    cache.hidden = vim.tbl_keys(set)
    table.sort(cache.hidden)
    store.save(CACHE_NAME, cache, function(_, save_err)
      if save_err then
        notify("Could not save the repository cache: " .. save_err, vim.log.levels.WARN)
      end
      callback(set)
    end)
  end)
end

--- Bring the cached pipelines up to date with `definitions` ({ id, name, path, repository_id }),
--- as a screen just listed them: the new ones added, the renamed or moved ones changed. With
--- `complete` (every pipeline of the project), the cached ones missing from it are dropped (and no
--- longer hidden nor main). The cache is saved only when it changed
---@param definitions table[]
---@param complete boolean|nil
function M.learn_definitions(definitions, complete)
  M.get(function(cache)
    if not cache then
      return
    end
    local by_id, cached = {}, {}
    for _, d in ipairs(cache.definitions) do
      cached[d.id] = d
    end
    local added, changed = 0, false
    for _, d in ipairs(definitions) do
      local old = cached[d.id]
      local new = {
        id = d.id,
        name = d.name,
        path = d.path or (old and old.path) or "\\",
        -- A run's repository is not known for other sources: the cached one stays
        repository_id = d.repository_id or (not complete and old and old.repository_id) or nil,
        -- Only the full list knows which pipelines are classic: kept from the cache otherwise
        classic = d.classic or (d.classic == nil and old and old.classic) or nil,
      }
      by_id[d.id] = new
      if not old then
        added = added + 1
      elseif old.name ~= new.name or old.path ~= new.path or old.repository_id ~= new.repository_id then
        changed = true
      end
    end
    local result, exists = {}, {}
    for _, d in ipairs(cache.definitions) do
      if by_id[d.id] or not complete then
        table.insert(result, by_id[d.id] or d)
        by_id[d.id] = nil
        exists[d.id] = true
      else
        changed = true
      end
    end
    if added == 0 and not changed then
      return
    end
    for _, d in ipairs(definitions) do
      if by_id[d.id] then
        table.insert(result, by_id[d.id])
      end
    end
    -- In name order, as Azure DevOps lists them
    table.sort(result, function(a, b)
      return tostring(a.name):lower() < tostring(b.name):lower()
    end)
    cache.definitions = result
    -- The hidden pipelines that still exist stay hidden
    cache.hidden = vim.tbl_filter(function(id)
      return exists[id] == true
    end, cache.hidden or {})
    -- And the main pipelines too
    for repo_id, id in pairs(cache.main or {}) do
      if not exists[id] then
        cache.main[repo_id] = nil
      end
    end
    store.save(CACHE_NAME, cache, function(_, err)
      if err then
        notify("Could not save the repository cache: " .. err, vim.log.levels.WARN)
      elseif added > 0 then
        notify(("Added %d new pipeline%s to the repository cache"):format(added, added == 1 and "" or "s"))
      end
    end)
  end)
end

-- URLs ------------------------------------------------------------------------

local function decode(text)
  return (text:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

--- Keys ("project/repository", lowercase) a clone or web URL of an Azure Repos repository can
--- stand for. HTTPS (cloud, visualstudio.com and on-premises) has ".../{project}/_git/{repo}"
--- (or ".../_git/{repo}" when the repository is named after its project); SSH has
--- "v3/{organization}/{project}/{repo}" (on-premises: ".../{project}/_git/{repo}" too)
---@param url string
---@return string[]
function M.url_keys(url)
  local path = decode(vim.trim(url)):lower()
  path = path:gsub("[?#].*$", ""):gsub("/+$", ""):gsub("%.git$", "")
  local before, repo = path:match("([^/:]*)/_git/([^/]+)$")
  if repo then
    return { before .. "/" .. repo, repo .. "/" .. repo }
  end
  local project, ssh_repo = path:match("v3/[^/]+/([^/]+)/([^/]+)$")
  if ssh_repo then
    return { project .. "/" .. ssh_repo }
  end
  return {}
end

local function repo_key(repo)
  return (repo.project.name .. "/" .. repo.name):lower()
end

--- Fetch URLs of the git remotes of `dir`, "origin" first, then in `git remote` order
---@param callback function Callback(remotes): { { name, url } }, empty when not a git repository
local function remotes_of(dir, callback)
  async.exec("git", { "-C", dir, "remote", "-v" }, function(stdout, _, code)
    local origin, others = {}, {}
    if code == 0 then
      for line in (stdout or ""):gmatch("[^\n]+") do
        local name, url = line:match("^(%S+)%s+(%S+)%s+%(fetch%)")
        if url then
          table.insert(name == "origin" and origin or others, { name = name, url = url })
        end
      end
    end
    callback(vim.list_extend(origin, others))
  end)
end

--- The git remote of Neovim's working directory that points to `repo` ({ name, project = {
--- name } }), "origin" first: no need for the cache, the remote URLs name the repository
---@param callback function Callback(remote, dir): remote nil when none points to it
function M.remote_of(repo, callback)
  local cwd = vim.fn.getcwd()
  local key = repo_key(repo)
  remotes_of(cwd, function(remotes)
    for _, remote in ipairs(remotes) do
      if vim.tbl_contains(M.url_keys(remote.url), key) then
        return callback(remote.name, cwd)
      end
    end
    callback(nil, cwd)
  end)
end

--- The cached repository of Neovim's working directory: the first git remote that matches one
---@param callback function Callback(repo, cache, reason): repo nil with a reason when none matches
function M.current(callback)
  local cwd = vim.fn.getcwd()
  remotes_of(cwd, function(remotes)
    local urls = vim.tbl_map(function(remote)
      return remote.url
    end, remotes)
    if #urls == 0 then
      callback(nil, nil, cwd .. " is not a git repository with remotes")
      return
    end
    M.get(function(cache, err)
      if not cache then
        callback(nil, nil, err)
        return
      end
      local by_key = {}
      for _, repo in ipairs(cache.repos) do
        by_key[repo_key(repo)] = by_key[repo_key(repo)] or repo
      end
      for _, url in ipairs(urls) do
        for _, key in ipairs(M.url_keys(url)) do
          if by_key[key] then
            callback(by_key[key], cache)
            return
          end
        end
      end
      callback(nil, cache, "no known Azure DevOps repository matches the git remotes of " .. cwd
        .. " (update the cache with <leader>wR if it is new)")
    end)
  end)
end

return M
