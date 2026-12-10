--- Stashes: list, push, apply, pop, drop.
local common = require("gg.git.resources.common")
local parse = require("gg.git.parse.stash")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

local function check_index(index)
  if type(index) ~= "number" or index < 0 or math.floor(index) ~= index then
    return common.invalid("index", "must be an integer >= 0 (0 = the newest stash)")
  end
  return nil
end

--- Every stash, newest first.
---@param root string
---@return gg.Task resolves with gg.git.Stash[]
function M.list(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return common.git(root, { "stash", "list", "-z", "--format=" .. parse.FORMAT }, nil, function(res)
    return parse.parse(res.stdout)
  end)
end

--- Stash the changes (`git stash push`). Resolves with false when there was
--- nothing to stash.
---@param root string
---@param opts? { message?: string, include_untracked?: boolean, keep_index?: boolean, paths?: string[] }
---@return gg.Task resolves with boolean
function M.push(root, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_paths(opts.paths, true))
  if not err and opts.message ~= nil and type(opts.message) ~= "string" then
    err = common.invalid("opts.message", "must be a string")
  end
  if err then
    return task.failed(err)
  end
  local args = { "stash", "push" }
  if opts.message and opts.message ~= "" then
    vim.list_extend(args, { "-m", opts.message })
  end
  if opts.include_untracked then
    table.insert(args, "--include-untracked")
  end
  if opts.keep_index then
    table.insert(args, "--keep-index")
  end
  return common.git(root, common.with_paths(args, opts.paths), { write = true }, function(res)
    return not res.stdout:find("No local changes to save", 1, true)
  end)
end

local function by_index(sub, extra)
  return function(root, index, opts)
    opts = opts or {}
    local err = common.first(common.check_root(root), check_index(index))
    if err then
      return task.failed(err)
    end
    local args = { "stash", sub }
    if extra and opts.restore_index then
      table.insert(args, "--index")
    end
    table.insert(args, ("stash@{%d}"):format(index))
    if not extra then
      return common.git(root, args, { write = true })
    end
    -- apply and pop can leave conflicts
    return task.run(function()
      local _, rerr = runner.run(root, args, { write = true, conflict_style = common.conflict_style() }):await()
      if rerr then
        return nil, rerr
      end
      return true
    end)
  end
end

--- Apply a stash and keep it. With `opts.restore_index` the staged changes
--- are staged again. A stash that does not apply cleanly fails with
--- `conflict` (the conflicts are left in the working tree).
---@type fun(root: string, index: integer, opts?: { restore_index?: boolean }): gg.Task
M.apply = by_index("apply", true)

--- Apply a stash and drop it (kept when it does not apply cleanly).
---@type fun(root: string, index: integer, opts?: { restore_index?: boolean }): gg.Task
M.pop = by_index("pop", true)

--- Drop a stash.
---@type fun(root: string, index: integer): gg.Task
M.drop = by_index("drop", false)

return M
