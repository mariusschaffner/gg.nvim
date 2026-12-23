--- Fetch, pull and push from the git screens: a notice when they start,
--- git's last progress line while they run (echoed, at most every
--- `PROGRESS_MS`, not kept in the message history) and the result.
---
--- A push of a branch without an upstream pushes to `origin` with `-u`;
--- without an `origin` it asks which remote. A branch that has diverged
--- from its upstream (after a rebase) is force-pushed after asking, and
--- only if the upstream is still where it was last fetched.
local keymap = require("gg.ui.lib.keymap")
local act = require("gg.ui.git.act")
local confirm = require("gg.ui.components.confirm")
local git = require("gg.git")

local M = {}

M.PROGRESS_MS = 200

---@class gg.ui.git.RemoteCtx
---@field root string
---@field stack? gg.ui.Stack told `changed("git")` after a success
---@field alive? fun(): boolean

--- A progress callback that echoes git's progress lines, at most every
--- `PROGRESS_MS`, prefixed with `what`.
---@param what string
---@return fun(line: string)
function M.progress(what)
  local last = 0
  return function(l)
    local now = vim.uv.now()
    if now - last < M.PROGRESS_MS then
      return
    end
    last = now
    vim.schedule(function()
      pcall(vim.api.nvim_echo, { { ("gg.ui: %s: %s"):format(what, l) } }, false, {})
    end)
  end
end

local function run(ctx, what, busy, success, start, done)
  return act.run({
    what = what,
    busy = busy,
    success = success,
    stack = ctx.stack,
    alive = ctx.alive,
    task = start,
    done = done,
  })
end

--- `git fetch` of the upstream's remote (every remote with `opts.all`).
---@param ctx gg.ui.git.RemoteCtx
---@param opts? { all?: boolean, prune?: boolean }
---@param done? fun(ok: boolean)
---@return gg.Task
function M.fetch(ctx, opts, done)
  opts = opts or {}
  return run(ctx, "Fetch", "Fetching…", "Fetched", function()
    return git.remote.fetch(ctx.root, { all = opts.all, prune = opts.prune, on_progress = M.progress("fetch") })
  end, function(_, err)
    if done then
      done(err == nil)
    end
  end)
end

--- `git pull --ff-only` of the current branch's upstream.
---@param ctx gg.ui.git.RemoteCtx
---@param done? fun(ok: boolean)
---@return gg.Task
function M.pull(ctx, done)
  return run(ctx, "Pull", "Pulling…", "Pulled", function()
    return git.remote.pull(ctx.root, { on_progress = M.progress("pull") })
  end, function(_, err)
    if done then
      done(err == nil)
    end
  end)
end

--- Push `branch` (with `-u` when `set_upstream`).
---@param ctx gg.ui.git.RemoteCtx
---@param branch string
---@param remote string
---@param set_upstream boolean
---@param done? fun(ok: boolean)
---@return gg.Task
function M.push_to(ctx, branch, remote, set_upstream, done)
  return run(ctx, "Push", ("Pushing %s to %s…"):format(branch, remote), ("Pushed %s to %s"):format(branch, remote), function()
    return git.remote.push(ctx.root, { remote = remote, branch = branch, set_upstream = set_upstream, on_progress = M.progress("push") })
  end, function(_, err)
    if done then
      done(err == nil)
    end
  end)
end

--- Force-push `branch` to `remote`/`remote_branch`, only if it is still at
--- `expect` (the upstream as last fetched).
---@param ctx gg.ui.git.RemoteCtx
---@param branch string
---@param remote string
---@param upstream string e.g. "origin/topic"
---@param expect string the upstream's sha
---@param done? fun(ok: boolean)
---@return gg.Task
function M.force_push(ctx, branch, remote, upstream, expect, done)
  act.notice(("Force-pushing %s to %s…"):format(branch, remote))
  local t = git.remote.push(ctx.root, { remote = remote, branch = branch, force_with_lease = expect, on_progress = M.progress("push") })
  t:on_done(function(_, err)
    if ctx.alive and not ctx.alive() then
      return
    end
    if err then
      if err.kind == "conflict" then
        local key = keymap.first(require("gg.ui.config").get().keymaps.git_fetch) or "f"
        act.refuse(("%s changed since the last fetch: [%s] fetch and look first"):format(upstream, key))
      else
        act.refuse(act.failure("Push", err))
      end
    else
      if ctx.stack then
        ctx.stack:changed(act.CHANGED)
      end
      act.notice(("Force-pushed %s to %s"):format(branch, remote))
    end
    if done then
      done(err == nil)
    end
  end)
  return t
end

--- Push the current branch: to its upstream, or with `-u` to `origin` (the
--- user picks the remote when there is no `origin`).
---@param ctx gg.ui.git.RemoteCtx
---@param branch gg.git.StatusBranch|nil the status's branch (nil: read it)
---@param done? fun(ok: boolean)
function M.push(ctx, branch, done)
  local function with(b)
    if not b or b.detached or not b.head then
      return act.refuse("HEAD is detached: switch to a branch to push")
    end
    if not b.oid then
      return act.refuse("Nothing to push: the branch has no commits yet")
    end
    if b.upstream then
      local remote = b.upstream:match("^([^/]+)/") or "origin"
      if (b.ahead or 0) > 0 and (b.behind or 0) > 0 then
        return git.log.get(ctx.root, b.upstream):on_done(function(up, err)
          if ctx.alive and not ctx.alive() then
            return
          end
          if err then
            return act.refuse(act.failure("Push", err))
          end
          confirm.ask(("%s has diverged from %s (↑%d ↓%d). Force push? Only if %s is still at %s"):format(
            b.head, b.upstream, b.ahead, b.behind, b.upstream, up.short_sha
          ), function()
            M.force_push(ctx, b.head, remote, b.upstream, up.sha, done)
          end)
        end)
      end
      return M.push_to(ctx, b.head, remote, false, done)
    end
    git.repo.remotes(ctx.root):on_done(function(remotes, err)
      if ctx.alive and not ctx.alive() then
        return
      end
      if err then
        return act.refuse(act.failure("Push", err))
      end
      local names = vim.tbl_map(function(r)
        return r.name
      end, remotes or {})
      if vim.tbl_contains(names, "origin") then
        return M.push_to(ctx, b.head, "origin", true, done)
      end
      if #names == 0 then
        return act.refuse("No remote to push to: add one with `git remote add`")
      end
      confirm.select(names, { prompt = ("Push %s to which remote?"):format(b.head) }, function(choice)
        if choice then
          M.push_to(ctx, b.head, choice, true, done)
        end
      end)
    end)
  end
  if branch then
    return with(branch)
  end
  git.status.get(ctx.root, { untracked = "no" }):on_done(function(s, err)
    if err then
      return act.refuse(act.failure("Push", err))
    end
    with(s.branch)
  end)
end

return M
