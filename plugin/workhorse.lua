-- Prevent loading twice
if vim.g.loaded_workhorse then
  return
end
vim.g.loaded_workhorse = true

-- User commands
vim.api.nvim_create_user_command("Workhorse", function(opts)
  local args = opts.fargs
  local cmd = args[1]

  if cmd == "query" then
    if args[2] then
      require("workhorse").open_query(args[2])
    else
      require("workhorse").pick_query()
    end
  elseif cmd == "builds" and args[2] == "resume" or cmd == "resume-build" then
    require("workhorse").resume_build()
  elseif cmd == "builds" and args[2] == "new" then
    require("workhorse").new_build(args[3])
  elseif cmd == "builds" and args[2] == "here" then
    require("workhorse").repo_builds()
  elseif cmd == "builds" and args[2] == "cancel" then
    require("workhorse").cancel_build()
  elseif cmd == "builds" and args[2] == "permit" then
    require("workhorse").permit_build()
  elseif cmd == "pipelines" and args[2] == "new" then
    require("workhorse").new_pipeline()
  elseif cmd == "pipelines" and args[2] == "list" then
    require("workhorse").list_pipelines()
  elseif cmd == "pipelines" and (args[2] == "settings" or args[2] == "variables") then
    -- A release pipeline is "release:<id>"
    require("workhorse").pipeline_tab(args[2], args[3] and (tonumber(args[3]) or args[3]))
  elseif cmd == "releases" and args[2] == "new" then
    require("workhorse").new_release(args[3])
  elseif cmd == "releases" and args[2] == "pipeline" then
    require("workhorse").release_pipeline(args[3])
  elseif cmd == "releases" then
    if args[2] then
      require("workhorse").open_releases(args[2])
    else
      require("workhorse").pick_release()
    end
  elseif cmd == "builds" then
    if args[2] then
      require("workhorse").open_builds(args[2])
    else
      require("workhorse").pick_build()
    end
  elseif (cmd == "PRs" or cmd == "prs") and args[2] == "resume" then
    require("workhorse").resume_prs()
  elseif (cmd == "PRs" or cmd == "prs") and args[2] == "here" then
    require("workhorse").repo_prs()
  elseif cmd == "repos" and args[2] == "refresh" then
    require("workhorse").refresh_repos()
  elseif cmd == "repos" and args[2] == "list" then
    require("workhorse").list_repos()
  elseif cmd == "repos" and args[2] == "here" then
    require("workhorse").repo_screen()
  elseif cmd == "identities" and args[2] == "refresh" then
    require("workhorse").refresh_identities()
  elseif cmd == "libraries" then
    require("workhorse").list_libraries()
  elseif cmd == "agents" then
    -- A pool name may have spaces ("Azure Pipelines")
    local pool = #args > 1 and table.concat(vim.list_slice(args, 2), " ") or nil
    require("workhorse").list_agents(pool)
  elseif cmd == "PRs" or cmd == "prs" then
    require("workhorse").pick_prs()
  elseif cmd == "live" and args[2] == "trace" then
    require("workhorse.api.live_logs").show_trace()
  elseif cmd == "live" then
    require("workhorse").build_live(args[2])
  elseif cmd == "refresh" then
    require("workhorse").refresh()
  elseif cmd == "state" then
    require("workhorse").change_state()
  elseif cmd == "apply" then
    require("workhorse").apply()
  elseif cmd == "resume" then
    require("workhorse").resume()
  elseif cmd == "test" then
    require("workhorse.api.client").test()
  elseif cmd == "menu" then
    require("workhorse").menu()
  else
    -- No command or unknown command, show help
    vim.notify([[
Workhorse commands:
  :Workhorse query [id]  - Open saved query (or picker if no id)
  :Workhorse resume      - Reopen the last query
  :Workhorse builds [id] - Browse pipeline runs (or picker if no id)
  :Workhorse resume-build - Reopen the last pipeline (also :Workhorse builds resume)
  :Workhorse builds new [id] - Run a new build of a pipeline (default: the current one)
  :Workhorse builds here - Pipelines of the repository of the working directory
  :Workhorse builds cancel - Cancel the running build of the current build buffer
  :Workhorse builds permit - Permit the pipeline to use the resources its waiting run needs
  :Workhorse pipelines new - Create a YAML pipeline
  :Workhorse pipelines list - Recent pipelines, and all of them as a tree of folders
  :Workhorse pipelines settings [id] - Settings of a pipeline (default: the current one)
  :Workhorse pipelines variables [id] - Variables of a pipeline (default: the current one)
  :Workhorse releases [id] - Releases of a classic release pipeline (or picker if no id)
  :Workhorse releases new [id] - Create a release (default: of the current release pipeline, else picked)
  :Workhorse releases pipeline [id] - Artifacts and stages of a release pipeline as a tree; <CR> edits their triggers
  :Workhorse PRs         - Browse the pull requests of a repository (picker)
  :Workhorse PRs here    - Pull requests of the repository of the working directory
  :Workhorse PRs resume  - Reopen the pull requests of the last repository
  :Workhorse repos refresh - Update the repository cache (repositories and pipelines)
  :Workhorse repos list  - Repositories of the project: create, rename, delete, security and policies
  :Workhorse repos here  - Screen of the repository of the working directory (default branch, security, policies)
  :Workhorse identities refresh - Update the identity cache (users and groups)
  :Workhorse libraries   - Libraries (variable groups): variables, pipelines allowed and security
  :Workhorse agents [pool] - Agents of a pool (default: agent_pools.default, else the last picked)
  :Workhorse live [mode] - Live watching of build logs: off, completed or streaming (picked without a mode)
  :Workhorse apply       - Apply changes to Azure DevOps
  :Workhorse refresh     - Refresh current buffer
  :Workhorse state       - Change state of item under cursor
  :Workhorse test        - Test connection to Azure DevOps
  :Workhorse menu        - Fuzzy menu of the Workhorse screens (also <leader>w/)
]], vim.log.levels.INFO)
  end
end, {
  nargs = "*",
  complete = function(arg_lead, cmd_line, cursor_pos)
    local parts = vim.split(cmd_line, "%s+")
    if #parts <= 2 then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "PRs", "agents", "apply", "builds", "identities", "libraries", "live", "menu", "pipelines", "query", "refresh",
        "releases", "repos", "resume", "resume-build", "state", "test" })
    end
    if #parts == 3 and parts[2] == "releases" then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "new", "pipeline" })
    end
    if #parts == 3 and parts[2] == "builds" then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "cancel", "here", "new", "permit", "resume" })
    end
    if #parts == 3 and parts[2] == "live" then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "completed", "off", "streaming", "trace" })
    end
    if #parts == 3 and (parts[2] == "PRs" or parts[2] == "prs") then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "here", "resume" })
    end
    if #parts == 3 and parts[2] == "repos" then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "here", "list", "refresh" })
    end
    if #parts == 3 and parts[2] == "identities" then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "refresh" })
    end
    if #parts >= 3 and parts[2] == "agents" then
      -- The pool names fetched last (the first completion fetches them)
      local typed = table.concat(vim.list_slice(parts, 3), " ")
      local done = typed:sub(1, #typed - #arg_lead)
      local names = {}
      for _, name in ipairs(require("workhorse.agent_pools").pool_names()) do
        if name:lower():find(typed:lower(), 1, true) == 1 then
          table.insert(names, name:sub(#done + 1))
        end
      end
      return names
    end
    if #parts == 3 and parts[2] == "pipelines" then
      return vim.tbl_filter(function(item)
        return item:find(arg_lead, 1, true) == 1
      end, { "list", "new", "settings", "variables" })
    end
    return {}
  end,
})

-- Highlight groups
local function setup_highlights()
  -- Default highlight groups (can be overridden by colorscheme)
  local highlights = {
    -- State highlights (for headers and virtual text)
    WorkhorseState = { link = "Comment" },
    WorkhorseStateNew = { link = "DiagnosticInfo" },
    WorkhorseStateActive = { link = "DiagnosticHint" },
    WorkhorseStateResolved = { link = "DiagnosticOk" },
    WorkhorseStateClosed = { link = "DiagnosticOk" },
    WorkhorseStateRemoved = { link = "DiagnosticError" },
    -- Work item type highlights
    WorkhorseTypeEpic = { link = "Special" },
    WorkhorseTypeFeature = { link = "Function" },
    WorkhorseTypeUserStory = { link = "String" },
    WorkhorseTypeBug = { link = "DiagnosticError" },
    WorkhorseTypeTask = { link = "Identifier" },
    -- Build (pipeline) views
    WorkhorseBuildSucceeded = { link = "DiagnosticOk" },
    WorkhorseBuildWarning = { link = "DiagnosticWarn" },
    WorkhorseBuildFailed = { link = "DiagnosticError" },
    WorkhorseBuildRunning = { link = "DiagnosticInfo" },
    WorkhorseBuildCanceled = { link = "Comment" },
    WorkhorseBuildPending = { link = "Comment" },
    WorkhorseBuildHeader = { link = "Title" },
    WorkhorseBuildTitle = { bold = true },
    WorkhorseBuildMeta = { link = "Comment" },
    WorkhorseBuildSeparator = { link = "Comment" },
    WorkhorseBuildLive = { link = "DiagnosticOk" },
    WorkhorseBuildRetry = { fg = "#ff8c00", ctermfg = 208 },
    WorkhorseBuildBranch = { link = "Function" },
    WorkhorseBuildDate = { link = "Constant" },
    WorkhorseBuildAuthor = { link = "NonText" },
    WorkhorseBuildMachine = { link = "NonText" },
    WorkhorsePipelineHidden = { link = "Comment" },
    -- The tree connector of a release stage that only deploys by hand
    WorkhorseTreeMuted = { link = "NonText" },
    WorkhorseBuildMessage = { link = "Comment" },
    WorkhorseRunKey = { link = "Identifier" },
    WorkhorseRunSection = { link = "Title" },
    WorkhorseRunHint = { link = "Comment" },
    WorkhorseRunRequired = { link = "DiagnosticWarn" },
    WorkhorseLogError = { link = "DiagnosticError" },
    WorkhorseLogWarning = { link = "DiagnosticWarn" },
    WorkhorseLogSection = { link = "Title" },
    WorkhorseLogCommand = { link = "Function" },
    WorkhorseLogDebug = { link = "Comment" },
    WorkhorseFoldSummary = { link = "Comment" },
    -- Pull request views
    WorkhorsePRDiffAdd = { link = "DiffAdd" },
    WorkhorsePRDiffDelete = { link = "DiffDelete" },
    WorkhorsePRDiffAddText = { link = "DiffText" },
    WorkhorsePRDiffDeleteText = { link = "DiffText" },
    WorkhorsePRDiffHunk = { link = "Function" },
    WorkhorsePRDiffFile = { link = "Title" },
    WorkhorsePRDiffLineNr = { link = "LineNr" },
    WorkhorsePRApproved = { link = "DiagnosticOk" },
    WorkhorsePRRejected = { link = "DiagnosticError" },
    WorkhorsePRWaiting = { link = "DiagnosticWarn" },
    WorkhorsePRDraft = { link = "Comment" },
    WorkhorsePRComment = { link = "Comment" },
    WorkhorsePRCommentAuthor = { link = "Identifier" },
    WorkhorsePRTab = { link = "TabLine" },
    WorkhorsePRTabSel = { link = "TabLineSel" },
    -- Repository screens
    WorkhorseRepoDisabled = { link = "DiagnosticWarn" },
    WorkhorseRepoAllow = { link = "DiagnosticOk" },
    WorkhorseRepoDeny = { link = "DiagnosticError" },
    WorkhorseRepoInherited = { link = "Comment" },
    WorkhorsePolicyReadonly = { link = "Comment" },
    WorkhorsePolicyFolder = { link = "Directory" },
    -- Agent pools screen
    WorkhorseAgentOnline = { link = "DiagnosticOk" },
    WorkhorseAgentOffline = { link = "DiagnosticError" },
    WorkhorseAgentDisabled = { link = "Comment" },
    WorkhorseAgentDisabledTag = { link = "DiagnosticError" },
    WorkhorseAgentOutdated = { link = "DiagnosticWarn" },
    WorkhorseAgentCapabilities = { link = "Comment" },
    -- Decoration-only highlights (for composability - no colors, only styles)
    WorkhorseBold = { bold = true },
    WorkhorseItalic = { italic = true },
    WorkhorseUnderline = { underline = true },
  }

  for name, opts in pairs(highlights) do
    -- Only set if not already defined
    if vim.fn.hlexists(name) == 0 then
      vim.api.nvim_set_hl(0, name, opts)
    end
  end
end

setup_highlights()

-- Re-apply highlights on colorscheme change
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("workhorse_highlights", { clear = true }),
  callback = setup_highlights,
})

