--- Fetch, pull and push.
---
--- These never prompt: git runs without a terminal (see `gg.git.runner`), so
--- missing credentials fail with an `auth` error. Configure a credential
--- helper or an ssh agent. They use `remote_timeout` (default: no limit).
local common = require("gg.git.resources.common")
local task = require("gg.core.task")

local M = {}

---@class gg.git.RemoteOpts
---@field remote string|nil default "origin" (for fetch: the upstream's remote, see `git fetch`)
---@field on_progress fun(line: string)|nil git's progress lines, as they come

local function run(root, args, opts)
  if opts.on_progress then
    table.insert(args, 2, "--progress")
  end
  return common.git(root, args, { remote = true, on_stderr = opts.on_progress })
end

--- Fetch from a remote, or from every remote with `opts.all`.
---@param root string
---@param opts? gg.git.RemoteOpts|{ all?: boolean, prune?: boolean }
---@return gg.Task resolves with true
function M.fetch(root, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("opts.remote", opts.remote, true))
  if err then
    return task.failed(err)
  end
  local args = { "fetch" }
  if opts.prune then
    table.insert(args, "--prune")
  end
  if opts.all then
    table.insert(args, "--all")
  elseif opts.remote then
    table.insert(args, opts.remote)
  end
  return run(root, args, opts)
end

--- Pull the current branch's upstream (or `opts.remote` `opts.branch`).
--- Fast-forward only unless `opts.rebase` (rebase) or `opts.merge` (merge
--- commit, without an editor). A pull that cannot fast-forward fails with
--- `conflict`.
---@param root string
---@param opts? gg.git.RemoteOpts|{ branch?: string, rebase?: boolean, merge?: boolean }
---@return gg.Task resolves with true
function M.pull(root, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("opts.remote", opts.remote, true), common.check_name("opts.branch", opts.branch, true))
  if not err and opts.branch and not opts.remote then
    err = common.invalid("opts.branch", "needs opts.remote")
  end
  if err then
    return task.failed(err)
  end
  local args = { "pull" }
  if opts.rebase then
    table.insert(args, "--rebase")
  elseif opts.merge then
    vim.list_extend(args, { "--no-rebase", "--no-edit" })
  else
    table.insert(args, "--ff-only")
  end
  if opts.remote then
    table.insert(args, opts.remote)
  end
  if opts.branch then
    table.insert(args, opts.branch)
  end
  return run(root, args, opts)
end

--- Push a branch (default: the current one) to `opts.remote` (default
--- "origin"). `opts.set_upstream` makes it the branch's upstream (`-u`);
--- `opts.force_with_lease` overwrites the remote branch only if it is where
--- this repository last saw it. A rejected push fails with `conflict`.
---@param root string
---@param opts? gg.git.RemoteOpts|{ branch?: string, set_upstream?: boolean, force_with_lease?: boolean }
---@return gg.Task resolves with true
function M.push(root, opts)
  opts = opts or {}
  local remote = opts.remote or "origin"
  local err = common.first(common.check_root(root), common.check_name("opts.remote", remote), common.check_name("opts.branch", opts.branch, true))
  if err then
    return task.failed(err)
  end
  local args = { "push" }
  if opts.set_upstream then
    table.insert(args, "-u")
  end
  if opts.force_with_lease then
    table.insert(args, "--force-with-lease")
  end
  table.insert(args, remote)
  table.insert(args, opts.branch or "HEAD")
  return run(root, args, opts)
end

--- Delete a branch on a remote (`git push <remote> --delete <branch>`).
---@param root string
---@param branch string
---@param opts? gg.git.RemoteOpts
---@return gg.Task resolves with true
function M.delete_branch(root, branch, opts)
  opts = opts or {}
  local remote = opts.remote or "origin"
  local err = common.first(common.check_root(root), common.check_name("opts.remote", remote), common.check_name("branch", branch))
  if err then
    return task.failed(err)
  end
  return run(root, { "push", remote, "--delete", branch }, opts)
end

return M
