--- gg.nvim: a git and GitLab client for Neovim.
---
--- This module configures gg and holds what every layer shares. It only
--- re-exports. The layers have their own facades:
---
---   require("gg.gitlab")   the GitLab API (`:help gg-gitlab`)
---   require("gg.git")      the local git layer (`:help gg-git`)
---   require("gg.ui")       the optional UI (`:help gg-ui`)
---
--- See `:help gg`.
local config = require("gg.config")

---@class gg
local M = {}

--- The version of gg.
M.version = "2.0.0"

--- Configure every layer: `{ gitlab = {...}, git = {...}, log = {...} }`.
--- Returns `true`, or `false, err` (the previous config stays).
M.setup = config.setup

--- Tasks: `run`, `all`, `new`, `resolved`, `failed`, `is_task`.
M.task = require("gg.core.task")

--- Errors: `is`, `is_cancelled`, `new`, `wrap`, `KINDS`.
M.errors = require("gg.core.errors")

--- Unified diffs (pure): `parse` one file's diff into hunks, `split` a
--- multi-file diff into files, `count_lines`.
M.diff = require("gg.diff")

return M
