--- Who changed each line of a file last.
local common = require("gg.git.resources.common")
local parse = require("gg.git.parse.blame")
local task = require("gg.core.task")

local M = {}

---@class gg.git.BlameOpts
---@field rev string|nil blame the file as of this revision (default: the working tree)
---@field first integer|nil first line (with `last`)
---@field last integer|nil last line
---@field contents string|nil blame this text (e.g. an unsaved buffer) instead of the file

--- Blame a file (`git blame --porcelain`). Lines that are not committed yet
--- belong to a commit marked `uncommitted`.
---@param root string
---@param path string relative to the root
---@param opts? gg.git.BlameOpts
---@return gg.Task resolves with gg.git.Blame
function M.file(root, path, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_paths({ path }), common.check_name("opts.rev", opts.rev, true))
  if not err and (opts.first ~= nil or opts.last ~= nil) then
    local f, l = opts.first, opts.last
    if type(f) ~= "number" or type(l) ~= "number" or f < 1 or l < f then
      err = common.invalid("opts.first", "first and last must be line numbers with first <= last")
    end
  end
  if err then
    return task.failed(err)
  end
  local args = { "blame", "--porcelain" }
  if opts.first then
    vim.list_extend(args, { "-L", ("%d,%d"):format(opts.first, opts.last) })
  end
  local stdin
  if opts.rev then
    table.insert(args, opts.rev)
  elseif opts.contents then
    vim.list_extend(args, { "--contents", "-" })
    stdin = opts.contents
  end
  return common.git(root, common.with_paths(args, { path }), { stdin = stdin }, function(res)
    return parse.parse(res.stdout)
  end)
end

return M
