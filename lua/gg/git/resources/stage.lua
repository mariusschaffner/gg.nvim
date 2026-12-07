--- Staging: add and remove paths, and stage, unstage or discard hunks and
--- single lines through patches (`gg.git.patch`).
local common = require("gg.git.resources.common")
local patch = require("gg.git.patch")
local task = require("gg.core.task")

local M = {}

---@alias gg.git.HunkAction "stage"|"unstage"|"discard"

--- Stage paths (`git add`, which also stages deletions); every change when
--- `paths` is nil (`git add -A`).
---@param root string
---@param paths string[]|nil
---@return gg.Task resolves with true
function M.add(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths, true))
  if err then
    return task.failed(err)
  end
  local args = paths and common.with_paths({ "add" }, paths) or { "add", "-A" }
  return common.git(root, args, { write = true })
end

--- Mark untracked paths as intended to be added (`git add -N`), so their
--- content shows in the worktree diff and can be staged in parts.
---@param root string
---@param paths string[]
---@return gg.Task resolves with true
function M.intent(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths))
  if err then
    return task.failed(err)
  end
  return common.git(root, common.with_paths({ "add", "-N" }, paths), { write = true })
end

--- Unstage paths (`git reset`); everything when `paths` is nil. Works before
--- the first commit too.
---@param root string
---@param paths string[]|nil
---@return gg.Task resolves with true
function M.reset(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths, true))
  if err then
    return task.failed(err)
  end
  return common.git(root, common.with_paths({ "reset", "-q" }, paths), { write = true })
end

--- Discard the unstaged changes of tracked paths: the working tree copy
--- becomes the index copy (`git checkout -- <paths>`).
---@param root string
---@param paths string[]
---@return gg.Task resolves with true
function M.discard(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths))
  if err then
    return task.failed(err)
  end
  return common.git(root, common.with_paths({ "checkout", "-q" }, paths), { write = true })
end

--- Delete untracked paths (files and directories) from the working tree
--- (`git clean -f -d`). Ignored files are kept.
---@param root string
---@param paths string[]
---@return gg.Task resolves with true
function M.clean(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths))
  if err then
    return task.failed(err)
  end
  return common.git(root, common.with_paths({ "clean", "-f", "-d", "-q" }, paths), { write = true })
end

--- Apply a patch to the index (`opts.cached`) or the working tree, in
--- reverse with `opts.reverse`. A patch that no longer applies fails with
--- `conflict`.
---@param root string
---@param text string the patch
---@param opts? { cached?: boolean, reverse?: boolean }
---@return gg.Task resolves with true
function M.apply(root, text, opts)
  opts = opts or {}
  local err = common.check_root(root)
  if not err and (type(text) ~= "string" or text == "") then
    err = common.invalid("patch", "must be a non-empty string")
  end
  if err then
    return task.failed(err)
  end
  local args = { "apply", "--whitespace=nowarn" }
  if opts.cached then
    table.insert(args, "--cached")
  end
  if opts.reverse then
    table.insert(args, "-R")
  end
  table.insert(args, "-")
  return common.git(root, args, { write = true, stdin = text })
end

local ACTIONS = {
  stage = { cached = true, reverse = false },
  unstage = { cached = true, reverse = true },
  discard = { cached = false, reverse = true },
}

--- Stage, unstage or discard hunks or lines of one file.
---
--- `section` and its hunks come from `gg.git.diff.worktree` for "stage" and
--- "discard", and from `gg.git.diff.index` for "unstage". Each part selects
--- a hunk, or the lines `first..last` of it (indexes into `hunk.lines`).
--- Resolves with false when the parts select no change.
---@param root string
---@param section gg.DiffSection
---@param parts gg.git.PatchPart[]
---@param action gg.git.HunkAction
---@return gg.Task resolves with boolean
function M.hunks(root, section, parts, action)
  local how = ACTIONS[action]
  local err = common.check_root(root)
  if not err and not how then
    err = common.invalid("action", 'must be "stage", "unstage" or "discard"')
  end
  if not err and (type(section) ~= "table" or type(parts) ~= "table") then
    err = common.invalid("section", "a diff section and a list of parts are required")
  end
  if not err and section.binary then
    err = common.invalid("section", "a binary file cannot be staged in parts")
  end
  if err then
    return task.failed(err)
  end
  local text = patch.build(section, parts, how.reverse)
  if not text then
    return task.resolved(false)
  end
  return M.apply(root, text, { cached = how.cached, reverse = how.reverse })
end

return M
