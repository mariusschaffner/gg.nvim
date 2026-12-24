--- gg.git: the local git layer of gg, UI-free.
---
--- This module is the only stable surface of the layer. It only re-exports.
--- It is configured through `require("gg").setup({ git = { ... } })`.
--- Every call takes the repository root first (`gg.git.repo.root`) and
--- returns a `gg.Task`. See `:help gg-git`.
local config = require("gg.git.config")
local runner = require("gg.git.runner")
local version = require("gg.git.version")

---@class gg.git
local M = {}

--- Read the effective configuration (`git` part).
M.config = {
  get = config.get,
}

--- Tasks and errors, shared by every layer (the same tables as
--- `require("gg").task` and `require("gg").errors`).
M.task = require("gg.core.task")
M.errors = require("gg.core.errors")

--- The git executable's version: `check` (runs `git version`), `known`,
--- `supported`, `parse`, `compare`, and `MIN` (the oldest supported).
M.version = {
  MIN = version.MIN,
  check = version.check,
  known = version.known,
  supported = version.supported,
  parse = version.parse,
  compare = version.compare,
}

--- Run any git command (see `gg.git.runner`): fixed flags and environment,
--- normalized errors, cancellable. `stream` feeds the output in records.
M.run = runner.run
M.stream = runner.stream

--- Patches for staging parts of a file (pure): `build(section, parts, reverse)`.
M.patch = {
  build = require("gg.git.patch").build,
}

-- resources
M.blame = require("gg.git.resources.blame")
M.commit = require("gg.git.resources.commit")
M.conflict = require("gg.git.resources.conflict")
M.diff = require("gg.git.resources.diff")
M.log = require("gg.git.resources.log")
M.merge = require("gg.git.resources.merge")
M.operation = require("gg.git.resources.operation")
M.rebase = require("gg.git.resources.rebase")
M.refs = require("gg.git.resources.refs")
M.remote = require("gg.git.resources.remote")
M.repo = require("gg.git.resources.repo")
M.show = require("gg.git.resources.show")
M.stage = require("gg.git.resources.stage")
M.stash = require("gg.git.resources.stash")
M.status = require("gg.git.resources.status")

return M
