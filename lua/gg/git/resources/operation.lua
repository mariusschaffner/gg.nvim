--- The operation in progress, whatever it is: a rebase, a merge, a
--- cherry-pick or a revert that stopped (on a conflict, or `--no-commit`),
--- and one way to go on with it: `continue`, `skip` and `abort` run the
--- right git command for the kind.
---
--- Like `gg.git.rebase`, a stop is not an error: `continue` and `skip`
--- resolve with `{ stopped = true, ... }` while the operation stays in
--- progress, and with `{ done = true }` once it is over. git never opens an
--- editor: continuing keeps the message git prepared.
local common = require("gg.git.resources.common")
local errors = require("gg.core.errors")
local log = require("gg.git.resources.log")
local parse = require("gg.git.parse.operation")
local rebase = require("gg.git.resources.rebase")
local repo = require("gg.git.resources.repo")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

--- The commits of a merge read at most (`incoming`).
M.INCOMING = 50

---@class gg.git.Operation the operation in progress
---@field kind gg.git.OperationKind
---@field branch string|nil the current branch (nil: detached); for a rebase, the branch being rebased
---@field rebase gg.git.RebaseState|nil kind "rebase": its state
---@field heads string[] merge: the commits being merged
---@field name string|nil merge: what is merged ("topic", "origin/main"), when the message says
---@field message string|nil the first line of the message git prepared (merge, cherry-pick, revert)
---@field incoming gg.git.Commit[] merge: the commits it brings in, newest first (at most `INCOMING`)
---@field incoming_total integer merge: how many commits it brings in
---@field current gg.git.OperationStep|nil cherry-pick/revert: the commit git stopped at (with its subject)
---@field todo gg.git.OperationStep[] cherry-pick/revert: the commits still to do after `current`
---@field done integer cherry-pick/revert: the commits of the series already done
---@field total integer cherry-pick/revert: done + current + todo

---@class gg.git.OperationResult what `continue` or `skip` came to
---@field done boolean|nil the operation is over
---@field stopped boolean|nil it stopped again and is still in progress
---@field conflict boolean|nil it stopped on a conflict
---@field message string|nil git's reason for stopping
---@field state gg.git.Operation|nil the operation, when it stopped

-- the git command of each kind
local COMMAND = { merge = "merge", cherry_pick = "cherry-pick", revert = "revert", rebase = "rebase" }

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

local function out(root, args)
  local res, err = runner.run(root, args):await()
  return res and res.stdout or nil, err
end

-- the merge, cherry-pick or revert from the files (no rebase), completed
-- with what only git can say (commits, counts, subjects); inside a task
local function read_state(root, gd)
  local p = parse.state({
    HEAD = read(gd .. "/HEAD"),
    MERGE_HEAD = read(gd .. "/MERGE_HEAD"),
    MERGE_MSG = read(gd .. "/MERGE_MSG"),
    CHERRY_PICK_HEAD = read(gd .. "/CHERRY_PICK_HEAD"),
    REVERT_HEAD = read(gd .. "/REVERT_HEAD"),
    sequencer_todo = read(gd .. "/sequencer/todo"),
    sequencer_head = read(gd .. "/sequencer/head"),
  })
  if not p then
    return false
  end
  ---@type gg.git.Operation
  local op = {
    kind = p.kind,
    branch = p.branch,
    heads = p.heads,
    name = p.name,
    message = p.message,
    incoming = {},
    incoming_total = 0,
    current = p.current,
    todo = p.todo,
    done = 0,
    total = 0,
  }
  if p.kind == "merge" then
    local head = p.heads[1]
    if head then
      local page = log.list(root, { rev = "HEAD.." .. head, per_page = M.INCOMING }):await()
      op.incoming = page and page.items or {}
      local n = out(root, { "rev-list", "--count", "HEAD.." .. head })
      op.incoming_total = tonumber(vim.trim(n or "")) or #op.incoming
    end
    return op
  end
  if p.sequence_head and p.sequence_head ~= "" then
    local n = out(root, { "rev-list", "--count", p.sequence_head .. "..HEAD" })
    op.done = tonumber(vim.trim(n or "")) or 0
  end
  if op.current and not op.current.subject then
    local c = log.get(root, op.current.sha):await()
    op.current.subject = c and c.subject or nil
  end
  op.total = op.done + (op.current and 1 or 0) + #op.todo
  return op
