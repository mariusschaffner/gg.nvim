--- Rebases: read what a rebase would replay, run one from a plan, follow
--- it through its stops (continue, skip, abort), and undo the last one.
---
--- `start` runs one `git rebase -i` whose todo gg writes itself, so no
--- editor ever opens: reworded and squashed messages are set by `exec`
--- steps from files written beforehand (see `gg.git.parse.rebase`). A stop
--- (a conflict) is not an error: `start`, `continue` and `skip` resolve
--- with `{ stopped = true, ... }` and the rebase stays in progress.
local common = require("gg.git.resources.common")
local errors = require("gg.core.errors")
local log = require("gg.git.resources.log")
local parse = require("gg.git.parse.rebase")
local repo = require("gg.git.resources.repo")
local runner = require("gg.git.runner")
local task = require("gg.core.task")

local M = {}

--- Commits read at most by `range` (more fail with `validation`).
M.LIMIT = 500

---@class gg.git.RebaseRangeOpts
---@field upstream string|nil the commits of HEAD not in this one are replayed (`upstream..HEAD`); required unless `root`
---@field onto string|nil where they are replayed (default: `upstream`)
---@field root boolean|nil replay every commit of HEAD (`--root`)
---@field limit integer|nil at most this many commits (default `LIMIT`)

---@class gg.git.RebaseRange what a rebase would replay
---@field branch string|nil the current branch (nil: detached)
---@field head string the sha of HEAD
---@field commits gg.git.Commit[] the commits to replay, newest first (topological order)
---@field merges gg.git.Commit[] merge commits among them
---@field left_out gg.git.Commit[] commits whose change is already in `upstream` (git skips them)
---@field upstream_branch string|nil the branch's upstream, e.g. "origin/topic"
---@field pushed table<string, boolean> sha -> the commit is on the upstream
---@field onto gg.git.Commit|nil where the commits go (nil with `root` and no `onto`)
---@field base string|nil the merge base of `onto` and HEAD

---@class gg.git.RebasePlan
---@field steps gg.git.RebaseStep[] oldest first
---@field upstream string|nil as in `range`; required unless `root`
---@field onto string|nil default: `upstream`
---@field root boolean|nil every commit of HEAD (`--root`)
---@field autostash boolean|nil stash local changes for the rebase and restore them after

---@class gg.git.RebaseResult
---@field done boolean|nil the rebase finished
---@field stopped boolean|nil git stopped; the rebase is in progress
---@field conflict boolean|nil it stopped on a conflict
---@field message string|nil git's words for the stop
---@field state gg.git.RebaseState|nil the rebase in progress (when stopped)

---@class gg.git.RebaseUndo the end of the last rebase of a branch
---@field branch string
---@field from string the sha the rebase left the branch at (HEAD now)
---@field to string the sha the branch was at before it
---@field subject string the reflog entry, e.g. "rebase (finish): refs/heads/topic onto 1a2b…"

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

local function write(path, s)
  local f, err = io.open(path, "wb")
  if not f then
    return nil, err
  end
  f:write(s)
  f:close()
  return true
end

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

local function rmrf(path)
  if path and exists(path) then
    vim.fn.delete(path, "rf")
  end
end

local function check_ref(key, v, optional)
  return common.check_name(key, v, optional)
end

-- the state from the git directory (false: no rebase in progress)
local function read_state(gd)
  local backend, dir
  if exists(gd .. "/rebase-merge") then
    backend, dir = "merge", gd .. "/rebase-merge"
  elseif exists(gd .. "/rebase-apply") and (exists(gd .. "/rebase-apply/rebasing") or not exists(gd .. "/rebase-apply/applying")) then
    backend, dir = "apply", gd .. "/rebase-apply"
  else
    return false
  end
  local files = {}
  for _, n in ipairs({ "head-name", "onto", "orig-head", "done", "git-rebase-todo", "stopped-sha", "next", "last" }) do
    files[n] = read(dir .. "/" .. n)
  end
  return parse.state(backend, files)
end

-- what a rebase command came to: stopped (in progress), done, or failed
local function outcome(gd, args, res)
  local st = read_state(gd)
  if st then
    local out = (res.stderr or "") .. "\n" .. (res.stdout or "")
    local conflict = out:find("CONFLICT", 1, true) ~= nil or out:find("could not apply", 1, true) ~= nil
      or out:find("Resolve all conflicts", 1, true) ~= nil
    local message = runner.error(args, res).message:gsub("^git rebase: ", "")
    return { stopped = true, conflict = conflict, message = message, state = st }
  end
  rmrf(gd .. "/" .. parse.DIR)
  if res.code ~= 0 then
    return nil, runner.error(args, res)
  end
  return { done = true }
