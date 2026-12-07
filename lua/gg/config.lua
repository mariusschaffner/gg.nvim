--- `require("gg").setup()`: the configuration of every layer in one call.
---
---   require("gg").setup({
---     gitlab = { hosts = { ... }, timeout = ..., ... }, -- gg.gitlab.config
---     git = { cmd = "git", timeout = ... },             -- gg.git.config
---     log = { level = "warn", sink = nil, file = nil }, -- shared by both
---   })
---
--- Every part is validated before anything is applied, so a bad option
--- leaves the whole previous configuration in place.
local errors = require("gg.core.errors")
local log = require("gg.core.log")
local gitlab = require("gg.gitlab.config")
local git = require("gg.git.config")

local M = {}

---@class gg.SetupOptions
---@field gitlab? table see gg.Config
---@field git? table see gg.GitConfig
---@field log? { level?: gg.LogLevel, sink?: gg.LogSink, file?: string }

local TOP_KEYS = { gitlab = true, git = true, log = true }

-- the top-level keys of gg 1.x, which now live under `gitlab`
local MOVED = { hosts = "gitlab.hosts", timeout = "gitlab.timeout", retry = "gitlab.retry", curl = "gitlab.curl", transport = "gitlab.transport" }

local function fail(key, msg)
  return errors.new("validation", ("config.%s: %s"):format(key, msg), { details = { key = key } })
end

local function check_log(opts)
  if opts == nil then
    return nil
  end
  if type(opts) ~= "table" then
    return fail("log", "must be a table")
  end
  for k in pairs(opts) do
    if k ~= "level" and k ~= "sink" and k ~= "file" then
      return fail("log." .. tostring(k), "unknown option")
    end
  end
  if opts.level ~= nil and log.LEVELS[opts.level] == nil then
    return fail("log.level", "must be one of trace, debug, info, warn, error, off")
  end
  if opts.sink ~= nil and type(opts.sink) ~= "function" then
    return fail("log.sink", "must be a function")
  end
  if opts.file ~= nil and type(opts.file) ~= "string" then
    return fail("log.file", "must be a string")
  end
  return nil
end

--- Validate a whole configuration without applying it.
---@param opts any
---@return gg.Error|nil
function M.validate(opts)
  if opts == nil then
    return nil
  end
  if type(opts) ~= "table" then
    return fail("(root)", "setup() expects a table")
  end
  for k in pairs(opts) do
    if MOVED[k] then
      return fail(k, ("moved to %s in gg 2.0: setup({ gitlab = { %s = ... } })"):format(MOVED[k], k))
    end
    if not TOP_KEYS[k] then
      return fail(tostring(k), "unknown option")
    end
  end
  return check_log(opts.log) or gitlab.validate(opts.gitlab) or git.validate(opts.git)
end

local log_opts = { level = "warn" }

--- Apply a configuration. Returns `true`, or `false, err`; on failure the
--- previous configuration of every part stays.
---@param opts? gg.SetupOptions
---@return boolean ok
---@return gg.Error|nil err
function M.setup(opts)
  local err = M.validate(opts)
  if err then
    return false, err
  end
  opts = opts or {}
  local lopts = vim.tbl_extend("force", { level = "warn" }, opts.log or {})
  -- validated above, so none of these can fail
  log.configure(lopts)
  gitlab.setup(opts.gitlab)
  git.setup(opts.git)
  log_opts = lopts
  return true, nil
end

--- The effective log options.
---@return { level: gg.LogLevel, sink?: gg.LogSink, file?: string }
function M.log()
  return vim.deepcopy(log_opts)
end

return M
