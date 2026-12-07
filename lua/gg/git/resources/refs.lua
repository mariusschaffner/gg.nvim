--- Branches and tags: list, create, delete, rename, switch.
local common = require("gg.git.resources.common")
local parse = require("gg.git.parse.refs")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

local NAMESPACES = { branch = "refs/heads", remote = "refs/remotes", tag = "refs/tags" }

--- List refs. Remote `HEAD` aliases (e.g. "origin/HEAD") are left out.
---@param root string
---@param opts? { kinds?: ("branch"|"remote"|"tag")[], sort?: string } kinds default all three; sort is a `for-each-ref --sort` key (default "refname")
---@return gg.Task resolves with gg.git.Ref[]
function M.list(root, opts)
  opts = opts or {}
  local err = common.check_root(root)
  local kinds = opts.kinds or { "branch", "remote", "tag" }
  local namespaces = {}
  for _, k in ipairs(type(kinds) == "table" and kinds or {}) do
    if not NAMESPACES[k] then
      err = err or common.invalid("opts.kinds", ('unknown kind %s (use "branch", "remote", "tag")'):format(vim.inspect(k)))
    end
    table.insert(namespaces, NAMESPACES[k])
  end
  if not err and #namespaces == 0 then
    err = common.invalid("opts.kinds", "must list at least one kind")
  end
  err = err or common.check_name("opts.sort", opts.sort, true)
  if err then
    return task.failed(err)
  end
  local args = { "for-each-ref", "--format=" .. parse.FORMAT, "--sort=" .. (opts.sort or "refname") }
  vim.list_extend(args, namespaces)
  return task.run(function()
    local res, rerr = runner.run(root, args):await()
    if not res then
      return nil, rerr
    end
    local out = {}
    for _, r in ipairs(parse.parse(res.stdout)) do
      if not (r.kind == "remote" and r.symref) then
        table.insert(out, r)
      end
    end
    return out
  end)
end

--- The branch HEAD is on, or false when HEAD is detached.
---@param root string
---@return gg.Task resolves with string|false
function M.current(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local res, rerr = runner.run(root, { "branch", "--show-current" }):await()
    if not res then
      return nil, rerr
    end
    local name = vim.trim(res.stdout)
    return name ~= "" and name or false
  end)
end

--- Create a branch at `opts.start` (default HEAD); with `opts.switch` also
--- switch to it.
---@param root string
---@param name string
---@param opts? { start?: string, switch?: boolean }
---@return gg.Task resolves with true
function M.create(root, name, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("name", name), common.check_name("opts.start", opts.start, true))
  if err then
    return task.failed(err)
  end
  local args = opts.switch and { "switch", "-c", name } or { "branch", name }
  if opts.start then
    table.insert(args, opts.start)
  end
  return common.git(root, args, { write = true, slow = opts.switch })
end

--- Delete a local branch. Without `opts.force` git refuses one that is not
--- merged (a `conflict` error).
---@param root string
---@param name string
---@param opts? { force?: boolean }
---@return gg.Task resolves with true
function M.delete(root, name, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("name", name))
  if err then
    return task.failed(err)
  end
  return common.git(root, { "branch", opts.force and "-D" or "-d", name }, { write = true })
end

--- Rename a local branch.
---@param root string
---@param old string
---@param new string
---@return gg.Task resolves with true
function M.rename(root, old, new)
  local err = common.first(common.check_root(root), common.check_name("old", old), common.check_name("new", new))
  if err then
    return task.failed(err)
  end
  return common.git(root, { "branch", "-m", old, new }, { write = true })
end

--- Switch to a branch (`git switch`). With `opts.track` and a remote branch
--- such as "origin/feature", create the local branch "feature" that tracks
--- it; with `opts.detach`, check out any revision without a branch.
---@param root string
---@param name string
---@param opts? { track?: boolean, detach?: boolean }
---@return gg.Task resolves with true
function M.switch(root, name, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("name", name))
  if err then
    return task.failed(err)
  end
  local args = { "switch" }
  if opts.detach then
    table.insert(args, "--detach")
  elseif opts.track then
    table.insert(args, "--track")
  end
  table.insert(args, name)
  return common.git(root, args, { write = true, slow = true })
end

--- Set (or with `upstream == nil`, unset) the upstream of a local branch.
---@param root string
---@param branch string
---@param upstream string|nil e.g. "origin/main"
---@return gg.Task resolves with true
function M.set_upstream(root, branch, upstream)
  local err = common.first(common.check_root(root), common.check_name("branch", branch), common.check_name("upstream", upstream, true))
  if err then
    return task.failed(err)
  end
  local args = upstream and { "branch", "--set-upstream-to=" .. upstream, branch } or { "branch", "--unset-upstream", branch }
  return common.git(root, args, { write = true })
end

return M