end

-- run a rebase command; a stop (exit 1 with the rebase in progress) is a result
local function rebase_cmd(root, gd, args, env)
  return task.run(function()
    local res, err = runner.run(root, args, { write = true, slow = true, ok_codes = { 1 }, env = env, conflict_style = common.conflict_style() }):await()
    if not res then
      if not read_state(gd) then
        rmrf(gd .. "/" .. parse.DIR)
      end
      return nil, err
    end
    return outcome(gd, args, res)
  end)
end

-- a git command's trimmed stdout; nil when it exits with an allowed code
local function out(root, args, ok_codes)
  local res, err = runner.run(root, args, { ok_codes = ok_codes }):await()
  if not res then
    return nil, err
  end
  if res.code ~= 0 then
    return nil
  end
  return vim.trim(res.stdout)
end

--- What a rebase would replay: the commits of HEAD that are not in
--- `opts.upstream` (or every commit with `opts.root`), the merges among
--- them, those git leaves out because their change is already in
--- `upstream`, which are on the branch's upstream, and where they go.
---@param root string
---@param opts gg.git.RebaseRangeOpts
---@return gg.Task resolves with gg.git.RebaseRange
function M.range(root, opts)
  opts = opts or {}
  local err = common.first(common.check_root(root), check_ref("opts.upstream", opts.upstream, true), check_ref("opts.onto", opts.onto, true))
  if not err and not opts.root and not opts.upstream then
    err = common.invalid("opts.upstream", "is required (or opts.root)")
  end
  local limit = opts.limit or M.LIMIT
  if not err and (type(limit) ~= "number" or limit < 1) then
    err = common.invalid("opts.limit", "must be a positive integer")
  end
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local head, herr = repo.head(root):await()
    if not head then
      return nil, herr
    end
    if not head.sha then
      return nil, errors.new("not_found", "the branch has no commits yet", { details = { branch = head.branch } })
    end
    local rev = opts.root and "HEAD" or (opts.upstream .. "..HEAD")
    local items, lerr = log.list_all(root, { rev = rev, graph = true, limit = limit + 1 }):await()
    if not items then
      return nil, lerr
    end
    if #items > limit then
      return nil, common.invalid("range", ("more than %d commits to replay"):format(limit))
    end
    local equal = {}
    if not opts.root then
      local cherry, cerr = out(root, { "cherry", opts.upstream, "HEAD" })
      if cerr then
        return nil, cerr
      end
      for sha in (cherry or ""):gmatch("%- (%x+)") do
        equal[sha] = true
      end
    end
    local commits, merges, left_out = {}, {}, {}
    for _, c in ipairs(items) do
      if equal[c.sha] then
        table.insert(left_out, c)
      else
        table.insert(commits, c)
        if #c.parents > 1 then
          table.insert(merges, c)
        end
      end
    end
    local upstream_branch = out(root, { "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}" }, { 128 })
    local pushed = {}
    if upstream_branch and upstream_branch ~= "" then
      local unpushed = out(root, { "rev-list", "@{upstream}..HEAD" }, { 128 }) or ""
      local local_only = {}
      for sha in unpushed:gmatch("%x+") do
        local_only[sha] = true
      end
      for _, c in ipairs(commits) do
        if not local_only[c.sha] then
          pushed[c.sha] = true
        end
      end
    else
      upstream_branch = nil
    end
    local onto_rev = opts.onto or opts.upstream
    local onto, base
    if onto_rev then
      local oerr
      onto, oerr = log.get(root, onto_rev):await()
      if not onto then
        return nil, oerr
      end
      base = out(root, { "merge-base", onto.sha, "HEAD" }, { 1 })
    end
    return {
      branch = head.branch,
      head = head.sha,
      commits = commits,
      merges = merges,
      left_out = left_out,
      upstream_branch = upstream_branch,
      pushed = pushed,
      onto = onto,
      base = base,
    }
  end)
end

