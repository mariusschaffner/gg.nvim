--- The working tree status: branch, upstream, and every changed path.
local common = require("gg.git.resources.common")
local parse = require("gg.git.parse.status")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

local UNTRACKED = { no = true, normal = true, all = true }

--- Read the status (`git status --porcelain=v2 -z --branch`). It never
--- takes the index lock.
---@param root string
---@param opts? { untracked?: "no"|"normal"|"all", ignored?: boolean } untracked default "normal" (an untracked directory is one entry)
---@return gg.Task resolves with gg.git.Status
function M.get(root, opts)
  opts = opts or {}
  local err = common.check_root(root)
  if not err and opts.untracked ~= nil and not UNTRACKED[opts.untracked] then
    err = common.invalid("opts.untracked", 'must be "no", "normal" or "all"')
  end
  if err then
    return task.failed(err)
  end
  local args = { "status", "--porcelain=v2", "-z", "--branch", "--untracked-files=" .. (opts.untracked or "normal") }
  if opts.ignored then
    table.insert(args, "--ignored")
  end
  return task.run(function()
    local res, rerr = runner.run(root, args):await()
    if not res then
      return nil, rerr
    end
    return parse.parse(res.stdout)
  end)
end

return M
