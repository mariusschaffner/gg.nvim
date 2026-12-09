--- gg.ui.git.rebase: rebasing from the git screens.
---
--- `onto` (a branch: the branches view's `o`, `:GG rebase <ref>`, the merge
--- request's "Rebase locally") and `above` (a commit: `r` in the log and
--- the status) read the commits, refuse what cannot be rebased and open the
--- rebase editor (`gg.ui.git.rebase.view`). `fixup`, `reword` and `drop`
--- rewrite one commit at once, without the editor. `continue`, `skip` and
--- `abort` follow a rebase that stopped; `undo` takes the last one back.
--- See `docs/git_rebase_design_spec.md`.
local act = require("gg.ui.git.act")
local confirm = require("gg.ui.components.confirm")
local git = require("gg.git")
local model = require("gg.ui.git.rebase.model")
local picker = require("gg.ui.components.picker")

local task = git.task

local M = {}

local OTHER_OPERATIONS = { { "MERGE_HEAD", "merge" }, { "CHERRY_PICK_HEAD", "cherry-pick" }, { "REVERT_HEAD", "revert" } }

local function alive(ctx)
  return not ctx.alive or ctx.alive()
end

-- the screen the action ran from: the history changed under it (the
-- screens below reload when shown again, `stack:changed`)
local function reload(ctx)
  if not alive(ctx) then
    return
  end
  if ctx.reload then
    return ctx.reload()
  end
  local top = ctx.stack and ctx.stack:top()
  if top and top.refresh then
    pcall(top.refresh, top, { [act.CHANGED] = true })
  end
end

local function key(ctx, name)
  return picker.first_key(ctx.cfg.keymaps[name])
end

local function short(sha)
  return (sha or ""):sub(1, 7)
end

-- what stands in the way of any rebase: a detached HEAD, an operation in
-- progress. Resolves with { head, dirty } or a message.
local function precheck(ctx)
  return task.run(function()
    local root = ctx.root
    local res, err = task.all({ git.repo.head(root), git.repo.git_dir(root), git.status.get(root, { untracked = "no" }) }):await()
    if not res then
      return nil, err
    end
    local head, gd, status = res[1], res[2], res[3]
    if vim.uv.fs_stat(gd .. "/rebase-merge") or vim.uv.fs_stat(gd .. "/rebase-apply") then
      return { refuse = ("A rebase is already in progress · [%s] continue in the status"):format(key(ctx, "git_commit") or "c") }
    end
    for _, op in ipairs(OTHER_OPERATIONS) do
      if vim.uv.fs_stat(gd .. "/" .. op[1]) then
        return { refuse = ("A %s is in progress: finish or abort it first"):format(op[2]) }
      end
    end
    if head.detached then
      return { refuse = "Not on a branch: check out a branch first" }
    end
    if head.unborn then
      return { refuse = "The branch has no commits yet" }
    end
    local dirty = false
    for _, e in ipairs(status.entries or {}) do
      if e.conflicted then
        return { refuse = "Resolve the conflicts first" }
      end
      if e.kind ~= "untracked" and e.kind ~= "ignored" then
        dirty = true
      end
    end
    return { head = head, dirty = dirty }
  end)
end

-- the merges among the commits, as a refusal
local function merges_refusal(range)
  local m = range.merges[1]
  if not m then
    return nil
  end
  return ("The commits contain merges (%s %s): gg rebases straight histories only"):format(m.short_sha, m.subject)
end

-- push the editor on ctx.stack
local function editor(ctx, opts)
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return require("gg.ui.git.rebase.view").open(c, opts).screen
  end)
end

-- read, check, open: `spec` gives the range and the editor's mode
local function open(ctx, spec, range_opts)
  local t = task.run(function()
    local pre, err = precheck(ctx):await()
    if not pre then
      return nil, err
    end
    if pre.refuse then
      return pre
    end
    local range, rerr = git.rebase.range(ctx.root, range_opts):await()
    if not range then
      return nil, rerr
    end
    return { head = pre.head, dirty = pre.dirty, range = range }
  end)
  t:on_done(function(res, err)
    if not alive(ctx) then
      return
    end
    if err then
      return act.refuse(act.failure("Rebase", err))
    end
    if res.refuse then
      return act.refuse(res.refuse)
    end
    local range = res.range
    local why = merges_refusal(range)
    if why then
      return act.refuse(why)
    end
    if spec.check then
      why = spec.check(range, res.head)
      if why then
        return act.refuse(why)
      end
    end
    editor(ctx, {
      mode = spec.mode,
      upstream = range_opts.upstream,
      onto = range_opts.onto,
      onto_name = spec.onto_name,
      range = range,
      dirty = res.dirty,
      on_done = spec.on_done,
    })
  end)
  return t
end