end

-- any operation in progress (a rebase first); inside a task
local function current(root, gd)
  local st, err = rebase.state(root):await()
  if err then
    return nil, err
  end
  if st then
    return { kind = "rebase", branch = st.branch, rebase = st, heads = {}, incoming = {}, incoming_total = 0, todo = {}, done = 0, total = 0 }
  end
  return read_state(root, gd)
end

--- The operation in progress, or false when there is none.
---@param root string
---@return gg.Task resolves with gg.git.Operation|false
function M.state(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local gd, gerr = repo.git_dir(root):await()
    if not gd then
      return nil, gerr
    end
    return current(root, gd)
  end)
end

local function none(root)
  return errors.new("not_found", "nothing in progress (no rebase, merge, cherry-pick or revert)", { details = { root = root } })
end

-- a rebase result in this module's terms
local function from_rebase(root, res)
  if res.stopped then
    local st = res.state
    return {
      stopped = true,
      conflict = res.conflict,
      message = res.message,
      state = st and { kind = "rebase", branch = st.branch, rebase = st, heads = {}, incoming = {}, incoming_total = 0, todo = {}, done = 0, total = 0 } or nil,
    }
  end
  return res
end

-- run `git <kind> <flag>` and read what came of it
local function step(root, flag, skip)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local gd, gerr = repo.git_dir(root):await()
    if not gd then
      return nil, gerr
    end
    local op, oerr = current(root, gd)
    if oerr then
      return nil, oerr
    end
    if not op then
      return nil, none(root)
    end
    if op.kind == "rebase" then
      local res, rerr = (skip and rebase.skip(root) or rebase.continue(root)):await()
      if not res then
        return nil, rerr
      end
      return from_rebase(root, res)
    end
    if skip and op.kind == "merge" then
      return nil, errors.new("validation", "a merge cannot be skipped: abort it instead", { details = { root = root } })
    end
    local args = { COMMAND[op.kind], flag }
    local res, rerr = runner.run(root, args, { write = true, slow = true, ok_codes = { 1 }, env = { GIT_EDITOR = "true" }, conflict_style = common.conflict_style() }):await()
    if not res then
      return nil, rerr
    end
    local after, aerr = current(root, gd)
    if aerr then
      return nil, aerr
    end
    if after then
      local text = (res.stderr or "") .. "\n" .. (res.stdout or "")
      local conflict = text:find("CONFLICT", 1, true) ~= nil or text:find("could not apply", 1, true) ~= nil
        or text:find("could not revert", 1, true) ~= nil or text:find("after resolving the conflicts", 1, true) ~= nil
      local message = res.code ~= 0 and (runner.error(args, res).message:gsub("^git [%w%-]+: ", "")) or nil
      return { stopped = true, conflict = conflict, message = message, state = after }
    end
    if res.code ~= 0 then
      return nil, runner.error(args, res)
    end
    return { done = true }
  end)
end

--- Go on with the operation in progress once its conflicts are resolved
--- and staged: `rebase`, `merge`, `cherry-pick` or `revert --continue`.
--- The message git prepared is kept (no editor). Fails with `not_found`
--- when nothing is in progress.
---@param root string
---@return gg.Task resolves with gg.git.OperationResult
function M.continue(root)
  return step(root, "--continue", false)
end

--- Leave out the commit the operation stopped at and go on (a rebase, a
--- cherry-pick or a revert; a merge fails with `validation`).
---@param root string
---@return gg.Task resolves with gg.git.OperationResult
function M.skip(root)
  return step(root, "--skip", true)
end

--- Stop the operation in progress: the branch goes back to where it was
--- before it started.
---@param root string
---@return gg.Task resolves with true
function M.abort(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local gd, gerr = repo.git_dir(root):await()
    if not gd then
      return nil, gerr
    end
    local op, oerr = current(root, gd)
    if oerr then
      return nil, oerr
    end
    if not op then
      return nil, none(root)
    end
    if op.kind == "rebase" then
      return rebase.abort(root):await()
    end
    local _, rerr = runner.run(root, { COMMAND[op.kind], "--abort" }, { write = true, slow = true }):await()
    if rerr then
      return nil, rerr
    end
    return true
  end)
end

return M
