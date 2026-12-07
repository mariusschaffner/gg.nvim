--- gg.gitlab: the GitLab API layer of gg, UI-free.
---
--- This module is the only stable surface of the layer. It only re-exports.
--- It is configured through `require("gg").setup({ gitlab = { ... } })`.
--- See `:help gg-gitlab`.
local config = require("gg.gitlab.config")

---@class gg.gitlab
local M = {}

--- Read the effective configuration (`gitlab` part).
M.config = {
  get = config.get,
  host = config.host,
  hosts = config.hosts,
}

--- Tasks and errors, shared by every layer (the same tables as
--- `require("gg").task` and `require("gg").errors`).
M.task = require("gg.core.task")
M.errors = require("gg.core.errors")

--- Remote URLs, web URLs and short references: `parse`, `parse_web_url`, `parse_ref`.
M.context = require("gg.gitlab.context")

--- Diff text and comment positions (pure): `parse` a file's unified diff into
--- hunks; `line_position`, `range_position` and `file_position` build the
--- `position` of a diff comment.
M.diff = {
  parse = require("gg.diff").parse,
  line_position = require("gg.gitlab.models.position").line,
  range_position = require("gg.gitlab.models.position").range,
  file_position = require("gg.gitlab.models.position").file,
}

--- Test support for consumers: a backend that replays fixtures.
M.testing = {
  fake_backend = require("gg.gitlab.transport.backends.fake"),
}

-- resources
M.artifacts = require("gg.gitlab.resources.artifacts")
M.branches = require("gg.gitlab.resources.branches")
M.files = require("gg.gitlab.resources.files")
M.issues = require("gg.gitlab.resources.issues")
M.jobs = require("gg.gitlab.resources.jobs")
M.labels = require("gg.gitlab.resources.labels")
M.merge_requests = require("gg.gitlab.resources.merge_requests")
M.milestones = require("gg.gitlab.resources.milestones")
M.mr_changes = require("gg.gitlab.resources.mr_changes")
M.mr_checks = require("gg.gitlab.resources.mr_checks")
M.notes = require("gg.gitlab.resources.notes")
M.pipelines = require("gg.gitlab.resources.pipelines")
M.projects = require("gg.gitlab.resources.projects")
M.registry = require("gg.gitlab.resources.registry")
M.reviews = require("gg.gitlab.resources.reviews")
M.tags = require("gg.gitlab.resources.tags")
M.todos = require("gg.gitlab.resources.todos")
M.users = require("gg.gitlab.resources.users")
M.work_items = require("gg.gitlab.resources.work_items")

return M
