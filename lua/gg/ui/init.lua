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

--- Open the picker (issues, merge requests, pipelines and artifacts; `<Tab>` switches).
--- `opts.project`: `[host/]group/project` or a remote URL; without it, the
--- `origin` remote of the current directory. `opts.host` with
--- `opts.project` opens that target directly. `opts.view` picks the view
--- shown first: "issues" (default), "merge_requests", "pipelines" or "artifacts".
--- `opts.place`: where it opens (default: the option `window`), or the
--- modifiers of a command.
---@param opts? { project?: string, host?: string, cwd?: string, view?: "issues"|"merge_requests"|"pipelines"|"artifacts", place?: gg.ui.Place|"float" }
---@return gg.ui.IssuesView|gg.ui.MrView|gg.ui.PipelinesView
function M.open(opts)
  opts = opts or {}
  local modules = require("gg.ui.runtime.picker").MODULES
  local view = require(modules[opts.view or "issues"] or modules.issues)
  if opts.host and opts.project then
    return view.open({ host = opts.host, project = opts.project, place = opts.place })
  end
  return view.open({ arg = opts.project, cwd = opts.cwd, place = opts.place })
end

return M
