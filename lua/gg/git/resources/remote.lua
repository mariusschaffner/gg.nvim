--- Fetch, pull and push.
---
--- These never prompt: git runs without a terminal (see `gg.git.runner`), so
--- missing credentials fail with an `auth` error. Configure a credential
--- helper or an ssh agent. They use `remote_timeout` (default: no limit).
local common = require("gg.git.resources.common")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

---@class gg.git.RemoteOpts
---@field remote string|nil default "origin" (for fetch: the upstream's remote, see `git fetch`)
---@field on_progress fun(line: string)|nil git's progress lines, as they come

local function run(root, args, opts)
  if opts.on_progress then
    table.insert(args, 2, "--progress")
  end
  if args[1] ~= "pull" then
    return common.git(root, args, { remote = true, on_stderr = opts.on_progress })
  end
  -- a pull can leave conflicts
  return task.run(function()
    local _, err = runner.run(root, args, { remote = true, on_stderr = opts.on_progress, conflict_style = common.conflict_style() }):await()
    if err then
      return nil, err
    end
    return true
  end)
end

-- refspecs: a non-empty list of `[+]src[:dst]`, none that looks like an option
local function check_refspecs(refspecs)
  if refspecs == nil then
    return nil
  end
  if type(refspecs) ~= "table" or #refspecs == 0 then
    return common.invalid("opts.refspecs", "must be a non-empty list of refspecs")
  end
  for _, r in ipairs(refspecs) do
    if type(r) ~= "string" or r == "" or r:sub(1, 1) == "-" or r:find("%s") then
      return common.invalid("opts.refspecs", ("not a valid refspec: %s"):format(vim.inspect(r)))
    end
  end
  return nil
end

--- Fetch from a remote, or from every remote with `opts.all`.
--- `opts.refspecs` fetches only those (`[+]src[:dst]`, e.g.
--- `merge-requests/7/head:mr-7`) from `opts.remote` (default "origin");
--- it cannot be combined with `opts.all`.
---@param root string
---@param opts? gg.git.RemoteOpts|{ all?: boolean, prune?: boolean, refspecs?: string[] }
---@return gg.Task resolves with true
function M.fetch(root, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("opts.remote", opts.remote, true), check_refspecs(opts.refspecs))
  if not err and opts.refspecs and opts.all then
    err = common.invalid("opts.refspecs", "cannot be combined with opts.all")
  end
  if err then
    return task.failed(err)
  end
  local args = { "fetch" }
  if opts.prune then
    table.insert(args, "--prune")
  end
  if opts.all then
    table.insert(args, "--all")
  elseif opts.refspecs then
    table.insert(args, opts.remote or "origin")
    vim.list_extend(args, opts.refspecs)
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
--- this repository last saw it; a sha instead of true: only if it is at
--- that sha (`--force-with-lease=<branch>:<sha>`, needs `opts.branch`). A
--- rejected push fails with `conflict`.
---@param root string
---@param opts? gg.git.RemoteOpts|{ branch?: string, set_upstream?: boolean, force_with_lease?: boolean|string }
---@return gg.Task resolves with true
function M.push(root, opts)
  opts = opts or {}
  local remote = opts.remote or "origin"
  local err = common.first(common.check_root(root), common.check_name("opts.remote", remote), common.check_name("opts.branch", opts.branch, true))
  local lease = opts.force_with_lease
  if not err and type(lease) == "string" and (not lease:match("^%x+$") or not opts.branch) then
    err = common.invalid("opts.force_with_lease", "must be true or a commit sha (with opts.branch)")
  end
  if err then
    return task.failed(err)
  end
  local args = { "push" }
  if opts.set_upstream then
    table.insert(args, "-u")
  end
  if type(lease) == "string" then
    table.insert(args, ("--force-with-lease=%s:%s"):format(opts.branch, lease))
  elseif lease then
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
