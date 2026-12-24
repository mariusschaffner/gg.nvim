--- Merging: start a merge, and which paths a merge would leave in conflict
--- without doing it.
---
--- Like `gg.git.rebase`, a stop on a conflict is not an error: `start`
--- resolves with `{ stopped = true, ... }` and the merge is in progress,
--- which `gg.git.operation` continues or aborts. git never opens an editor.
local common = require("gg.git.resources.common")
local errors = require("gg.core.errors")
local operation = require("gg.git.resources.operation")
local parse = require("gg.git.parse.unmerged")
local runner = require("gg.git.runner")
local task = require("gg.core.task")
local version = require("gg.git.version")

local M = {}

--- The oldest git that can merge without a working tree (`conflicts`).
M.CONFLICTS_MIN = "2.38"

local FF = { auto = "--ff", no = "--no-ff", only = "--ff-only" }

---@class gg.git.MergeOpts
---@field rev string what to merge into the current branch
---@field ff? "auto"|"no"|"only" fast-forward when possible (default), never, or nothing else

--- Merge `opts.rev` into the current branch, with git's message. Resolves
--- with `{ done = true }` (also when there was nothing to merge), or with
--- `{ stopped = true, conflict, message, state }` when git stopped. Fails
--- with `conflict` when an operation is already in progress, local changes
--- would be overwritten, or `ff = "only"` cannot fast-forward.
---@param root string
---@param opts gg.git.MergeOpts
---@return gg.Task resolves with gg.git.OperationResult
function M.start(root, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("opts.rev", opts.rev))
  if not err and opts.ff ~= nil and not FF[opts.ff] then
    err = common.invalid("opts.ff", 'must be "auto", "no" or "only"')
  end
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local before, berr = operation.state(root):await()
    if berr then
      return nil, berr
    end
    if before then
      return nil, errors.new("conflict", ("a %s is in progress"):format((before.kind:gsub("_", "-"))), { details = { root = root } })
    end
    local args = { "merge", "--no-edit", FF[opts.ff or "auto"], opts.rev }
    local res, rerr = runner.run(root, args, { write = true, slow = true, ok_codes = { 1 }, conflict_style = common.conflict_style() }):await()
    if not res then
      return nil, rerr
    end
    if res.code == 0 then
      return { done = true }
    end
    local failure = runner.error(args, res)
    local after, aerr = operation.state(root):await()
    if aerr then
      return nil, aerr
    end
    if not after then
      return nil, failure
    end
    return {
      stopped = true,
      conflict = ((res.stdout or "") .. (res.stderr or "")):find("CONFLICT", 1, true) ~= nil,
      message = (failure.message:gsub("^git [%w%-]+: ", "")),
      state = after,
    }
  end)
end

--- The paths that merging `theirs` into `ours` would leave in conflict, as
--- `gg.git.conflict.list` gives them (empty: it merges cleanly). Nothing is
--- checked out: the working tree, the index and the branches stay as they
--- are. Needs git 2.38 (`CONFLICTS_MIN`), else fails with `git`.
---@param root string
---@param ours string a commit
---@param theirs string a commit
---@return gg.Task resolves with gg.git.Conflict[]
function M.conflicts(root, ours, theirs)
  local err = common.first(common.check_root(root), common.check_name("ours", ours), common.check_name("theirs", theirs))
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local v = version.known() or version.check():await()
    if v and version.compare(v, version.parse(M.CONFLICTS_MIN) --[[@as gg.git.Version]]) < 0 then
      return nil, errors.new("git", ("needs git %s or newer (this is %s)"):format(M.CONFLICTS_MIN, v.text), { details = { root = root } })
    end
    local args = { "merge-tree", "--write-tree", "--no-messages", "-z", ours, theirs }
    local res, rerr = runner.run(root, args, { ok_codes = { 1 } }):await()
    if not res then
      return nil, rerr
    end
    -- the merged tree, then the unmerged entries as `ls-files -u -z` prints
    -- them; an unknown commit also exits with 1, but prints no tree
    if not res.stdout:match("^%x+%z") then
      return nil, runner.error(args, res)
    end
    return parse.parse(res.stdout)
  end)
end

return M
