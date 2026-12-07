--- The git part of `:checkhealth gg` (see `gg.health`).
---
--- `:checkhealth` is synchronous and gg never waits for a process, so the
--- git version is the one the git layer has seen: the first check starts
--- `git version` in the background and asks to run the check again.
local config = require("gg.git.config")
local version = require("gg.git.version")

local M = {}

--- Report the git layer into the current `:checkhealth` section.
---@param h table vim.health
function M.report(h)
  h.start("gg: git")
  local cmd = config.get().cmd
  if vim.fn.executable(cmd) ~= 1 then
    h.error(("git not found (config.git.cmd = %q)"):format(cmd), {
      "Install git, or set `git = { cmd = ... }` in require(\"gg\").setup()",
    })
    return
  end
  h.ok(("git found: %s"):format(vim.fn.exepath(cmd)))
  local v = version.known()
  if not v then
    version.check()
    h.info("git version not checked yet: it is being read now, run :checkhealth gg again to see it")
  elseif version.supported(v) then
    h.ok(("git %s"):format(v.text))
  else
    h.error(("git %s is too old: gg needs %s or newer"):format(v.text, version.MIN), { "Update git" })
  end
  -- a file system lookup, not a git process
  local marker = vim.fs.find(".git", { upward = true, path = vim.fn.getcwd() })[1]
  if marker then
    h.info(("the current directory is in a git repository (%s)"):format(vim.fs.dirname(marker)))
  else
    h.info("the current directory is not in a git repository")
  end
end

return M
