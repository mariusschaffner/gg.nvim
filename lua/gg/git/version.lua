--- The version of the git executable.
---
--- `check()` runs `git version` (asynchronously) and remembers the result per
--- executable, so `:checkhealth gg`, which is synchronous and never waits for
--- a process, can report the version git last reported.
local config = require("gg.git.config")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

---@class gg.git.Version
---@field major integer
---@field minor integer
---@field patch integer
---@field text string as git printed it, e.g. "2.43.0" or "2.45.1.windows.1"

--- The oldest supported git.
M.MIN = "2.30"

-- executable -> gg.git.Version (a cache of what git reported, not configuration)
local seen = {}

--- Parse `git version` output (or a bare version like "2.30").
---@param s string
---@return gg.git.Version|nil
function M.parse(s)
  if type(s) ~= "string" then
    return nil
  end
  local text = s:match("git version%s+(%S+)") or vim.trim(s)
  local major, minor, patch = text:match("^(%d+)%.(%d+)%.?(%d*)")
  if not major then
    return nil
  end
  return { major = tonumber(major), minor = tonumber(minor), patch = tonumber(patch) or 0, text = text }
end

--- Compare two versions: negative, 0 or positive like `a - b`.
---@param a gg.git.Version
---@param b gg.git.Version
---@return integer
function M.compare(a, b)
  if a.major ~= b.major then
    return a.major - b.major
  end
  if a.minor ~= b.minor then
    return a.minor - b.minor
  end
  return a.patch - b.patch
end

--- True when `v` is at least `M.MIN`.
---@param v gg.git.Version
---@return boolean
function M.supported(v)
  return M.compare(v, M.parse(M.MIN) --[[@as gg.git.Version]]) >= 0
end

--- The version the configured executable last reported, or nil before the
--- first `check()`.
---@return gg.git.Version|nil
function M.known()
  return seen[config.get().cmd]
end

--- Run `git version` and remember the result.
---@return gg.Task resolves with gg.git.Version
function M.check()
  local cmd = config.get().cmd
  return task.run(function()
    local res, err = runner.run(nil, { "version" }):await()
    if not res then
      return nil, err
    end
    local v = M.parse(res.stdout)
    if not v then
      return nil, runner.error({ "version" }, { code = 0, stderr = "unexpected output: " .. vim.trim(res.stdout) })
    end
    seen[cmd] = v
    return v
  end)
end

return M
