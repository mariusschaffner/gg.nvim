--- Stashes: list, push, apply, pop, drop, branch, rename.
local common = require("gg.git.resources.common")
local errors = require("gg.core.errors")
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
--- nothing to stash. `keep_index` leaves the staged changes in place (they
--- are in the stash too); `staged` stashes only the staged changes (git
--- 2.35); `paths` only those files.
---@param root string
---@param opts? { message?: string, include_untracked?: boolean, keep_index?: boolean, staged?: boolean, paths?: string[] }
---@return gg.Task resolves with boolean
function M.push(root, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_paths(opts.paths, true))
  if not err and opts.message ~= nil and type(opts.message) ~= "string" then
    err = common.invalid("opts.message", "must be a string")
  end
  if not err and opts.staged and (opts.keep_index or opts.include_untracked) then
    err = common.invalid("opts.staged", "cannot be combined with keep_index or include_untracked")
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
  if opts.staged then
    table.insert(args, "--staged")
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

--- A new branch `name` at the commit the stash was made on, with the stash
--- applied there and dropped (`git stash branch`): for a stash that no
--- longer applies cleanly where it is.
---@param root string
---@param name string
---@param index integer
---@return gg.Task
function M.branch(root, name, index)
  local err = common.first(common.check_root(root), common.check_name("name", name), check_index(index))
  if err then
    return task.failed(err)
  end
  return common.git(root, { "stash", "branch", name, ("stash@{%d}"):format(index) }, { write = true })
end

--- Give a stash a new message: the entry is dropped and its commit stored
--- again with the message, as the newest stash.
---@param root string
---@param index integer
---@param message string
---@return gg.Task
function M.rename(root, index, message)
  local err = common.first(common.check_root(root), check_index(index))
  if not err and (type(message) ~= "string" or vim.trim(message) == "") then
    err = common.invalid("message", "must be a non-empty string")
  end
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local res, rerr = runner.run(root, { "rev-parse", "--verify", "-q", ("stash@{%d}"):format(index) }, { ok_codes = { 1, 128 } }):await()
    if not res then
      return nil, rerr
    end
    local sha = vim.trim(res.stdout)
    if res.code ~= 0 or sha == "" then
      return nil, errors.new("not_found", ("no stash@{%d}"):format(index), { details = { index = index } })
    end
    -- git stores no commit that is in the stash list already: drop the
    -- entry first (the commit stays, `sha` holds it), then store it again
    local _, derr = runner.run(root, { "stash", "drop", ("stash@{%d}"):format(index) }, { write = true }):await()
    if derr then
      return nil, derr
    end
    local _, serr = runner.run(root, { "stash", "store", "-m", message, sha }, { write = true }):await()
    if serr then
      return nil, serr
    end
    return true
  end)
end

return M
