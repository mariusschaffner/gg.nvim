--- gg.ui.git.operation: the operation in progress (a rebase, a merge, a
--- cherry-pick or a revert that stopped), from the git screens and from
--- `:GG continue|skip|abort`.
---
--- The same three actions for every kind: continue once the conflicts are
--- resolved (refused while files are in conflict), skip the commit it
--- stopped at (asks; not for a merge), abort (asks). The status shows the
--- operation's section (`gg.ui.git.operation.progress`).
local act = require("gg.ui.git.act")
local confirm = require("gg.ui.components.confirm")
local git = require("gg.git")
local picker = require("gg.ui.components.picker")
local progress = require("gg.ui.git.operation.progress")

local M = {}

local function alive(ctx)
  return not ctx.alive or ctx.alive()
end

local function key(ctx, name)
  return ctx.cfg and picker.first_key(ctx.cfg.keymaps[name]) or nil
end

local function noun(op)
  return op and progress.NOUN[op.kind] or "operation"
end

--- The handler of a step's result (`continue`, `skip`, or a rebase gg
--- started): the notice, the screens told, the screen it ran from reloaded.
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean, reload?: fun() }
---@param what string capitalised, for a failure: "Continue"
---@param done_msg string the notice when the operation is over
---@return fun(res: gg.git.OperationResult|nil, err: gg.Error|nil)
function M.finish(ctx, what, done_msg)
  return function(res, err)
    if not alive(ctx) then
      return
    end
    if err then
      return act.refuse(act.failure(what, err))
    end
    if ctx.stack then
      ctx.stack:changed(act.CHANGED)
    end
    act.reload(ctx)
    if res and res.stopped then
      return act.notice(progress.stop_notice(res, key(ctx, "git_commit")))
    end
    act.notice(done_msg)
  end
end

--- Continue the operation in progress (refused while files are in
--- conflict).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean, reload?: fun() }
---@param op gg.git.Operation the operation in progress
---@param conflicts? integer the conflicted files the caller knows of
---@return gg.Task|nil
function M.continue(ctx, op, conflicts)
  if conflicts and conflicts > 0 then
    act.refuse(("Resolve %d conflicted %s first ([%s] marks it resolved)"):format(conflicts, conflicts == 1 and "file" or "files", key(ctx, "git_stage") or "s"))
    return nil
  end
  act.notice(("Continuing the %s…"):format(noun(op)))
  return git.operation.continue(ctx.root):on_done(M.finish(ctx, "Continue", progress.done_notice(op.kind)))
end

--- Skip the commit the operation stopped at (asks first). A merge has
--- nothing to skip: refused.
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean, reload?: fun() }
---@param op gg.git.Operation
function M.skip(ctx, op)
  if op.kind == "merge" then
    return act.refuse(("A merge has nothing to skip · [%s] aborts it"):format(key(ctx, "git_discard") or "x"))
  end
  local what = progress.at(op) or "the current commit"
  confirm.ask(("Skip %s? Its changes are lost"):format(what), function()
    git.operation.skip(ctx.root):on_done(M.finish(ctx, "Skip", progress.done_notice(op.kind)))
  end)
end

--- Abort the operation in progress (asks first): the branch goes back to
--- where it was before.
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean, reload?: fun() }
---@param op gg.git.Operation
function M.abort(ctx, op)
  local back = ""
  local st = op.rebase
  if st and st.orig_head then
    back = (" %s goes back to %s"):format(st.branch or "HEAD", st.orig_head:sub(1, 7))
  elseif op.branch then
    back = (" %s goes back to where it was"):format(op.branch)
  end
  local n = noun(op)
  confirm.ask(("Abort the %s?%s"):format(n, back), function()
    act.run({
      what = "Abort",
      stack = ctx.stack,
      alive = ctx.alive,
      done = function(_, err)
        if not err then
          act.reload(ctx)
        end
      end,
      task = function()
        return git.operation.abort(ctx.root)
      end,
      success = n:sub(1, 1):upper() .. n:sub(2) .. " aborted",
    })
  end)
end

--- `:GG continue|skip|abort` (and `:GG rebase continue|skip|abort`): the
--- action on whatever is in progress in repository `ctx.root`.
---@param ctx gg.ui.git.Ctx|{ root: string, cfg: gg.ui.Config }
---@param word "continue"|"skip"|"abort"
---@return gg.Task
function M.command(ctx, word)
  local t = git.task.run(function()
    local res, err = git.task.all({ git.operation.state(ctx.root), git.status.get(ctx.root, { untracked = "no" }) }):await()
    if not res then
      return nil, err
    end
    local conflicts = 0
    for _, e in ipairs(res[2].entries) do
      if e.conflicted then
        conflicts = conflicts + 1
      end
    end
    return { op = res[1], conflicts = conflicts }
  end)
  t:on_done(function(res, err)
    if err then
      return act.refuse(act.failure(word:sub(1, 1):upper() .. word:sub(2), err))
    end
    if not res.op then
      return act.refuse("Nothing in progress (no rebase, merge, cherry-pick or revert)")
    end
    if word == "continue" then
      M.continue(ctx, res.op, res.conflicts)
    elseif word == "skip" then
      M.skip(ctx, res.op)
    else
      M.abort(ctx, res.op)
    end
  end)
  return t
end

return M
