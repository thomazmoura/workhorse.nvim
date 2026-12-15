local M = {}

local defaults = {
  -- Server configuration (falls back to env vars)
  server_url = nil,
  -- The PAT is not an option: it is only ever read from workhorse/pat in the locksmith store

  -- Required: project name
  project = nil,

  -- Team name (required for board_column grouping mode)
  team = nil,

  -- Grouping mode: "state" (default) or "board_column"
  grouping_mode = "state",

  -- Board name for column configuration (Stories, Epics, Features, etc.)
  default_board = "Stories",

  -- Work item defaults
  default_work_item_type = "User Story",
  work_item_type_hierarchy = { "Epic", "Feature", "User Story", "Task" },
  default_area_path = nil,
  default_iteration_path = nil,

  -- State for soft delete
  deleted_state = "Removed",
  hide_deleted_state = false,

  -- Default state for new items (used in board_column mode)
  default_new_state = "New",

  -- Available states per work item type
  available_states = {
    ["Epic"] = { "New", "Active", "Resolved", "Closed", "Removed" },
    ["Feature"] = { "New", "Active", "Resolved", "Closed", "Removed" },
    ["User Story"] = { "New", "Active", "Resolved", "Closed", "Removed" },
    ["Bug"] = { "New", "Active", "Resolved", "Closed" },
    ["Task"] = { "New", "Active", "Closed" },
  },

  -- State header colors (highlight group names)
  state_colors = {
    ["New"] = "WorkhorseStateNew",
    ["Active"] = "WorkhorseStateActive",
    ["Resolved"] = "WorkhorseStateResolved",
    ["Closed"] = "WorkhorseStateClosed",
    ["Removed"] = "WorkhorseStateRemoved",
  },

  -- Board column colors (highlight group names, used when grouping_mode = "board_column")
  column_colors = {},

  -- Column order priority (used when grouping_mode = "board_column")
  -- Columns listed here appear first in the specified order.
  -- Remaining columns from the board appear after in their API order.
  -- Example: column_order = { "In Progress", "Done", "To Do" }
  column_order = {},

  -- Boards to merge for column definitions (used when grouping_mode = "board_column")
  -- Default includes standard boards so columns from Features/Epics are available.
  -- Example: column_boards = { "Stories", "Features", "Epics" }
  column_boards = { "Stories", "Features", "Epics" },

  -- Column sorting per board column (used when grouping_mode = "board_column")
  -- Supported values: "stack_rank" (default), "closed_date_desc", "closed_date_asc"
  -- Example: column_sorting = { default = "stack_rank", ["Done"] = "closed_date_desc" }
  column_sorting = { default = "stack_rank" },

  -- Work item type display (text and color independently configurable)
  work_item_type_display = {
    ["Epic"] = { text = "[Epic]", color = "WorkhorseTypeEpic" },
    ["Feature"] = { text = "[Feature]", color = "WorkhorseTypeFeature" },
    ["User Story"] = { text = "[Story]", color = "WorkhorseTypeUserStory" },
    ["Bug"] = { text = "[Bug]", color = "WorkhorseTypeBug" },
    ["Task"] = { text = "[Task]", color = "WorkhorseTypeTask" },
  },

  -- Tag-based title colors (Work Item Type -> Tag -> Highlight Group)
  -- First matching tag wins for items with multiple tags
  -- Example:
  -- tag_title_colors = {
  --   ["Bug"] = {
  --     ["Critical"] = "DiagnosticError",
  --     ["Silly"] = "DiagnosticWarn",
  --   },
  -- },
  tag_title_colors = {},

  -- Work item type decorations (composable with colors)
  -- Maps work item type to list of decoration highlight groups
  -- Example:
  -- work_item_type_decorations = {
  --   ["User Story"] = { "WorkhorseItalic" },
  --   ["Epic"] = { "WorkhorseBold", "WorkhorseUnderline" },
  --   ["Bug"] = { "WorkhorseBold" },
  -- },
  work_item_type_decorations = {},

  -- Tree guides drawn over the indentation of the tree buffers (virtual text: the buffer holds
  -- spaces). One indent level is as wide as the widest guide; shorter ones are padded
  tree_guides = {
    branch = "├─ ", -- an item followed by a sibling
    last = "└─ ", -- the last child of its parent
    vertical = "│  ", -- an ancestor still has siblings below
  },
  tree_indent_hl = "LspCodeLens", -- highlight of the guides

  -- States not counted as active in the "active/total" summary of a folded work item
  fold_inactive_states = { "Closed", "Removed", "Done" },

  -- UI options

  -- Debug mode (enables verbose logging)
  debug = false,

  -- Cache settings
  cache = {
    enabled = true,
    ttl = 300, -- 5 minutes
  },

  -- Build (pipeline) views
  builds = {
    top = 30, -- number of runs listed per pipeline
    load_more = 30, -- count prefilled in the input of the runs list's "Load more builds..." line
    refresh_interval = 5000, -- auto-refresh interval (ms) while a run is in progress
    live_interval = 5000, -- refresh interval (ms) while live watching (follows the latest step's log)
    -- Live watching mode a running build opens in (or a run just queued): "streaming" (follows the
    -- running step, its lines pushed as they are written, like on the web), "completed" (follows the
    -- latest step with an uploaded log) or "off". true / false stand for "streaming" / "off".
    -- Only until a mode is picked (<leader>wu, :Workhorse live): the picked mode is saved and used
    -- from then on
    live_on_running = "streaming",
    strip_timestamps = true, -- hide the ISO timestamp prefix on log lines
    max_concurrent = 4, -- parallel timeline requests when filling stage icons
    -- "Run new build" form: "float" (centered popup) or "full" (in place of the current buffer)
    run_form = {
      layout = "float",
      width = 0.8, -- fraction of the editor (<= 1) or columns
      height = 0.8, -- fraction of the editor (<= 1) or lines
      border = "rounded",
      -- Parameters and variables with special completion, by kind: names matched ignoring case,
      -- exactly or as a suffix ("environment_name" also matches "sql_environment_name"). A tags
      -- field pairs with the environment field of the same prefix, else the nearest one above it
      fields = {
        environment = { "environment_name" }, -- names of the project's environments
        environment_tags = { "environment_tags" }, -- tags of the paired environment's resources
        agent = { "agent_name" }, -- agents of the saved agent pool
      },
    },
  },

  -- Pipelines list (:Workhorse pipelines list)
  pipelines = {
    default_tab = "all", -- tab the pipelines screen opens on: "recent" or "all" (the tree)
    recent_top = 40, -- pipelines listed per page of the Recent tab
    -- Status of the latest run of each visible pipeline (outside closed folds), as virtual text
    status = true,
    status_running_interval = 5000, -- refresh interval (ms) of a pipeline whose latest run is in progress
    status_idle_interval = 60000, -- refresh interval (ms) of a pipeline whose latest run is finished
  },

  -- Pull requests (:Workhorse PRs)
  prs = {
    top = 20, -- pull requests loaded per page of the list
    default_tab = "overview", -- tab a pull request opens on: "overview" or "changes"
    max_concurrent = 4, -- parallel requests: diff files, and the status slots of the list
    diff_context = 3, -- unchanged lines shown around each change
    max_diff_bytes = 1000000, -- larger files are not diffed
    max_highlight_lines = 5000, -- larger files are diffed without syntax colors
    refresh_interval = 15000, -- auto-refresh (ms) of an open pull request while shown; 0 turns it off
    -- Completing (or setting auto-complete on) a pull request
    merge_strategy = "noFastForward", -- "noFastForward", "squash", "rebase" or "rebaseMerge" (offered first)
    delete_source_branch = true,
    transition_work_items = false,
    -- Saved query (id) whose work items complete the Work Items section of a pull request; nil
    -- uses the last query opened (the one :Workhorse resume reopens)
    work_items_query = nil,
  },

  -- Agent pools screen (:Workhorse agents, <leader>wA)
  agent_pools = {
    -- Pool (name or id) the screen always opens on; nil: the pool picked last (picked on the
    -- first opening)
    default = nil,
  },

  -- Attachments section of the work item details
  attachments = {
    -- Folders a new line of the section completes from (not their subfolders), newest first,
    -- e.g. { "~/Documents/Attachments" }. nil: paperboy.nvim's compose.attachment_dirs (when
    -- it is installed), else $PAPERBOY_ATTACHMENT_DIRS (separated by ":", like $PATH)
    dirs = nil,
  },

  -- Lualine integration settings
  lualine = {
    refresh_interval = 60000, -- 1 minute in ms
  },
}