--- Run a rebase from a plan (one `git rebase -i`, the todo written by
--- gg). Resolves with `{ done = true }`, or `{ stopped = true, conflict,
--- message, state }` when git stopped (a conflict): the rebase is then in
--- progress (see `continue`, `skip`, `abort`). Git refusing to start (local
--- changes without `autostash`, a rebase already in progress) is an error.
---@param root string
---@param plan gg.git.RebasePlan
---@return gg.Task resolves with gg.git.RebaseResult
function M.start(root, plan)
  local err = common.check_root(root)
  if not err and type(plan) ~= "table" then
    err = common.invalid("plan", "must be a table")
  end
  if not err then
    err = common.first(check_ref("plan.upstream", plan.upstream, true), check_ref("plan.onto", plan.onto, true))
  end
  if not err and not plan.root and not plan.upstream then
    err = common.invalid("plan.upstream", "is required (or plan.root)")
  end
  if not err then
    local perr = parse.check(plan.steps)
    if perr then
      err = common.invalid("plan.steps", perr)
    end
  end
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local gd, gerr = repo.git_dir(root):await()
    if not gd then
      return nil, gerr
    end
    if read_state(gd) then
      return nil, errors.new("conflict", "a rebase is already in progress", { details = { root = root } })
    end
    local dir = gd .. "/" .. parse.DIR
    rmrf(dir)
    vim.fn.mkdir(dir, "p")
    local todo, files = parse.todo(plan.steps, dir)
    for _, f in ipairs(files) do
      local ok, werr = write(f.path, f.message .. "\n")
      if not ok then
        rmrf(dir)
        return nil, errors.new("git", "could not write " .. f.path .. ": " .. tostring(werr))
      end
    end
    local todo_path = dir .. "/todo"
    local ok, werr = write(todo_path, todo)
    if not ok then
      rmrf(dir)
      return nil, errors.new("git", "could not write " .. todo_path .. ": " .. tostring(werr))
    end
    local args = {
      "-c", "rebase.autoSquash=false",
      "-c", "rebase.missingCommitsCheck=ignore",
      "-c", "rebase.abbreviateCommands=false",
      "rebase", "-i", "--empty=drop",
      plan.autostash and "--autostash" or "--no-autostash",
    }
    if plan.root then
      table.insert(args, "--root")
      if plan.onto then
        vim.list_extend(args, { "--onto", plan.onto })
      end
    else
      if plan.onto and plan.onto ~= plan.upstream then
        vim.list_extend(args, { "--onto", plan.onto })
      end
      table.insert(args, plan.upstream)
    end
    -- the "editor" of the todo copies gg's todo over git's
    return rebase_cmd(root, gd, args, { GIT_SEQUENCE_EDITOR = "cp " .. parse.shell_quote(todo_path) }):await()
  end)
end

-- continue, skip: the rebase must be in progress
local function step(root, flag)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local gd, gerr = repo.git_dir(root):await()
    if not gd then
      return nil, gerr
    end
    if not read_state(gd) then
      return nil, errors.new("not_found", "no rebase in progress", { details = { root = root } })
    end
    -- the stopped commit keeps its message: no editor
    return rebase_cmd(root, gd, { "rebase", flag }, { GIT_EDITOR = "true" }):await()
  end)
end

--- Go on after a stop (once the conflicts are resolved and staged): the
--- stopped commit keeps its message. Resolves like `start`.
---@param root string
---@return gg.Task resolves with gg.git.RebaseResult
function M.continue(root)
  return step(root, "--continue")
end

--- Leave out the commit the rebase stopped at and go on. Resolves like
--- `start`.
---@param root string
---@return gg.Task resolves with gg.git.RebaseResult
function M.skip(root)
  return step(root, "--skip")
end

--- Stop the rebase: the branch goes back to where it was before.
---@param root string
---@return gg.Task resolves with true
function M.abort(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local gd, gerr = repo.git_dir(root):await()
    if not gd then
      return nil, gerr
    end
    if not read_state(gd) then
      return nil, errors.new("not_found", "no rebase in progress", { details = { root = root } })
    end
    local _, rerr = runner.run(root, { "rebase", "--abort" }, { write = true, slow = true }):await()
    if rerr then
      return nil, rerr
    end
    rmrf(gd .. "/" .. parse.DIR)
    return true
  end)
end

--- The rebase in progress, or false. When none is, the files gg wrote for
--- an earlier rebase are removed.
---@param root string
---@return gg.Task resolves with gg.git.RebaseState|false
function M.state(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local gd, gerr = repo.git_dir(root):await()
    if not gd then
      return nil, gerr
    end
    local st = read_state(gd)
    if not st then
      rmrf(gd .. "/" .. parse.DIR)
    end
    return st
  end)
end

--- The last rebase of the current branch, when it is the last change to
--- the branch (its reflog's newest entry ends a rebase); else false.
---@param root string
---@return gg.Task resolves with gg.git.RebaseUndo|false
function M.undo_target(root)
  local err = common.check_root(root)
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local head, herr = repo.head(root):await()
    if not head then
      return nil, herr
    end
    if not head.branch or not head.sha then
      return false
    end
    local res, rerr = runner.run(root, { "log", "-g", "-n", "2", "--format=%H%x1f%gs", "refs/heads/" .. head.branch, "--" }, { ok_codes = { 128 } }):await()
    if not res then
      return nil, rerr
    end
    if res.code ~= 0 then
      return false
    end
    local entries = {}
    for l in res.stdout:gmatch("[^\n]+") do
      local sha, subject = l:match("^(%x+)\31(.*)$")
      if sha then
        table.insert(entries, { sha = sha, subject = subject })
      end
    end
    local last, before = entries[1], entries[2]
    if not last or not before or last.sha ~= head.sha or not parse.is_finish(last.subject) then
      return false
    end
    return { branch = head.branch, from = last.sha, to = before.sha, subject = last.subject }
  end)