--- Open the editor to rebase the current branch onto `ref` (a branch, a
--- tag, a remote branch, a commit).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param ref string
---@param opts? { on_done?: fun(res: gg.git.RebaseResult) }
---@return gg.Task
function M.onto(ctx, ref, opts)
  opts = opts or {}
  return open(ctx, {
    mode = "onto",
    onto_name = ref,
    on_done = opts.on_done,
    check = function(range, head)
      if ref == head.branch then
        return "That is the current branch"
      end
      if #range.commits == 0 then
        if range.onto and range.base == range.onto.sha then
          return ("Nothing to rebase: %s is up to date with %s"):format(head.branch, ref)
        end
        return ("Nothing to replay: every commit of %s is already in %s"):format(head.branch, ref)
      end
      return nil
    end,
  }, { upstream = ref })
end

--- Open the editor on the history above commit `c` (every commit of the
--- branch for the root commit).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param c gg.git.Commit
---@return gg.Task
function M.above(ctx, c)
  local root_commit = #c.parents == 0
  return open(ctx, {
    mode = root_commit and "root" or "above",
    check = function(range, head)
      if not root_commit and range.base ~= c.sha then
        return ("%s is not on %s"):format(c.short_sha, head.branch)
      end
      if #range.commits == 0 then
        return ("Nothing above %s to rebase"):format(c.short_sha)
      end
      return nil
    end,
  }, root_commit and { root = true } or { upstream = c.sha })
end

-- quick actions: the commits from `c` up (its parent is the base), checked
local function quick(ctx, c, what, run)
  local parent = c.parents[1]
  local t = task.run(function()
    local pre, err = precheck(ctx):await()
    if not pre then
      return nil, err
    end
    if pre.refuse then
      return pre
    end
    local range, rerr = git.rebase.range(ctx.root, parent and { upstream = parent } or { root = true }):await()
    if not range then
      return nil, rerr
    end
    return { head = pre.head, dirty = pre.dirty, range = range }
  end)
  t:on_done(function(res, err)
    if not alive(ctx) then
      return
    end
    if err then
      return act.refuse(act.failure(what, err))
    end
    if res.refuse then
      return act.refuse(res.refuse)
    end
    local range = res.range
    local found = false
    for _, x in ipairs(range.commits) do
      found = found or x.sha == c.sha
    end
    if not found then
      return act.refuse(("%s is not on %s"):format(c.short_sha, res.head.branch or "the current branch"))
    end
    local why = merges_refusal(range)
    if why then
      return act.refuse(why)
    end
    local pushed = 0
    for _ in pairs(range.pushed) do
      pushed = pushed + 1
    end
    local function go()
      run(range, res)
    end
    if pushed > 0 then
      return confirm.ask(("%s is already on %s. Rewriting it needs a force push. Go on?"):format(c.short_sha, range.upstream_branch or "the upstream"), go)
    end
    go()
  end)
  return t
end

-- the notice and the screens below after a quick action or a step
local function finish(ctx, what, done_msg)
  return function(res, err)
    if not alive(ctx) then
      return
    end
    if err then
      return act.refuse(act.failure(what, err))
    end
    if ctx.stack then
      ctx.stack:changed(act.CHANGED)
    end
    reload(ctx)
    if res and res.stopped then
      return act.notice(require("gg.ui.git.rebase.view").stop_notice(res, key(ctx, "git_commit")))
    end
    act.notice(done_msg)
  end
end

-- a rebase of `range` (from `c` up) with `c`'s step replaced
local function rewrite(ctx, range, pre, c, step, what, done_msg)
  local steps = {}
  for i = #range.commits, 1, -1 do
    local x = range.commits[i]
    if x.sha == c.sha then
      table.insert(steps, step)
    else
      table.insert(steps, { action = "pick", sha = x.sha, subject = x.subject })
    end
  end
  local parent = c.parents[1]
  return git.rebase
    .start(ctx.root, { steps = steps, upstream = parent, root = parent == nil or nil, autostash = pre.dirty })
    :on_done(finish(ctx, what, done_msg))
end

--- `F` on a commit: fold the staged changes into it.
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param c gg.git.Commit
---@return gg.Task|nil
function M.fixup(ctx, c)
  local t = git.status.get(ctx.root, { untracked = "no" })
  t:on_done(function(s, err)
    if not alive(ctx) then
      return
    end
    if err then
      return act.refuse(act.failure("Fix up", err))
    end
    local staged = false
    for _, e in ipairs(s.entries or {}) do
      staged = staged or (e.staged == true and not e.conflicted)
    end
    if not staged then
      return act.refuse(("Nothing staged · stage the changes to fold into %s"):format(c.short_sha))
    end
    quick(ctx, c, "Fix up", function()
      act.notice("Fixing up " .. c.short_sha .. "…")
      git.rebase.fixup(ctx.root, c.sha):on_done(finish(ctx, "Fix up", "Fixed up " .. c.short_sha))
    end)
  end)
  return t
end