-- Global keymaps
vim.keymap.set("n", "<leader>w/", function()
  require("workhorse").menu()
end, { silent = true, desc = "Workhorse: Menu (work items, repositories, builds, pull requests)" })

vim.keymap.set("n", "<leader>wQ", function()
  require("workhorse").resume()
end, { silent = true, desc = "Workhorse: Resume last query" })

vim.keymap.set("n", "<leader>wb", function()
  require("workhorse").repo_builds()
end, { silent = true, desc = "Workhorse: Pipelines of this repository" })

vim.keymap.set("n", "<leader>wB", function()
  require("workhorse").list_pipelines()
end, { silent = true, desc = "Workhorse: List pipelines" })

vim.keymap.set("n", "<leader>w<M-b>", function()
  require("workhorse").repo_builds({ pick = true })
end, { silent = true, desc = "Workhorse: Pick a pipeline of this repository" })

vim.keymap.set("n", "<leader>w<M-B>", function()
  require("workhorse").pick_build()
end, { silent = true, desc = "Workhorse: Pick any pipeline" })

vim.keymap.set("n", "<leader>w<C-b>", function()
  require("workhorse").resume_build()
end, { silent = true, desc = "Workhorse: Resume last pipeline" })

vim.keymap.set("n", "<leader>wd", function()
  require("workhorse").pick_release()
end, { silent = true, desc = "Workhorse: Pick a release pipeline (classic releases and deployments)" })

