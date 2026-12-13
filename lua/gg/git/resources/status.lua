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

--- The paths among `paths` that git ignores (`git check-ignore`: by the
--- `.gitignore` files, `info/exclude` and `core.excludesFile`; a tracked
--- path is never ignored). Resolves with a list, empty when none is.
---@param root string
---@param paths string[] relative to the root
---@return gg.Task resolves with string[]
function M.ignored(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths))
  if err then
    return task.failed(err)
  end
  -- the paths on stdin, NUL-separated (`-z` needs `--stdin`); exit 1: none is ignored
  local stdin = table.concat(paths, "\0") .. "\0"
  return common.git(root, { "check-ignore", "-z", "--stdin" }, { stdin = stdin, ok_codes = { 1 } }, function(res)
    local out = {}
    for p in res.stdout:gmatch("[^%z]+") do
      table.insert(out, p)
    end
    return out
  end)
end

return M
