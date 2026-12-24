--- gg.ui: the optional UI layer on top of the gg API.
---
--- It talks to GitLab and git only through the facades (`require("gg.gitlab")`,
--- `require("gg.git")`). See
--- `:help gg-ui`.
local config = require("gg.ui.config")
local highlights = require("gg.ui.highlights")

local M = {}

--- Configure the UI (keymaps, callbacks, limits). Separate from
--- `require("gg").setup()`. Returns `true`, or `false, err` (the previous
--- options stay).
---@param opts? table see gg.ui.Config
---@return boolean ok
---@return gg.Error|nil err
function M.setup(opts)
  local ok, err = config.setup(opts)
  if ok then
    highlights.setup()
    -- the git signs run from the start (plugin/gg.lua): take the new options
    if package.loaded["gg.ui.git.signs"] then
      require("gg.ui.git.signs").reconfigure()
    end
  end
  return ok, err
end

-- where a picker without a project starts: `opts.cwd` as it is when that (or
-- the current directory) is in a repository, else the repository of the
-- file in the current window (as `:GG` does); nil: there is none
local function repository(cwd)
  local dashboard = require("gg.ui.dashboard")
  if vim.env.GIT_DIR or dashboard.repo_at(cwd or vim.fn.getcwd()) then
    return true, cwd
  end
  if cwd then
    return false
  end
  local at = require("gg.ui.components.frame").of()
  local file = require("gg.ui.git").buf_file(0)
  local root = at and at.root or file and dashboard.repo_at(file)
  return root ~= nil, root
end

--- Open the picker (issues, merge requests, pipelines and artifacts; `<Tab>` switches).
--- `opts.project`: `[host/]group/project` or a remote URL; without it, the
--- `origin` remote of the current directory's repository, else of the
--- repository the current file is in. Outside a repository the dashboard
--- opens instead: the projects below the current directory
--- (`gg.ui.dashboard`). `opts.host` with
--- `opts.project` opens that target directly. `opts.view` picks the view
--- shown first: "issues" (default), "merge_requests", "pipelines" or "artifacts".
--- `opts.place`: where it opens (default: the option `window`), or the
--- modifiers of a command.
---@param opts? { project?: string, host?: string, cwd?: string, view?: "issues"|"merge_requests"|"pipelines"|"artifacts", place?: gg.ui.Place|"float" }
---@return gg.ui.IssuesView|gg.ui.MrView|gg.ui.PipelinesView|gg.ui.DashboardView
function M.open(opts)
  opts = opts or {}
  local cwd = opts.cwd
  if vim.trim(opts.project or "") == "" then
    local found
    found, cwd = repository(cwd)
    if not found then
      return require("gg.ui.dashboard").open({ cwd = opts.cwd, view = opts.view, place = opts.place })
    end
  end
  local modules = require("gg.ui.runtime.picker").MODULES
  local view = require(modules[opts.view or "issues"] or modules.issues)
  if opts.host and opts.project then
    return view.open({ host = opts.host, project = opts.project, place = opts.place })
  end
  return view.open({ arg = opts.project, cwd = cwd, place = opts.place })
end

--- Open the dashboard: the projects cloned below the current directory, or
--- below the folders of the option `projects` (`:GG dashboard`). `opts.dirs`
--- are the folders to look in instead.
---@param opts? gg.ui.dashboard.OpenOpts
---@return gg.ui.DashboardView|nil
function M.dashboard(opts)
  return require("gg.ui.dashboard").open(opts)
end

return M