local config = vim.deepcopy(defaults)

function M.setup(opts)
  config = vim.tbl_deep_extend("force", defaults, opts or {})

  -- Resolve env vars if not explicitly set
  config.server_url = config.server_url or vim.env.AZURE_DEVOPS_URL
  if config.pat then
    config.pat = nil
    vim.schedule(function()
      vim.notify(
        "Workhorse: setup()'s pat is ignored: the PAT is only read from workhorse/pat in the locksmith store",
        vim.log.levels.WARN
      )
    end)
  end

  M.validate()
end

function M.validate()
  local warnings = {}

  if not config.server_url then
    table.insert(warnings, "server_url not set (use setup() or AZURE_DEVOPS_URL env var)")
  end

  if not config.project then
    table.insert(warnings, "project is required in setup()")
  end

  if config.grouping_mode == "board_column" and not config.team then
    table.insert(warnings, "team is required when grouping_mode is 'board_column'")
  end

  if #warnings > 0 then
    vim.schedule(function()
      vim.notify(
        "Workhorse configuration incomplete:\n  - " .. table.concat(warnings, "\n  - "),
        vim.log.levels.WARN
      )
    end)
    return false
  end

  return true
end

-- Check if config is valid (can be called before API operations)
function M.is_valid()
  -- The PAT may come from the locksmith store, read on the first request (api/client.lua)
  return config.server_url ~= nil and config.project ~= nil
end

function M.get()
  return config
end

-- Check if grouping mode is board_column
function M.is_board_column_mode()
  return config.grouping_mode == "board_column"
end

-- Keys of the buffers' fold (or activate) action: <S-Space> and <M-Space>, plus <Space> unless it
-- is the leader or local leader (a mapping on the leader key itself stops which-key from showing
-- the <leader> mappings of the buffer)
function M.space_keys()
  local keys = { "<S-Space>", "<M-Space>" }
  if vim.g.mapleader ~= " " and vim.g.maplocalleader ~= " " then
    table.insert(keys, 1, "<Space>")
  end
  return keys
end

return M
