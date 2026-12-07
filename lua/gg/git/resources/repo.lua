--- The repository: its root, git directory, HEAD and remotes.
local common = require("gg.git.resources.common")
local remotes = require("gg.git.parse.remotes")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

---@class gg.git.Head
---@field sha string|nil the commit HEAD points to; nil before the first commit
---@field branch string|nil the branch; nil when detached
---@field detached boolean
---@field unborn boolean the branch has no commit yet

--- The top-level directory of the working tree that contains `path` (a
--- directory or a file; default: the current directory). Every other call
--- takes this root. Fails with `not_a_repo` outside a working tree.
---@param path? string
---@return gg.Task resolves with string (normalized, forward slashes)
function M.root(path)
  path = path or vim.fn.getcwd()
  if type(path) ~= "string" or path == "" then
    return task.failed(common.invalid("path", "must be a path"))
  end
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type ~= "directory" then
    path = vim.fs.dirname(path)
  end
  return task.run(function()
    local res, err = runner.run(path, { "rev-parse", "--show-toplevel" }):await()
    if not res then
      return nil, err
    end
    return vim.fs.normalize(vim.trim(res.stdout))
  end)
end

--- The absolute path of the repository's git directory (`.git`, or the
--- worktree's git directory).
---@param root string
---@return gg.Task resolves with string
function M.git_dir(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local res, rerr = runner.run(root, { "rev-parse", "--absolute-git-dir" }):await()
    if not res then
      return nil, rerr
    end
    return vim.fs.normalize(vim.trim(res.stdout))
  end)
end

--- Where HEAD is: its commit and branch.
---@param root string
---@return gg.Task resolves with gg.git.Head
function M.head(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local res, rerr = task
      .all({
        runner.run(root, { "rev-parse", "--verify", "--quiet", "HEAD" }, { ok_codes = { 1 } }),
        runner.run(root, { "symbolic-ref", "--quiet", "--short", "HEAD" }, { ok_codes = { 1 } }),
      })
      :await()
    if not res then
      return nil, rerr
    end
    local sha = res[1].code == 0 and vim.trim(res[1].stdout) or nil
    local branch = res[2].code == 0 and vim.trim(res[2].stdout) or nil
    return { sha = sha, branch = branch, detached = branch == nil, unborn = sha == nil and branch ~= nil }
  end)
end

--- The configured remotes with their fetch and push URLs.
---@param root string
---@return gg.Task resolves with gg.git.Remote[]
function M.remotes(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local res, rerr = runner.run(root, { "remote", "-v" }):await()
    if not res then
      return nil, rerr
    end
    return remotes.parse(res.stdout)
  end)
end

--- The URL of a remote (`git remote get-url <name>`). Fails with
--- `not_found` when there is no such remote.
---@param root string
---@param name? string default "origin"
---@return gg.Task resolves with string
function M.remote_url(root, name)
  name = name or "origin"
  local err = common.first(common.check_root(root), common.check_name("name", name))
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local res, rerr = runner.run(root, { "remote", "get-url", name }):await()
    if not res then
      return nil, rerr
    end
    return vim.trim(res.stdout)
  end)
end

return M
