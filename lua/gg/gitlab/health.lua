--- The GitLab part of `:checkhealth gg` (see `gg.health`).
---
--- Runs synchronously, so it makes no network calls and starts no processes
--- (no blocking). It reports what can be known locally: curl, the
--- configuration, and per host the URL scheme and where the token comes from.
--- Token values are never printed; a token function is never called.
local auth = require("gg.gitlab.transport.auth")
local config = require("gg.gitlab.config")

local M = {}

local function report_curl(h)
  local cmd = config.curl_cmd()
  if vim.fn.executable(cmd) == 1 then
    h.ok(("curl found: %s"):format(vim.fn.exepath(cmd)))
  else
    h.error(("curl not found (config.gitlab.curl.cmd = %q)"):format(cmd), {
      "Install curl, or set `gitlab = { curl = { cmd = ... } }` in require(\"gg\").setup()",
    })
  end
end

local function report_config(h)
  local cfg = config.get()
  local err = config.validate({ timeout = cfg.timeout, retry = cfg.retry, curl = cfg.curl })
  if err then
    h.error("configuration is invalid: " .. err.message)
  else
    h.ok("configuration is valid")
  end
  if config.backend() == "curl" then
    h.ok("transport backend: curl")
  else
    h.warn("transport backend is not curl (a test or custom backend is configured)")
  end
end

local SOURCES = {
  config = "token from config",
  ["function"] = "token from a function (not called by :checkhealth)",
  env = "token from " .. auth.ENV,
}

local function report_hosts(h)
  local names = vim.tbl_keys(config.get().hosts)
  table.sort(names)
  if #names == 0 then
    h.warn("no GitLab host is configured, so every request fails", {
      'Add your instance to the setup: gitlab = { hosts = { ["gitlab.example.com"] = { token = ... } } }',
    })
    return
  end
  for _, name in ipairs(names) do
    local s = config.host(name)
    if s then
      if s.base_url:match("^[hH][tT][tT][pP]://") then
        h.warn(("%s: %s uses plain http, so the token is sent unencrypted"):format(name, s.base_url))
      else
        h.ok(("%s: %s"):format(name, s.base_url))
      end
      local source = auth.source(s)
      if source == "none" then
        h.warn(("%s: no token, so only public data can be read"):format(name), {
          ("Set gitlab.hosts[%q].token in require(\"gg\").setup(), or %s"):format(name, auth.ENV),
        })
      else
        h.ok(("%s: %s"):format(name, SOURCES[source]))
      end
    end
  end
end

--- Report the GitLab layer into the current `:checkhealth` section.
---@param h table vim.health
function M.report(h)
  h.start("gg: gitlab")
  report_curl(h)
  report_config(h)
  report_hosts(h)
end

return M
