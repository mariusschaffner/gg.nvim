--- Helpers shared by the git resources: argument checks.
local errors = require("gg.core.errors")
local runner = require("gg.git.runner")
local task = require("gg.core.task")
local version = require("gg.git.version")

local M = {}

--- Run git and resolve with `map(result)` (true without `map`).
---@param root string
---@param args string[]
---@param opts? gg.git.RunOpts
---@param map? fun(res: gg.git.Result): any, gg.Error|nil
---@return gg.Task
function M.git(root, args, opts, map)
  return task.run(function()
    local res, err = runner.run(root, args, opts):await()
    if not res then
      return nil, err
    end
    if map then
      return map(res)
    end
    return true
  end)
end

--- A validation error for `key`.
---@param key string
---@param message string
---@return gg.Error
function M.invalid(key, message)
  return errors.new("validation", ("%s: %s"):format(key, message), { details = { key = key } })
end

--- Check the repository root (a directory path; see `gg.git.repo.root`).
---@param root any
---@return gg.Error|nil
function M.check_root(root)
  if type(root) ~= "string" or root == "" then
    return M.invalid("root", "must be the repository's directory (gg.git.repo.root)")
  end
  return nil
end

--- Check a ref, branch or remote name: a non-empty string that git cannot
--- read as an option.
---@param key string
---@param v any
---@param optional? boolean nil is allowed
---@return gg.Error|nil
function M.check_name(key, v, optional)
  if v == nil and optional then
    return nil
  end
  if type(v) ~= "string" or v == "" or v:sub(1, 1) == "-" or v:find("%s") then
    return M.invalid(key, ("not a valid name: %s"):format(vim.inspect(v)))
  end
  return nil
end

--- Check a list of paths (relative to the root); nil is allowed when `optional`.
---@param paths any
---@param optional? boolean
---@return gg.Error|nil
function M.check_paths(paths, optional)
  if paths == nil and optional then
    return nil
  end
  if type(paths) ~= "table" or #paths == 0 then
    return M.invalid("paths", "must be a non-empty list of paths")
  end
  for _, p in ipairs(paths) do
    if type(p) ~= "string" or p == "" then
      return M.invalid("paths", "every path must be a non-empty string")
    end
  end
  return nil
end

--- The first error of several checks.
---@param ... gg.Error|nil
---@return gg.Error|nil
function M.first(...)
  for i = 1, select("#", ...) do
    local e = select(i, ...)
    if e then
      return e
    end
  end
  return nil
end

--- The conflict style gg asks git for when a command can leave conflicts:
--- "zdiff3" from git 2.35 on, else "diff3" (both write the base part of a
--- conflict). Inside a task: asks git for its version once.
---@return "zdiff3"|"diff3"
function M.conflict_style()
  local v = version.known()
  if not v then
    v = version.check():await()
  end
  if v and version.compare(v, version.parse("2.35") --[[@as gg.git.Version]]) >= 0 then
    return "zdiff3"
  end
  return "diff3"
end

--- Append `-- paths` to `args` (nothing when paths is nil).
---@param args string[]
---@param paths string[]|nil
---@return string[] args
function M.with_paths(args, paths)
  if paths then
    table.insert(args, "--")
    vim.list_extend(args, paths)
  end
  return args
end

return M
