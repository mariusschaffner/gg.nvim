--- git configuration: defaults, schema and validation.
---
--- Applied through `require("gg").setup({ git = { ... } })`. Like the
--- GitLab config this is "configured defaults", the only state of the layer.
local errors = require("gg.core.errors")

local M = {}

---@class gg.GitConfig
---@field cmd string the git executable
---@field timeout number seconds a local git command may run (0 = no limit)
---@field remote_timeout number seconds a fetch, pull or push may run (0 = no limit)

local DEFAULTS = { cmd = "git", timeout = 30, remote_timeout = 0 }

local KEYS = { cmd = true, timeout = true, remote_timeout = true }

local function fail(key, msg)
  key = "git." .. key
  return errors.new("validation", ("config.%s: %s"):format(key, msg), { details = { key = key } })
end

--- Validate the `git` part of a configuration without applying it.
---@param opts any
---@return gg.Error|nil
function M.validate(opts)
  if opts == nil then
    return nil
  end
  if type(opts) ~= "table" then
    return errors.new("validation", "config.git: must be a table", { details = { key = "git" } })
  end
  for k in pairs(opts) do
    if not KEYS[k] then
      return fail(tostring(k), "unknown option")
    end
  end
  if opts.cmd ~= nil and (type(opts.cmd) ~= "string" or opts.cmd == "") then
    return fail("cmd", "must be a non-empty string")
  end
  for _, k in ipairs({ "timeout", "remote_timeout" }) do
    local v = opts[k]
    if v ~= nil and (type(v) ~= "number" or v < 0) then
      return fail(k, ("must be a number >= 0, got %s"):format(type(v)))
    end
  end
  return nil
end

local state = vim.deepcopy(DEFAULTS)

--- Apply the `git` part of the configuration (`require("gg").setup()`
--- validates every part first, then calls this).
---@param opts? table see gg.GitConfig
---@return boolean ok
---@return gg.Error|nil err
function M.setup(opts)
  local err = M.validate(opts)
  if err then
    return false, err
  end
  state = vim.tbl_extend("force", vim.deepcopy(DEFAULTS), opts or {})
  return true, nil
end

--- A copy of the effective configuration.
---@return gg.GitConfig
function M.get()
  return vim.deepcopy(state)
end

return M