vim.keymap.set("n", "<leader>wp", function()
  require("workhorse").repo_prs()
end, { silent = true, desc = "Workhorse: Pull requests of this repository" })

vim.keymap.set("n", "<leader>wP", function()
  require("workhorse").pick_prs()
end, { silent = true, desc = "Workhorse: Pick repository (pull requests)" })

vim.keymap.set("n", "<leader>w<C-p>", function()
  require("workhorse").resume_prs()
end, { silent = true, desc = "Workhorse: Resume last repository (pull requests)" })

vim.keymap.set("n", "<leader>wr", function()
  require("workhorse").refresh()
end, { silent = true, desc = "Workhorse: Refresh the current Workhorse buffer" })

vim.keymap.set("n", "<leader>wR", function()
  require("workhorse").refresh_repos()
end, { silent = true, desc = "Workhorse: Update the repository cache" })

vim.keymap.set("n", "<leader>wg", function()
  require("workhorse").repo_screen()
end, { silent = true, desc = "Workhorse: This repository (default branch, security and policies)" })

vim.keymap.set("n", "<leader>wG", function()
  require("workhorse").list_repos()
end, { silent = true, desc = "Workhorse: Repositories (create, rename, delete)" })

vim.keymap.set("n", "<leader>wl", function()
  require("workhorse").list_libraries()
end, { silent = true, desc = "Workhorse: Libraries (variable groups)" })

vim.keymap.set("n", "<leader>wA", function()
  require("workhorse").list_agents()
end, { silent = true, desc = "Workhorse: Agents of the default agent pool" })
