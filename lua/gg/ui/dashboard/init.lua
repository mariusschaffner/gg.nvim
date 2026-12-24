--- The dashboard: the projects cloned below a folder, each with its local
--- state and what waits for the user there (`:Gitlab` outside a repository,
--- `:GG dashboard`). See `docs/dashboard_design_spec.md`.
local config = require("gg.ui.config")
local highlights = require("gg.ui.highlights")
local scan = require("gg.ui.dashboard.scan")
local stacks = require("gg.ui.runtime.stack")

local M = {}

--- The repository `path` is in, or nil. Looks for a `.git` above it, so the
--- answer is there at once.
---@param path string
---@return string|nil
function M.repo_at(path)
  return vim.fs.root(path, ".git")
end

---@class gg.ui.dashboard.OpenOpts
---@field cwd? string the folder it is opened from (default: the current directory)
---@field dirs? string[] look here instead
---@field view? string the table a project opens on (see `gg.ui.open`)
---@field place? gg.ui.Place|"float"

-- where to look, and where next when there is nothing: the folder it is
-- opened from, then the option `projects`; inside a repository the option
local function folders(opts, configured)
  if opts.dirs then
    return opts.dirs, {}
  end
  local cwd = opts.cwd or vim.fn.getcwd()
  if M.repo_at(cwd) then
    return configured, {}
  end
  return { cwd }, configured
end

--- Open the dashboard; one that is open already is shown again. In a
--- repository without the option `projects` there is no folder to look in: a
--- notice says so.
---@param opts? gg.ui.dashboard.OpenOpts
---@return gg.ui.DashboardView|nil
function M.open(opts)
  opts = opts or {}
  highlights.setup()
  local cfg = config.get()
  local dirs, otherwise = folders(opts, cfg.projects)
  if #dirs == 0 then
    vim.notify('gg.ui: No folder of projects: set require("gg.ui").setup({ projects = { "~/work/gitlab" } })', vim.log.levels.WARN)
    return nil
  end
  dirs, otherwise = vim.tbl_map(scan.normalize, dirs), vim.tbl_map(scan.normalize, otherwise)
  local stack = stacks.new({ name = "gg://dashboard/" .. table.concat(dirs, ","), place = opts.place or cfg.window })
  local known = stack:find_frame()
  if known and known.owner then
    known:go()
    known.owner:load()
    return known.owner
  end
  local view
  stack:push(function(s)
    view = require("gg.ui.dashboard.view").open({ stack = s, cfg = cfg, dirs = dirs, otherwise = otherwise, view = opts.view })
    return view.screen
  end)
  if stack.frame then
    stack.frame.owner = view
  end
  return view
end

return M