--- `w` on a commit: write its new message, then rewrite it.
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param c gg.git.Commit
---@return gg.Task
function M.reword(ctx, c)
  return quick(ctx, c, "Reword", function(range, pre)
    require("gg.ui.git.commit.view").message(ctx, {
      label = "Reword " .. c.short_sha,
      message = model.commit_message(c),
      commits = { c },
      branch = pre.head.branch,
      on_save = function(msg)
        if msg == model.commit_message(c) then
          return act.notice("The message did not change")
        end
        if c.sha == pre.head.sha then
          return act.run({
            what = "Reword",
            stack = ctx.stack,
            alive = ctx.alive,
            done = function(_, err)
              if not err then
                reload(ctx)
              end
            end,
            task = function()
              return git.commit.create(ctx.root, msg, { amend = true, only = true })
            end,
            success = "Reworded " .. c.short_sha,
          })
        end
        rewrite(ctx, range, pre, c, { action = "reword", sha = c.sha, subject = c.subject, message = msg }, "Reword", "Reworded " .. c.short_sha)
      end,
    })
  end)
end

--- `d` on a commit: drop it (asks first).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param c gg.git.Commit
---@return gg.Task
function M.drop(ctx, c)
  return quick(ctx, c, "Drop", function(range, pre)
    confirm.ask(("Drop %s %s?"):format(c.short_sha, c.subject), function()
      rewrite(ctx, range, pre, c, { action = "drop", sha = c.sha, subject = c.subject }, "Drop", "Dropped " .. c.short_sha)
    end)
  end)
end

--- Continue the rebase in progress (refused while files are in conflict).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param conflicts? integer the conflicted files the caller knows of
---@return gg.Task|nil
function M.continue(ctx, conflicts)
  if conflicts and conflicts > 0 then
    act.refuse(("Resolve %d conflicted %s first ([%s] marks it resolved)"):format(conflicts, conflicts == 1 and "file" or "files", key(ctx, "git_stage") or "s"))
    return nil
  end
  act.notice("Continuing the rebase…")
  return git.rebase.continue(ctx.root):on_done(finish(ctx, "Continue", "Rebase finished"))
end

--- Skip the commit the rebase stopped at (asks first).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param st gg.git.RebaseState|nil the rebase in progress, for the question
function M.skip(ctx, st)
  local cur = st and st.done[#st.done]
  local what = cur and cur.sha and (short(cur.sha) .. (cur.subject and (" " .. cur.subject) or "")) or "the current commit"
  confirm.ask(("Skip %s? Its changes are lost"):format(what), function()
    git.rebase.skip(ctx.root):on_done(finish(ctx, "Skip", "Rebase finished"))
  end)
end

--- Abort the rebase in progress (asks first).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@param st gg.git.RebaseState|nil
function M.abort(ctx, st)
  local back = st and st.orig_head and (" " .. (st.branch or "HEAD") .. " goes back to " .. short(st.orig_head)) or ""
  confirm.ask("Abort the rebase?" .. back, function()
    act.run({
      what = "Abort",
      stack = ctx.stack,
      alive = ctx.alive,
      done = function(_, err)
        if not err then
          reload(ctx)
        end
      end,
      task = function()
        return git.rebase.abort(ctx.root)
      end,
      success = "Rebase aborted",
    })
  end)
end

--- Undo the last rebase of the current branch (asks first).
---@param ctx gg.ui.git.Ctx|{ alive?: fun(): boolean }
---@return gg.Task
function M.undo(ctx)
  local t = git.rebase.undo_target(ctx.root)
  t:on_done(function(target, err)
    if not alive(ctx) then
      return
    end
    if err then
      return act.refuse(act.failure("Undo", err))
    end
    if not target then
      return act.refuse("The last change to the branch was not a rebase")
    end
    confirm.ask(("Undo the rebase? %s goes back to %s"):format(target.branch, short(target.to)), function()
      act.run({
        what = "Undo",
        stack = ctx.stack,
        alive = ctx.alive,
        done = function(_, err)
          if not err then
            reload(ctx)
          end
        end,
        task = function()
          return git.rebase.undo(ctx.root, target)
        end,
        success = ("%s is back at %s"):format(target.branch, short(target.to)),
      })
    end)
  end)
  return t
end

--- Open a new git stack with the status at the bottom and the editor
--- onto `ref` on top (`:GG rebase <ref>`; the merge request view).
---@param root string
---@param ref string
---@param mode? "onto"|"above" "above": `ref` is a commit of the branch
function M.start_stack(root, ref, mode)
  require("gg.ui.highlights").setup()
  local stack = require("gg.ui.components.stack").new()
  local ctx = { stack = stack, cfg = require("gg.ui.config").get(), root = root }
  stack:push(function(s)
    ctx.stack = s
    return require("gg.ui.git.status.view").open(ctx).screen
  end)
  local c = vim.tbl_extend("force", {}, ctx, {
    alive = function()
      return not stack:is_closed()
    end,
  })
  if mode == "above" then
    git.log.get(root, ref):on_done(function(commit, err)
      if err then
        return act.refuse(act.failure("Rebase", err))
      end
      M.above(c, commit)
    end)
  else
    M.onto(c, ref)
  end
end

return M
