--- Diffs of the working tree, the index, two revisions or one commit.
---
--- Every diff is split into one `gg.DiffSection` per file (`gg.diff.split`);
--- `gg.diff.parse(section.diff)` gives a file's hunks. The output does not
--- depend on the user's diff configuration (no colour, no external diff
--- driver, `a/` and `b/` prefixes, renames detected).
local common = require("gg.git.resources.common")
local gdiff = require("gg.diff")
local numstat = require("gg.git.parse.numstat")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

---@class gg.git.DiffOpts
---@field paths string[]|nil only these paths
---@field context integer|nil lines of context (default 3)

local function base(opts)
  local args = { "--no-color", "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/", "-M" }
  table.insert(args, ("-U%d"):format(opts.context or 3))
  return args
end

local function check(root, opts)
  local err = common.first(common.check_root(root), common.check_paths(opts.paths, true))
  if err then
    return err
  end
  local c = opts.context
  if c ~= nil and (type(c) ~= "number" or c < 0 or math.floor(c) ~= c) then
    return common.invalid("opts.context", "must be an integer >= 0")
  end
  return nil
end

local function run(root, args, opts)
  return task.run(function()
    local res, err = runner.run(root, args):await()
    if not res then
      return nil, err
    end
    return gdiff.split(res.stdout)
  end)
end

local function diff(root, pre, opts, post)
  opts = opts or {}
  local err = check(root, opts)
  if err then
    return task.failed(err)
  end
  local args = vim.list_extend({ "diff" }, base(opts))
  vim.list_extend(args, pre)
  vim.list_extend(args, post or {})
  return run(root, common.with_paths(args, opts.paths), opts)
end

--- Unstaged changes: the working tree against the index.
---@param root string
---@param opts? gg.git.DiffOpts
---@return gg.Task resolves with gg.DiffSection[]
function M.worktree(root, opts)
  return diff(root, {}, opts)
end

--- Staged changes: the index against HEAD (against nothing before the
--- first commit).
---@param root string
---@param opts? gg.git.DiffOpts
---@return gg.Task resolves with gg.DiffSection[]
function M.index(root, opts)
  return diff(root, { "--cached" }, opts)
end

--- Changes between two revisions, or between a revision and the working
--- tree when `to` is nil. With `opts.merge_base` the diff starts at the
--- merge base of the two (like `from...to`).
---@param root string
---@param from string
---@param to string|nil
---@param opts? gg.git.DiffOpts|{ merge_base?: boolean }
---@return gg.Task resolves with gg.DiffSection[]
function M.revs(root, from, to, opts)
  opts = opts or {}
  local err = common.first(common.check_name("from", from), common.check_name("to", to, true))
  if err then
    return task.failed(err)
  end
  local revs
  if to and opts.merge_base then
    revs = { from .. "..." .. to }
  else
    revs = { from, to }
  end
  return diff(root, revs, { paths = opts.paths, context = opts.context })
end

--- The files changed between two revisions, with their line counts but
--- without the diffs (cheap on a long range); with `opts.merge_base` from
--- the merge base of the two.
---@param root string
---@param from string
---@param to string
---@param opts? { paths?: string[], merge_base?: boolean }
---@return gg.Task resolves with gg.git.FileStat[]
function M.files(root, from, to, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), common.check_name("from", from), common.check_name("to", to), common.check_paths(opts.paths, true))
  if err then
    return task.failed(err)
  end
  local args = { "diff", "-z", "--no-color", "--no-ext-diff", "--raw", "--numstat", "--no-abbrev", "-M" }
  if opts.merge_base then
    table.insert(args, from .. "..." .. to)
  else
    vim.list_extend(args, { from, to })
  end
  args = opts.paths and common.with_paths(args, opts.paths) or vim.list_extend(args, { "--" })
  return task.run(function()
    local res, rerr = runner.run(root, args):await()
    if not res then
      return nil, rerr
    end
    return numstat.files(res.stdout)
  end)
end

--- The changes a commit made: against its first parent, or the whole tree
--- for a root commit.
---@param root string
---@param rev string
---@param opts? gg.git.DiffOpts
---@return gg.Task resolves with gg.DiffSection[]
function M.commit(root, rev, opts)
  opts = opts or {}
  local err = common.first(check(root, opts), common.check_name("rev", rev))
  if err then
    return task.failed(err)
  end
  local args = { "log", "-1", "-m", "--first-parent", "--format=", "-p", "--no-show-signature" }
  vim.list_extend(args, base(opts))
  table.insert(args, rev)
  return run(root, common.with_paths(args, opts.paths), opts)
end

return M
