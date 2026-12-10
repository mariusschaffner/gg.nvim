--- Conflicts: the unmerged paths of the index, the three versions of each
--- (base, ours, theirs), and the ways to settle a path whole: take one
--- side, delete it, or write its conflicts again.
---
--- Marking a path resolved after editing it is `gg.git.stage.add`.
local common = require("gg.git.resources.common")
local errors = require("gg.core.errors")
local parse = require("gg.git.parse.unmerged")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

--- The bytes read to tell a binary blob (a NUL among them), like git.
M.BINARY_PROBE = 8000

---@alias gg.git.ConflictSide "ours"|"theirs"

---@class gg.git.ConflictVersion one stage of an unmerged path
---@field mode string
---@field sha string
---@field kind "file"|"symlink"|"submodule"
---@field text string|nil the content (a symlink: its target); nil for a submodule
---@field binary boolean the content has a NUL byte in its first `BINARY_PROBE` bytes

---@class gg.git.ConflictVersions
---@field path string
---@field kind gg.git.ConflictKind
---@field base gg.git.ConflictVersion|nil stage 1; nil: no common ancestor
---@field ours gg.git.ConflictVersion|nil stage 2; nil: our side deleted the path
---@field theirs gg.git.ConflictVersion|nil stage 3; nil: their side deleted the path

local STAGE = { ours = 2, theirs = 3 }

local function kind_of(mode)
  if mode == "120000" then
    return "symlink"
  elseif mode == "160000" then
    return "submodule"
  end
  return "file"
end

-- the unmerged entries of `paths` (all when nil); inside a task
local function unmerged(root, paths)
  local args = common.with_paths({ "ls-files", "-u", "-z" }, paths)
  local res, err = runner.run(root, args):await()
  if not res then
    return nil, err
  end
  return parse.parse(res.stdout)
end

--- The unmerged paths of the index, in git's order, with the stages each
--- has and what kind of conflict it is (`both_modified`, `both_added`,
--- `deleted_by_us`, `deleted_by_them`, ...).
---@param root string
---@return gg.Task resolves with gg.git.Conflict[]
function M.list(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    return unmerged(root)
  end)
end

--- The base, ours and theirs versions of an unmerged path; a stage the
--- path does not have is nil. Fails with `not_found` when the path is not
--- unmerged.
---@param root string
---@param path string
---@return gg.Task resolves with gg.git.ConflictVersions
function M.versions(root, path)
  local err = common.first(common.check_root(root), common.check_paths(path and { path } or nil))
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local list, lerr = unmerged(root, { path })
    if not list then
      return nil, lerr
    end
    local c
    for _, e in ipairs(list) do
      if e.path == path then
        c = e
      end
    end
    if not c then
      return nil, errors.new("not_found", ("not in conflict: %s"):format(path), { details = { root = root, path = path } })
    end
    ---@type gg.git.ConflictVersions
    local out = { path = path, kind = c.kind }
    for name, n in pairs({ base = 1, ours = 2, theirs = 3 }) do
      local st = c.stages[n]
      if st then
        local v = { mode = st.mode, sha = st.sha, kind = kind_of(st.mode), binary = false }
        if v.kind ~= "submodule" then
          local res, rerr = runner.run(root, { "cat-file", "blob", st.sha }):await()
          if not res then
            return nil, rerr
          end
          v.text = res.stdout
          v.binary = res.stdout:sub(1, M.BINARY_PROBE):find("\0", 1, true) ~= nil
        end
        out[name] = v
      end
    end
    return out
  end)
end

--- Settle unmerged paths with one side whole: that side's version is
--- written and staged; a path the side deleted is deleted. Fails with
--- `not_found` for a path that is not unmerged.
---@param root string
---@param paths string[]
---@param side gg.git.ConflictSide
---@return gg.Task resolves with true
function M.take(root, paths, side)
  local err = common.first(common.check_root(root), common.check_paths(paths))
  if not err and not STAGE[side] then
    err = common.invalid("side", 'must be "ours" or "theirs"')
  end
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local list, lerr = unmerged(root, paths)
    if not list then
      return nil, lerr
    end
    local found = {}
    local keep, gone = {}, {}
    for _, c in ipairs(list) do
      found[c.path] = true
      table.insert(c.stages[STAGE[side]] and keep or gone, c.path)
    end
    for _, p in ipairs(paths) do
      if not found[p] then
        return nil, errors.new("not_found", ("not in conflict: %s"):format(p), { details = { root = root, path = p } })
      end
    end
    if #keep > 0 then
      local _, cerr = runner.run(root, common.with_paths({ "checkout", "--" .. side }, keep), { write = true }):await()
      if cerr then
        return nil, cerr
      end
      local _, aerr = runner.run(root, common.with_paths({ "add" }, keep), { write = true }):await()
      if aerr then
        return nil, aerr
      end
    end
    if #gone > 0 then
      local _, rerr = runner.run(root, common.with_paths({ "rm", "-q", "--ignore-unmatch" }, gone), { write = true }):await()
      if rerr then
        return nil, rerr
      end
    end
    return true
  end)
end

--- Delete paths from the index and the working tree (`git rm`): settles a
--- conflict where one side deleted the file and the other changed it.
---@param root string
---@param paths string[]
---@return gg.Task resolves with true
function M.remove(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths))
  if err then
    return task.failed(err)
  end
  return common.git(root, common.with_paths({ "rm", "-q", "--ignore-unmatch" }, paths), { write = true })
end

--- Write the conflicts of paths again, in the conflict style of `style()`
--- (`git checkout --conflict=<style>`): the edits to the files are
--- discarded. Works on paths already marked resolved, from the index's
--- record of the merge. Fails with `conflict` when git has no record.
---@param root string
---@param paths string[]
---@return gg.Task resolves with true
function M.restore(root, paths)
  local err = common.first(common.check_root(root), common.check_paths(paths))
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local style = common.conflict_style()
    local args = common.with_paths({ "checkout", "--conflict=" .. style }, paths)
    local _, rerr = runner.run(root, args, { write = true }):await()
    if rerr then
      if rerr.kind == "git" or rerr.kind == "not_found" then
        rerr.kind = "conflict"
      end
      return nil, rerr
    end
    return true
  end)
end

--- The conflict style gg asks git for when a command can leave conflicts:
--- "zdiff3" from git 2.35 on, else "diff3". Both write each conflict's
--- base part.
---@return gg.Task resolves with "zdiff3"|"diff3"
function M.style()
  return task.run(function()
    return common.conflict_style()
  end)
end

return M
