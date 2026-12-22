--- Commit history.
---
--- `list` reads one page (`skip` + `per_page`); `list_all` streams up to a
--- required `limit` of commits, so nothing silently stops at the first page
--- and nothing reads an unbounded history.
local common = require("gg.git.resources.common")
local errors = require("gg.core.errors")
local numstat = require("gg.git.parse.numstat")
local parse = require("gg.git.parse.log")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

---@class gg.git.LogOpts
---@field rev string|nil start here (default HEAD); a range like "main..feature" works too
---@field paths string[]|nil only commits that touch these paths
---@field all boolean|nil every ref instead of `rev`
---@field first_parent boolean|nil follow only first parents
---@field follow boolean|nil the history of one file across renames (`--follow`; exactly one path); `list` sets each commit's `path` (and `old_path` on a rename)
---@field not_remotes boolean|nil leave out the commits on any remote-tracking branch (`--not --remotes`): the commits never pushed
---@field date_order boolean|nil newest first across branches, but no parent before its children (`--date-order`)
---@field graph boolean|nil for drawing a graph: topological order (children before parents, a branch's commits together; `date_order` instead when set) and, with `paths`, parents rewritten to the nearest listed ancestors

---@class gg.git.LogPage
---@field items gg.git.Commit[]
---@field next integer|nil the `skip` of the next page, nil on the last one

local function args_for(opts)
  local args = { "log", "-z", "--decorate=full", "--no-show-signature", "--no-color", "--format=" .. parse.FORMAT }
  if opts.first_parent then
    table.insert(args, "--first-parent")
  end
  if opts.follow then
    table.insert(args, "--follow")
  end
  if opts.date_order then
    table.insert(args, "--date-order")
  elseif opts.graph then
    table.insert(args, "--topo-order")
  end
  if opts.graph then
    table.insert(args, "--parents")
  end
  if opts.all then
    table.insert(args, "--all")
  elseif opts.rev then
    table.insert(args, opts.rev)
  end
  if opts.not_remotes then
    if not opts.rev and not opts.all then
      table.insert(args, "HEAD")
    end
    vim.list_extend(args, { "--not", "--remotes" })
  end
  return common.with_paths(args, opts.paths)
end

local function check(root, opts)
  local err = common.first(common.check_root(root), common.check_name("opts.rev", opts.rev, true), common.check_paths(opts.paths, true))
  if not err and opts.follow and not (type(opts.paths) == "table" and #opts.paths == 1) then
    err = common.invalid("opts.follow", "needs exactly one path")
  end
  return err
end

-- the followed file's path at each commit of a page; a commit that does
-- not change it (a merge) has the path of the commit below it
local function attach_paths(commits, map, path)
  local at = path
  for i = #commits, 1, -1 do
    local c = commits[i]
    local m = map[c.sha]
    if m then
      c.path, c.old_path = m.path, m.old_path
      at = m.path
    else
      c.path = at
    end
  end
  return commits
end

-- a branch without commits has no history: an empty list, not an error
local function unborn(err)
  local stderr = err and err.details and err.details.stderr or ""
  return stderr:find("does not have any commits", 1, true) ~= nil
end

--- One page of history, newest first.
---@param root string
---@param opts? gg.git.LogOpts|{ skip?: integer, per_page?: integer } per_page 1..500, default 100
---@return gg.Task resolves with gg.git.LogPage
function M.list(root, opts)
  opts = opts or {}
  local err = check(root, opts)
  local skip, per_page = opts.skip or 0, opts.per_page or 100
  if not err and (type(skip) ~= "number" or skip < 0 or math.floor(skip) ~= skip) then
    err = common.invalid("opts.skip", "must be an integer >= 0")
  end
  if not err and (type(per_page) ~= "number" or per_page < 1 or per_page > 500 or math.floor(per_page) ~= per_page) then
    err = common.invalid("opts.per_page", "must be an integer from 1 to 500")
  end
  if err then
    return task.failed(err)
  end
  local args = args_for(opts)
  -- git's --skip drops everything with --follow: read from the top and
  -- leave the first `skip` out here
  local drop = 0
  if opts.follow then
    table.insert(args, 2, ("--max-count=%d"):format(skip + per_page + 1))
    drop = skip
  else
    table.insert(args, 2, ("--max-count=%d"):format(per_page + 1))
    table.insert(args, 2, ("--skip=%d"):format(skip))
  end
  local names
  if opts.follow then
    names = { "log", "-z", "--no-show-signature", "--no-color", "--format=%x1e%H", "--name-status", "--follow" }
    table.insert(names, 2, ("--max-count=%d"):format(skip + per_page + 1))
    if opts.first_parent then
      table.insert(names, "--first-parent")
    end
    if opts.rev then
      table.insert(names, opts.rev)
    end
    names = common.with_paths(names, opts.paths)
  end
  return task.run(function()
    local paths_task = names and runner.run(root, names) or nil
    local res, rerr = runner.run(root, args):await()
    if not res then
      if unborn(rerr) then
        return { items = {} }
      end
      return nil, rerr
    end
    local items = parse.parse(res.stdout)
    if drop > 0 then
      items = vim.list_slice(items, drop + 1)
    end
    local more = #items > per_page
    if more then
      items[#items] = nil
    end
    if paths_task then
      local named, nerr = paths_task:await()
      if not named then
        return nil, nerr
      end
      attach_paths(items, parse.paths(named.stdout), opts.paths[1])
    end
    return { items = items, next = more and skip + per_page or nil }
  end)
end

--- Up to `opts.limit` commits, streamed from git (`on_page` sees each batch
--- as it arrives).
---@param root string
---@param opts gg.git.LogOpts|{ limit: integer, on_page?: fun(items: gg.git.Commit[]) }
---@return gg.Task resolves with gg.git.Commit[]
function M.list_all(root, opts)
  if type(opts) ~= "table" or type(opts.limit) ~= "number" or opts.limit < 1 or math.floor(opts.limit) ~= opts.limit then
    return task.failed(common.invalid("opts.limit", "is required: a positive integer upper bound on the commits to read"))
  end
  local err = check(root, opts)
  if err then
    return task.failed(err)
  end
  local args = args_for(opts)
  table.insert(args, 2, ("--max-count=%d"):format(opts.limit))
  local items = {}
  return task.run(function()
    local res, rerr = runner
      .stream(root, args, {
        sep = "\0",
        on_records = function(records)
          local batch = {}
          for _, rec in ipairs(records) do
            local c = parse.record(rec)
            if c then
              table.insert(batch, c)
              table.insert(items, c)
            end
          end
          if opts.on_page and #batch > 0 then
            opts.on_page(batch)
          end
        end,
      })
      :await()
    if not res then
      if unborn(rerr) then
        return {}
      end
      return nil, rerr
    end
    return items
  end)
end

--- One commit.
---@param root string
---@param rev? string default "HEAD"
---@return gg.Task resolves with gg.git.Commit
function M.get(root, rev)
  rev = rev or "HEAD"
  local err = common.first(common.check_root(root), common.check_name("rev", rev))
  if err then
    return task.failed(err)
  end
  local args = args_for({})
  table.insert(args, 2, "--max-count=1")
  table.insert(args, 2, "--no-walk")
  table.insert(args, rev)
  table.insert(args, "--")
  return task.run(function()
    local res, rerr = runner.run(root, args):await()
    if not res then
      return nil, rerr
    end
    local c = parse.parse(res.stdout)[1]
    if not c then
      return nil, errors.new("not_found", "git log: no commit " .. rev, { details = { rev = rev } })
    end
    return c
  end)
end

--- Commits read at most by `files`.
M.FILES_LIMIT = 500

--- The files each of `revs` changes, with their line counts (against the
--- first parent; renames detected), read in one call.
---@param root string
---@param revs string[] commits, at most `FILES_LIMIT`
---@return gg.Task resolves with table<string, gg.git.FileStat[]> full sha -> files
function M.files(root, revs)
  local err = common.check_root(root)
  if not err and (type(revs) ~= "table" or #revs > M.FILES_LIMIT) then
    err = common.invalid("revs", ("must be a list of at most %d commits"):format(M.FILES_LIMIT))
  end
  for i = 1, not err and #revs or 0 do
    err = err or common.check_name(("revs[%d]"):format(i), revs[i])
  end
  if err then
    return task.failed(err)
  end
  if #revs == 0 then
    return task.resolved({})
  end
  local args = { "log", "-z", "--no-walk=unsorted", "--no-show-signature", "--no-color", "--format=%x1e%H", "--raw", "--numstat", "--no-abbrev", "-M", "-m", "--first-parent" }
  vim.list_extend(args, revs)
  table.insert(args, "--")
  return task.run(function()
    local res, rerr = runner.run(root, args):await()
    if not res then
      return nil, rerr
    end
    return numstat.by_commit(res.stdout)
  end)
end

--- Whether commit `a` is an ancestor of commit `b` (a commit is its own
--- ancestor).
---@param root string
---@param a string
---@param b string
---@return gg.Task resolves with boolean
function M.is_ancestor(root, a, b)
  local err = common.first(common.check_root(root), common.check_name("a", a), common.check_name("b", b))
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local res, rerr = runner.run(root, { "merge-base", "--is-ancestor", a, b }, { ok_codes = { 1 } }):await()
    if not res then
      return nil, rerr
    end
    return res.code == 0
  end)
end

return M
