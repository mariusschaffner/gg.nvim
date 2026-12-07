--- `:checkhealth gg`
---
--- Runs synchronously, so it makes no network calls and waits for no
--- process (no blocking). Each layer reports its own section.
local config = require("gg.config")
local git = require("gg.git.health")
local gitlab = require("gg.gitlab.health")
local log = require("gg.core.log")

local M = {}

local function report_requirements(h)
  h.start("gg: requirements")
  if vim.fn.has("nvim-0.10") == 1 then
    h.ok("Neovim " .. tostring(vim.version()))
  else
    h.error("Neovim 0.10 or newer is required")
  end
  local level = log.level()
  if level == "off" then
    h.info("logging is off")
  else
    local opts = config.log()
    local sink = opts.sink and "a custom sink" or (opts.file or vim.fs.joinpath(vim.fn.stdpath("log"), "gg.log"))
    h.info(("log level: %s (writing to %s)"):format(level, sink))
  end
end

--- Entry point for `:checkhealth gg`.
function M.check()
  local h = vim.health
  report_requirements(h)
  gitlab.report(h)
  git.report(h)
end

return M