end

--- Undo a rebase (`undo_target`): the branch goes back to `target.to`
--- with `reset --keep`, which keeps local changes and refuses
--- (`conflict`) when they would be overwritten. Fails with `conflict` when
--- HEAD moved since `target` was read.
---@param root string
---@param target gg.git.RebaseUndo
---@return gg.Task resolves with true
function M.undo(root, target)
  local err = common.check_root(root)
  if not err and (type(target) ~= "table" or type(target.to) ~= "string" or type(target.from) ~= "string") then
    err = common.invalid("target", "must be what undo_target returned")
  end
  if not err then
    err = check_ref("target.to", target.to)
  end
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local head, herr = repo.head(root):await()
    if not head then
      return nil, herr
    end
    if head.sha ~= target.from or head.branch ~= target.branch then
      return nil, errors.new("conflict", "the branch changed since the rebase", { details = { head = head.sha, expected = target.from } })
    end
    local _, rerr = runner.run(root, { "reset", "--keep", target.to }, { write = true }):await()
    if rerr then
      return nil, rerr
    end
    return true
  end)
end

--- Fold the staged changes into commit `rev` of HEAD's history: an amend
--- for HEAD, else a commit of the staged changes and a rebase that folds
--- it into `rev` (local changes are stashed for it and restored). Fails
--- with `validation` when nothing is staged or `rev` is not on HEAD's
--- history or the commits above it contain a merge; the temporary commit
--- is removed again when the rebase cannot start. Resolves like `start`.
---@param root string
---@param rev string
---@return gg.Task resolves with gg.git.RebaseResult
function M.fixup(root, rev)
  local err = common.first(common.check_root(root), check_ref("rev", rev))
  if err then
    return task.failed(err)
  end
  return task.run(function()
    local staged, serr = runner.run(root, { "diff", "--cached", "--quiet" }, { ok_codes = { 1 } }):await()
    if not staged then
      return nil, serr
    end
    if staged.code == 0 then
      return nil, common.invalid("index", "nothing staged")
    end
    local head, herr = repo.head(root):await()
    if not head then
      return nil, herr
    end
    local target, terr = log.get(root, rev):await()
    if not target then
      return nil, terr
    end
    if target.sha == head.sha then
      local _, aerr = runner.run(root, { "commit", "--amend", "--no-edit", "--no-verify" }, { write = true, slow = true }):await()
      if aerr then
        return nil, aerr
      end
      return { done = true }
    end
    local anc = runner.run(root, { "merge-base", "--is-ancestor", target.sha, "HEAD" }, { ok_codes = { 1 } }):await()
    if not anc or anc.code ~= 0 then
      return nil, common.invalid("rev", target.short_sha .. " is not in the history of HEAD")
    end
    local parent = target.parents[1]
    local above, lerr = log.list_all(root, { rev = parent and (parent .. "..HEAD") or "HEAD", graph = true, limit = M.LIMIT }):await()
    if not above then
      return nil, lerr
    end
    for _, c in ipairs(above) do
      if #c.parents > 1 then
        return nil, common.invalid("rev", "the commits above " .. target.short_sha .. " contain a merge (" .. c.short_sha .. ")")
      end
    end
    local _, cerr = runner.run(root, { "commit", "--no-verify", "--file=-" }, { write = true, slow = true, stdin = "fixup! " .. target.subject .. "\n" }):await()
    if cerr then
      return nil, cerr
    end
    local temp, gerr = repo.head(root):await()
    if not temp then
      return nil, gerr
    end
    local steps = {}
    for i = #above, 1, -1 do
      local c = above[i]
      table.insert(steps, { action = "pick", sha = c.sha, subject = c.subject })
      if c.sha == target.sha then
        table.insert(steps, { action = "fixup", sha = temp.sha, subject = "fixup! " .. target.subject })
      end
    end
    local res, rerr = M.start(root, { steps = steps, upstream = parent, root = parent == nil, autostash = true }):await()
    if not res then
      -- take the temporary commit back; its changes stay staged
      local now = repo.head(root):await()
      if now and now.sha == temp.sha then
        runner.run(root, { "reset", "--soft", "HEAD~" }, { write = true }):await()
      end
      return nil, rerr
    end
    return res
  end)
end

return M
