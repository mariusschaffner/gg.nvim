--- The git status screen (`:GG`): the branch and HEAD in the header, the
--- conflicts, untracked, unstaged and staged files, the stashes and the
--- recent commits below (see `docs/git_status_design_spec.md`).
---
--- Files are staged, unstaged and discarded whole, by hunk (in a file's
--- inline diff, `<Tab>`) or by the lines selected in visual mode. `c`
--- commits in a popup beside the staged changes, `C` amends. The screen refreshes after
--- each change, when a buffer is written and when Neovim gets the focus
--- back (while covered by another screen it waits), and whenever it is on
--- top again.
---
--- With a GitLab project for the repository (a remote on a configured
--- host), the header shows the current branch's merge request and
--- pipeline: `gm` opens the merge request (or creates one), `gp` the
--- pipeline, `gx` the merge request in the browser. The first push of a
--- branch offers to create its merge request.
local act = require("gg.ui.git.act")
local actions = require("gg.ui.runtime.actions")
local confirm = require("gg.ui.components.confirm")
local gdiff = require("gg.diff")
local git = require("gg.git")
local gitlab = require("gg.ui.git.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.runtime.host")
local model = require("gg.ui.git.status.model")
local keymap = require("gg.ui.lib.keymap")
local operation = require("gg.ui.git.operation")
local progress = require("gg.ui.git.operation.progress")
local rebase = require("gg.ui.git.rebase")
local ref = require("gg.ui.git.ref")
local remote = require("gg.ui.git.remote")
local render = require("gg.ui.git.status.render")
local source = require("gg.ui.git.source")
local upstream = require("gg.ui.git.upstream")

local task = git.task

local M = {}

M.TAB = "main"
M.DEBOUNCE_MS = 200
--- The most recent commits read at least; more when the window is taller
--- (they fill the room the other sections leave).
M.COMMITS = render.MIN_COMMITS
--- The most commits not pulled yet shown above HEAD in the recent commits.
M.INCOMING = 5

---@class gg.ui.git.Ctx
---@field stack gg.ui.Stack
---@field cfg gg.ui.Config
---@field root string the repository's root
---@field now? fun(): integer epoch seconds (tests)
---@field reload? fun() reload the screen an action ran from (rebase actions)

---@class gg.ui.git.StatusView
---@field ctx gg.ui.git.Ctx
---@field root string
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field data gg.ui.git.StatusData
local View = {}
View.__index = View
M.View = View

local function fk(k)
  return keymap.first(k)
end

local VERB = { stage = "Stage", unstage = "Unstage", discard = "Discard" }

-- the action that calls `method` with `arg`; one with a `menu` says there
-- with `hint` whether it does something on this row
local function call(key, desc, method, arg, menu, hint)
  return {
    key = key,
    desc = desc,
    menu = menu,
    hint = hint,
    run = function(v)
      v[method](v, arg)
    end,
  }
end

-- `s`, `u`, `x`: on the row under the cursor, or on the selected lines
local function change(key, action)
  return {
    key = key,
    desc = VERB[action],
    visual_desc = VERB[action] .. " the selection",
    run = function(v)
      v:apply(action)
    end,
    visual = function(v, first, last)
      v:apply_lines(action, first, last)
    end,
  }
end

local function stash(key, desc, method, arg, label)
  return call(key, desc, method, arg, "Stash", function(_, where)
    return where == "item:stashes" and label or nil
  end)
end

-- the branch's things on GitLab, when the repository has a project there
local function on_gitlab(label)
  return function(v)
    return v.target and label or nil
  end
end

--- The keys. Which of them the footer shows, and what they are called
--- there, depends on the row under the cursor: `View:hints`.
---@type gg.ui.Action[]
M.ACTIONS = {
  change("git_stage", "stage"),
  change("git_unstage", "unstage"),
  change("git_discard", "discard"),
  { lhs = "V", desc = "Select lines" },
  call("git_stage_all", "Stage everything", "stage_all"),
  call("git_unstage_all", "Unstage everything", "unstage_all"),
  call("git_inline_diff", "Show or hide the diff; fold a section", "tab"),
  call("toggle_fold", "Fold the section", "toggle_fold"),
  {
    key = "open_item",
    desc = "Open the diff",
    visual_desc = "Diff of the selected commits",
    run = function(v)
      v:open()
    end,
    visual = function(v, first, last)
      v:compare(first, last)
    end,
  },
  call("open_file", "Edit the file", "edit_file"),
  call("git_commit", "Commit", "commit", false, "Commit", function(v)
    local op = v.data.op
    if op then
      return op.kind == "merge" and "Commit the merge" or "Continue the " .. (progress.NOUN[op.kind] or op.kind)
    end
    return model.staged_count(v.data.sections) > 0 and "Commit" or nil
  end),
  call("git_amend", "Amend the last commit", "commit", true, "Commit", "Amend the last commit"),
  {
    key = "git_stash",
    menu = "Stash",
    desc = "Stash: the file, the section, or every change",
    hint = function(v)
      return not model.clean(v.data.sections) and "Stash" or nil
    end,
    visual_desc = "Stash the selected files",
    run = function(v)
      v:stash()
    end,
    visual = function(v, first, last)
      v:stash(first, last)
    end,
  },
  stash("git_stash_apply", "Apply the stash", "apply_stash", false, "Apply"),
  stash("git_stash_pop", "Pop the stash", "apply_stash", true, "Pop"),
  stash("git_stash_drop", "Drop the stash", "drop_under", nil, "Drop"),
  stash("git_stash_rename", "Rename the stash", "rename_stash", nil, "Rename"),
  stash("git_stash_branch", "A new branch from the stash", "branch_stash", nil, "New branch from it"),
  call("git_branches", "The branches", "branches", nil, "Branch", "All branches"),
  call("git_new_branch", "A new branch from HEAD", "new_branch", nil, "Branch", "New branch"),
  call("git_log", "Log", "log"),
  call("git_blame", "Blame the file", "blame"),
  call("git_fetch", "Fetch", "fetch"),
  call("git_pull", "Pull", "pull"),
  call("git_push", "Push", "push"),
  call("git_mr", "The branch's merge request", "_mr", false, "GitLab", on_gitlab("Merge request")),
  call("git_pipeline", "The branch's pipeline", "_pipeline", nil, "GitLab", on_gitlab("Pipeline")),
  call("git_browse", "The merge request in the browser", "_mr", true, "GitLab", on_gitlab("In the browser")),
  -- rebasing from a commit is the log's (`l`)
  call("git_rebase_onto", "Rebase the branch onto another", "rebase_onto", nil, "Rebase", "Onto…"),
  {
    key = "git_rebase_undo",
    menu = "Rebase",
    desc = "Undo the last rebase",
    hint = "Undo the last rebase",
    run = function(v)
      rebase.undo(v:_rebase_ctx())
    end,
  },
}

--- Open the status screen on `ctx.stack` (as its first screen, or on top).
---@param ctx gg.ui.git.Ctx
---@return gg.ui.git.StatusView
function M.open(ctx)
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    root = ctx.root,
    data = { root = ctx.root, sections = {}, folded = {}, expanded = {}, now = os.time() },
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "git_status",
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
    -- a merge request or pipeline changed in a screen above: ask GitLab
    -- again (the repository itself is read again on resume)
    on_change = function(kinds)
      if kinds.merge_request or kinds.pipeline then
        self.gitlab_at = nil
        self:_gitlab()
      end
    end,
  })
  self.screen = self.h.screen
  -- on top again: the screens above may have changed the repository
  self.h.scope:on_resume(function()
    self:load()
  end)
  self.h:actions(M.ACTIONS, self, {
    footer = false,
    where = function()
      return self:_context()
    end,
  })
  self:_watch()
  self:render()
  self:load()
  return self
end

---@private
function View:_now()
  return self.ctx.now and self.ctx.now() or os.time()
end

---@private
function View:_alive()
  return not self.h.closed
end

-- refresh on writes and focus, debounced; not while covered. The hints
-- follow the cursor.
---@private
function View:_watch()
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = self.h.augroup,
    buffer = self.h:buf(M.TAB),
    callback = function()
      self:_hints()
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWritePost", "FocusGained" }, {
    group = self.h.augroup,
    callback = function()
      -- covered: it reloads when shown again
      if not self.h.scope.suspended then
        self.h.scope:after("poke", M.DEBOUNCE_MS, function()
          self:load()
        end)
      end
    end,
  })
end

-- ---------------------------------------------------------------- loading

--- (Re)load the status, stashes, recent commits and the operation state.
function View:load()
  local root = self.root
  -- enough commits to fill the window even when they are all there is
  local commits = math.max(M.COMMITS, self.h:content_height())
  self.commits_read = commits
  self.h.scope:run(
    "load",
    task.run(function()
      local res, err = task.all({
        git.status.get(root),
        git.stash.list(root),
        git.log.list(root, { per_page = commits, graph = true }),
        git.operation.state(root),
      }):await()
      if not res then
        return nil, err
      end
      local up = upstream.read(root, res[1].branch, M.INCOMING, { unpushed = true }):await()
      return {
        up = up,
        status = res[1],
        stashes = res[2],
        commits = res[3].items,
        more = res[3].next ~= nil,
        op = res[4] or nil,
      }
    end),
    function(res, err)
      local d = self.data
      if err then
        d.err = err.message or tostring(err)
        return self:render()
      end
      d.err = nil
      d.status = res.status
      d.stashes = res.stashes
      d.unpushed = res.up.unpushed
      d.head = res.commits[1]
      self.more_commits = res.more
      d.op = res.op
      d.operation = nil
      local section
      if res.op then
        local conflicts = 0
        for _, e in ipairs(res.status.entries or {}) do
          if e.conflicted then
            conflicts = conflicts + 1
          end
        end
        d.conflicts = conflicts
        section = { title = progress.title(res.op), count = progress.count(res.op), items = progress.items(res.op, conflicts) }
        d.operation = progress.status_word(res.op)
      end
      d.ahead = res.up and res.up.ahead or nil
      d.sections = model.sections(res.status, res.stashes, res.commits, section, res.up and res.up.incoming or nil)
      self:_gitlab()
      -- inline diffs follow their files, or go
      local keep = {}
      for _, s in ipairs(d.sections) do
        for _, item in ipairs(s.items) do
          if d.expanded[item.key] then
            keep[item.key] = item
          end
        end
      end
      for key in pairs(d.expanded) do
        if not keep[key] then
          d.expanded[key] = nil
        end
      end
      for _, item in pairs(keep) do
        self:_load_inline(item)
      end
      self:render()
      if not self.placed then
        self.placed = true
        self:_first_item()
      end
      if self.after_load then
        local f = self.after_load
        self.after_load = nil
        f()
      end
    end
  )
end

-- the current branch's merge request and pipeline: when the branch or HEAD
-- changes, and otherwise at most every `gitlab.TTL` seconds
---@private
function View:_gitlab()
  local d = self.data
  if self.target == false or not d.status then
    return
  end
  if self.target == nil then
    if not self.h.scope:busy("gitlab_target") then
      self.h.scope:run("gitlab_target", gitlab.target(self.root), function(t)
        self.target = t or false
        if t then
          self:_gitlab()
          self:render()
        end
      end)
    end
    return
  end
  local b = d.status.branch
  local branch = not b.detached and b.oid and b.head or nil
  if not branch then
    d.gitlab = nil
    return
  end
  local gl = d.gitlab
  local fresh = gl and gl.branch == branch and self.gitlab_head == b.oid and self.gitlab_at and (self:_now() - self.gitlab_at) < gitlab.TTL
  if fresh then
    return
  end
  if not gl or gl.branch ~= branch then
    d.gitlab = { status = "loading", branch = branch }
  else
    gl.status = "loading"
  end
  self.gitlab_at, self.gitlab_head = self:_now(), b.oid
  self.h.scope:run("gitlab", gitlab.branch(self.target, branch), function(info, err)
    local cur = self.data.gitlab
    if not cur or cur.branch ~= branch then
      return
    end
    if err then
      cur.status, cur.err = "error", err.message or tostring(err)
    else
      self.data.gitlab = { status = "ready", branch = branch, mr = info.mr, pipeline = info.pipeline }
    end
    self:render()
  end)
end

-- the inline diff of a file row
---@private
function View:_load_inline(item)
  local d, root = self.data, self.root
  local key = item.key
  d.expanded[key] = d.expanded[key] or { status = "loading" }
  local t
  if item.section == "untracked" then
    t = task.run(function()
      local diff = source.added_diff(root .. "/" .. item.path)
      return { { old_path = item.path, new_path = item.path, status = "A", diff = diff or "", binary = diff == nil, additions = 0, deletions = 0 } }
    end)
  else
    local paths = { item.path }
    if item.orig_path then
      table.insert(paths, item.orig_path)
    end
    t = item.section == "staged" and git.diff.index(root, { paths = paths }) or git.diff.worktree(root, { paths = paths })
  end
  self.h.scope:run("inline:" .. key, t, function(sections, err)
    if not d.expanded[key] then
      return
    end
    if err then
      d.expanded[key] = { status = "error", err = err.message or tostring(err) }
      return self:render()
    end
    local sec
    for _, s in ipairs(sections or {}) do
      if s.new_path == item.path or s.old_path == item.path then
        sec = s
      end
    end
    d.expanded[key] = { status = "ready", section = sec, hunks = sec and not sec.binary and gdiff.parse(sec.diff) or {} }
    self:render()
  end)
end

-- ---------------------------------------------------------------- drawing

-- what the row under the cursor is, for the hints: "section:<key>",
-- "item:<section>", "open:<section>" (a file with its diff shown),
-- "diff:<section>" (a line of an inline diff), "none"
---@private
function View:_context()
  local info = self.h:current()
  if not info then
    return "none"
  end
  if info.kind == "section" then
    return "section:" .. info.section
  end
  local item = info.item
  if not item then
    return "none"
  end
  if info.kind == "item" then
    return (self.data.expanded[item.key] and "open:" or "item:") .. item.section
  end
  return "diff:" .. item.section
end

--- The key hints: first the keys that do something on the row under the
--- cursor, then what the repository can do now: commit (something
--- staged) or continue (an operation in progress), fetch, pull (commits
--- not pulled), push (commits not pushed, or a branch never pushed).
---@param context? string default: the row under the cursor (`View:_context`)
---@return { key: string|nil, desc: string }[]
function View:hints(context)
  context = context or self:_context()
  local kind, section = context:match("^(%w+):?(%w*)$")
  local wanted = {}
  local function add(key, desc, full)
    table.insert(wanted, { key, desc, full = full })
  end
  local function hints()
    return self.h:with_help(actions.pick(M.ACTIONS, self.h.keys, wanted))
  end
  local files = section == "untracked" or section == "unstaged" or section == "staged"
  local op = self.data.op
  local busy = op ~= nil
  if section == "operation" then
    add("git_commit", op and op.kind == "merge" and "Commit the merge" or "Continue", true)
    if not (op and op.kind == "merge") then
      add("git_stage", "Skip")
    end
    add("git_discard", "Abort")
    if kind == "item" then
      add("open_item", "Diff")
    end
    add("git_fetch", "Fetch")
    return hints()
  end
  if kind == "section" then
    if section == "untracked" or section == "unstaged" then
      add("git_stage", "Stage all")
      add("git_discard", section == "untracked" and "Delete all" or "Discard all")
      add("git_stash", "Stash")
    elseif section == "staged" then
      add("git_unstage", "Unstage all")
      add("git_stash", "Stash")
    elseif section == "stashes" then
      add("git_stash", "Stash")
    elseif section == "commits" then
      add("git_log", "Log")
    elseif section == "conflicts" then
      add("open_item", "Resolve")
    end
    add("git_inline_diff", "Fold")
  elseif section == "conflicts" then
    add("open_item", "Resolve")
    add("open_file", "Edit")
    add("git_stage", "Mark resolved")
  elseif section == "stashes" then
    add("open_item", "Diff")
    add("git_stash_apply", "Apply")
    add("git_discard", "Drop")
  elseif section == "commits" then
    add("open_item", "Diff")
    add("git_log", "Log")
    if self.target then
      add("git_mr", "Merge request")
    end
  elseif files and (kind == "item" or kind == "open") then
    if section == "staged" then
      add("git_unstage", "Unstage")
    else
      add("git_stage", "Stage")
      add("git_discard", section == "untracked" and "Delete" or "Discard")
    end
    add("git_inline_diff", kind == "open" and "Hide diff" or "Diff")
    add("open_item", "Diff view")
    add("git_stash", "Stash")
    add("open_file", "Edit")
    if section ~= "untracked" then
      add("git_blame", "Blame")
      add("git_log", "History")
    end
  elseif files and kind == "diff" then
    if section == "staged" then
      add("git_unstage", "Unstage hunk")
    elseif section == "untracked" then
      add("git_stage", "Stage")
    else
      add("git_stage", "Stage hunk")
      add("git_discard", "Discard hunk")
    end
    if section ~= "untracked" then
    end
    add("git_inline_diff", "Hide diff")
    add("open_file", "Edit here")
  end
  if busy then
    add("git_commit", op.kind == "merge" and "Commit the merge" or "Continue", true)
  elseif model.staged_count(self.data.sections) > 0 then
    add("git_commit", "Commit")
  end
  add("git_fetch", "Fetch")
  local b = self.data.status and self.data.status.branch
  if not busy and b and not b.detached and b.oid then
    if (b.behind or 0) > 0 then
      add("git_pull", "Pull")
    end
    if (b.upstream and (b.ahead or 0) > 0) or (not b.upstream and self.data.unpushed) then
      add("git_push", "Push")
    end
  end
  return hints()
end

-- the footer's hints; on a cursor move only when the kind of row changed
---@private
function View:_hints(force)
  local context = self:_context()
  if context == self.hint_context and not force then
    return
  end
  self.hint_context = context
  self.h:set_hints(M.TAB, self:hints(context))
end

-- the place of the cursor, to find it again after a redraw
local function anchor(info)
  if not info then
    return nil
  end
  if info.item then
    return { key = info.item.key, kind = info.kind, hunk = info.hunk, line = info.line }
  end
  if info.kind == "section" then
    return { section = info.section }
  end
  return nil
end

local function find(rows, count, a)
  if not a then
    return nil
  end
  local item_row
  for lnum = 1, count do
    local r = rows[lnum]
    if r then
      if a.section and r.kind == "section" and r.section == a.section then
        return lnum
      end
      if a.key and r.item and r.item.key == a.key then
        if r.kind == a.kind and r.hunk == a.hunk and r.line == a.line then
          return lnum
        end
        if r.kind == "item" then
          item_row = lnum
        end
      end
    end
  end
  return item_row
end

--- Redraw the header and the content; the cursor stays on its file.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  self.data.now = self:_now()
  self.data.rows = h:content_height() - 1
  -- taller than when the commits were read: read more to fill it
  if self.more_commits and self.commits_read and h:content_height() > self.commits_read and not self.h.scope:busy("load") then
    self.commits_read = h:content_height()
    vim.schedule(function()
      if not h.closed and not self.h.scope.suspended then
        self:load()
      end
    end)
  end
  local info, lnum = h:current()
  local a = anchor(info)
  local body, title = render.header(self.data, h:header_width())
  h:set_header(body, title)
  h:set_content(M.TAB, render.content(self.data, h:content_width()))
  local d = h.docs[h:buf(M.TAB)]
  local at = d and find(d.rows, #d.lines, a)
  if at then
    h:set_cursor(at)
  elseif lnum then
    h:set_cursor(lnum)
  end
  self:_hints(true)
end

-- the cursor on the first file (or stash, or commit: HEAD, not the
-- incoming commits above it)
---@private
function View:_first_item()
  local h = self.h
  local d = h.docs[h:buf(M.TAB)]
  for lnum = 1, d and #d.lines or 0 do
    local r = d.rows[lnum]
    if r and r.kind == "item" and not r.item.incoming then
      h:set_cursor(lnum)
      return self:_hints()
    end
  end
end

-- ---------------------------------------------------------------- rows

-- the section of a row (a section header, or the section of its item)
---@private
function View:_section(info)
  local key = info and (info.section or (info.item and info.item.section))
  for _, s in ipairs(self.data.sections) do
    if s.key == key then
      return s
    end
  end
  return nil
end

-- the inline diff part under the cursor: the item, its expanded diff, the hunk index
---@private
function View:_hunk(info)
  if not info or (info.kind ~= "hunk" and info.kind ~= "diff") then
    return nil
  end
  local exp = self.data.expanded[info.item.key]
  if not exp or exp.status ~= "ready" or not exp.hunks[info.hunk] then
    return nil
  end
  return info.item, exp, info.hunk
end

-- rows between buffer lines `first` and `last`
---@private
function View:_rows(first, last)
  local d = self.h.docs[self.h:buf(M.TAB)]
  local out = {}
  for lnum = first, last do
    local r = d and d.rows[lnum]
    if r then
      table.insert(out, r)
    end
  end
  return out
end

-- ---------------------------------------------------------------- changes

-- run a change, then reload
---@private
function View:_change(what, start, success)
  return act.run({
    what = what,
    task = start,
    stack = self.ctx.stack,
    alive = function()
      return self:_alive()
    end,
    success = success,
    done = function()
      self:load()
    end,
  })
end

-- stage, unstage or discard the files `items` of one section
---@private
function View:_files(action, items)
  local root = self.root
  local section = items[1].section
  local paths = {}
  for _, it in ipairs(items) do
    table.insert(paths, it.path)
    if action == "unstage" and it.orig_path then
      table.insert(paths, it.orig_path)
    end
  end
  local names = #items == 1 and items[1].path or ("%d files"):format(#items)
  if action == "stage" then
    if section == "staged" then
      return act.refuse("Already staged")
    end
    return self:_change("Stage", function()
      return git.stage.add(root, paths)
    end)
  elseif action == "unstage" then
    if section ~= "staged" then
      return act.refuse("Not staged")
    end
    return self:_change("Unstage", function()
      return git.stage.reset(root, paths)
    end)
  end
  if section == "staged" then
    return act.refuse(("Unstage it first ([%s])"):format(fk(self.h.keys.git_unstage)))
  elseif section == "conflicts" then
    return act.refuse("Resolve the conflict in the file, then stage it")
  elseif section == "untracked" then
    return confirm.ask(("Delete the untracked %s?"):format(#items == 1 and items[1].path or names), function()
      self:_change("Delete", function()
        return git.stage.clean(root, paths)
      end, "Deleted " .. names)
    end)
  end
  confirm.ask(("Discard the changes to %s? This cannot be undone."):format(names), function()
    self:_change("Discard", function()
      return git.stage.discard(root, paths)
    end, "Discarded the changes to " .. names)
  end)
end

-- stage, unstage or discard parts of one file's inline diff
---@private
function View:_parts(action, item, exp, parts)
  if item.section == "untracked" then
    if action == "stage" then
      return self:_files("stage", { item })
    end
    return self:_files(action, { item })
  end
  local ok = (action == "unstage") == (item.section == "staged")
  if not ok then
    return act.refuse(action == "unstage" and "Not staged" or ("Unstage it first ([%s])"):format(fk(self.h.keys.git_unstage)))
  end
  if not exp.section or exp.section.binary then
    return act.refuse("A binary file cannot be changed in parts")
  end
  if #parts == 0 then
    return act.refuse("No changed line selected")
  end
  local function run()
    self:_change(VERB[action], function()
      return git.stage.hunks(self.root, exp.section, parts, action)
    end)
  end
  if action == "discard" then
    return confirm.ask("Discard the selected changes? This cannot be undone.", run)
  end
  run()
end

--- `s`, `u` or `x` on the row under the cursor.
---@param action "stage"|"unstage"|"discard"
function View:apply(action)
  if not self.data.status then
    return act.refuse("Still loading")
  end
  local info = self.h:current()
  local s = self:_section(info)
  if s and s.key == "operation" and self.data.op then
    if action == "stage" then
      return operation.skip(self:_rebase_ctx(), self.data.op)
    elseif action == "discard" then
      return operation.abort(self:_rebase_ctx(), self.data.op)
    end
    return act.refuse("Nothing to unstage here")
  end
  local item, exp, hi = self:_hunk(info)
  if item then
    return self:_parts(action, item, exp, { { hunk = exp.hunks[hi] } })
  end
  if info and info.kind == "item" and info.item.stash then
    if action == "discard" then
      return self:drop_stash(info.item.stash)
    end
    return act.refuse("A stash is applied with [" .. fk(self.h.keys.git_stash_apply) .. "]")
  end
  if info and info.kind == "item" and info.item.path then
    return self:_files(action, { info.item })
  end
  if info and info.kind == "section" then
    local s = self:_section(info)
    if s and s.items[1] and s.items[1].path then
      return self:_files(action, s.items)
    end
  end
  act.refuse("Nothing to " .. action .. " here")
end

--- `<CR>` in visual mode: the diff of the recent commits on rows
--- `first..last` (`gg.ui.git.compare`).
---@param first integer
---@param last integer
function View:compare(first, last)
  local commits, seen = {}, {}
  for _, r in ipairs(self:_rows(first, last)) do
    local c = r.item and r.item.commit
    if c and not seen[c.sha] then
      seen[c.sha] = true
      table.insert(commits, c)
    end
  end
  if #commits == 0 then
    return act.refuse("Select recent commits to compare")
  end
  local ctx = { stack = self.ctx.stack, cfg = self.ctx.cfg, now = self.ctx.now }
  require("gg.ui.git.compare").open(ctx, self.root, commits, function()
    return self:_alive()
  end)
end

--- `s`, `u` or `x` on the lines `first..last` (visual mode): the selected
--- lines of one inline diff, or the selected files of one section.
---@param action "stage"|"unstage"|"discard"
---@param first integer
---@param last integer
function View:apply_lines(action, first, last)
  if not self.data.status then
    return act.refuse("Still loading")
  end
  local rows = self:_rows(first, last)
  local item, sel = nil, {}
  for _, r in ipairs(rows) do
    if r.kind == "diff" then
      if item and r.item.key ~= item.key then
        return act.refuse("Select lines of one file")
      end
      item = r.item
      local exp = self.data.expanded[item.key]
      local l = exp and exp.hunks and exp.hunks[r.hunk] and exp.hunks[r.hunk].lines[r.line]
      if l and l.kind ~= "context" then
        table.insert(sel, { hunk = r.hunk, line = r.line })
      end
    end
  end
  if item then
    local exp = self.data.expanded[item.key]
    return self:_parts(action, item, exp, model.parts(exp.hunks, sel))
  end
  local files, section = {}, nil
  for _, r in ipairs(rows) do
    if r.kind == "item" and r.item.path then
      if section and r.item.section ~= section then
        return act.refuse("Select files of one section")
      end
      section = r.item.section
      table.insert(files, r.item)
    end
  end
  if #files == 0 then
    return act.refuse("No file selected")
  end
  self:_files(action, files)
end

--- `S`: stage everything (untracked files included).
function View:stage_all()
  self:_change("Stage", function()
    return git.stage.add(self.root, nil)
  end)
end

--- `U`: unstage everything.
function View:unstage_all()
  if model.staged_count(self.data.sections) == 0 then
    return act.refuse("Nothing staged")
  end
  self:_change("Unstage", function()
    return git.stage.reset(self.root, nil)
  end)
end

--- `=`: show or hide the diff of the file under the cursor.
function View:toggle_inline()
  local info = self.h:current()
  local item = info and info.item
  if not item or not item.path then
    return act.refuse("Put the cursor on a file")
  end
  if item.section == "conflicts" then
    return act.refuse(("Resolve the conflict in the file ([%s])"):format(fk(self.h.keys.open_file)))
  end
  local d = self.data
  if d.expanded[item.key] then
    d.expanded[item.key] = nil
    self.h.scope:cancel("inline:" .. item.key)
    -- back to the file's row
    self:render()
    local doc = self.h.docs[self.h:buf(M.TAB)]
    local at = doc and find(doc.rows, #doc.lines, { key = item.key, kind = "item" })
    if at then
      self.h:set_cursor(at)
    end
    return self:_hints()
  end
  self:_load_inline(item)
  self:render()
end

--- `<Tab>` / `=`: on a file or its diff, show or hide the diff under the
--- file; on a section's title, fold the section.
function View:tab()
  local info = self.h:current()
  if info and info.kind == "section" then
    return self:toggle_fold()
  end
  local item = info and info.item
  if item and (item.stash or item.commit) then
    return act.refuse(("Open it with [%s]"):format(fk(self.h.keys.open_item)))
  end
  self:toggle_inline()
end

--- `za`: fold the section under the cursor (on an inline diff: hide it).
function View:toggle_fold()
  local info = self.h:current()
  if info and (info.kind == "hunk" or info.kind == "diff" or info.kind == "diff_note") then
    return self:toggle_inline()
  end
  local s = self:_section(info)
  if not s then
    return
  end
  self.data.folded[s.key] = not self.data.folded[s.key] or nil
  self:render()
  local d = self.h.docs[self.h:buf(M.TAB)]
  local at = d and find(d.rows, #d.lines, { section = s.key })
  if at then
    self.h:set_cursor(at)
  end
  self:_hints()
end

--- `<CR>`: the diff viewer on the file's section, the stash or the commit;
--- on a conflict, the conflicts in the merge layout.
function View:open()
  local info = self.h:current()
  local item = info and info.item
  local ctx = { stack = self.ctx.stack, cfg = self.ctx.cfg }
  if item and item.progress then
    local sha = item.progress.step.sha
    if not sha then
      return act.refuse("No commit on this step")
    end
    return git.log.get(self.root, sha):on_done(function(c, err)
      if err or self.h.closed then
        return err and act.refuse(act.failure("Diff", err))
      end
      source.open(ctx, { root = self.root, kind = "commit", rev = c.sha, commit = c })
    end)
  end
  if item and item.stash then
    return source.open(ctx, { root = self.root, kind = "stash", rev = item.stash.sha, stash = item.stash })
  end
  if item and item.commit then
    return source.open(ctx, { root = self.root, kind = "commit", rev = item.commit.sha, commit = item.commit })
  end
  local section = item and item.section or (info and info.section)
  if section == "conflicts" then
    -- the merge layout of the diff viewer, on the file under the cursor
    return require("gg.ui.git.resolve").open(ctx, { root = self.root, path = item and item.path or nil })
  end
  if section == "staged" then
    return source.open(ctx, { root = self.root, kind = "index", path = item and item.path })
  end
  if section == "unstaged" or section == "untracked" then
    return source.open(ctx, { root = self.root, kind = "worktree", path = item and item.path })
  end
  if section == "commits" then
    return self:log()
  end
end

--- `o`: edit the file under the cursor (closes the screens).
function View:edit_file()
  local info = self.h:current()
  local item = info and info.item
  if not item or not item.path then
    return act.refuse("Put the cursor on a file")
  end
  if item.entry and item.entry.worktree == "D" then
    return act.refuse("The file was deleted")
  end
  local lnum
  if info.kind == "diff" then
    local exp = self.data.expanded[item.key]
    local l = exp and exp.hunks and exp.hunks[info.hunk] and exp.hunks[info.hunk].lines[info.line]
    lnum = l and (l.new_line or l.old_line) or nil
  elseif info.kind == "hunk" then
    local exp = self.data.expanded[item.key]
    lnum = exp and exp.hunks and exp.hunks[info.hunk] and exp.hunks[info.hunk].new_start or nil
  end
  act.edit_file(self.ctx.stack, self.root, item.path, lnum)
end

-- ---------------------------------------------------------------- commit

--- `c` (or `C` with `amend`): the commit popup (`gg.ui.git.commit.view`),
--- with the staged changes beside the message.
---@param amend? boolean
function View:commit(amend)
  local h = self.h
  if h.editing then
    return act.refuse("Finish the current edit first")
  end
  local d = self.data
  if not d.status then
    return act.refuse("Still loading")
  end
  if not amend and d.op then
    return operation.continue(self:_rebase_ctx(), d.op, d.conflicts)
  end
  if amend and not d.head then
    return act.refuse("No commit to amend yet")
  end
  if not amend and model.staged_count(d.sections) == 0 then
    return act.refuse(("Nothing staged · [%s] stages the file under the cursor"):format(fk(h.keys.git_stage)))
  end
  local b = d.status.branch
  require("gg.ui.git.commit.view").open(
    { stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now },
    { amend = amend, head = d.head, branch = not b.detached and b.oid and b.head or nil }
  )
end

-- ---------------------------------------------------------------- stashes

--- `Z`: stash (asks for a message) the file under the cursor, the files
--- selected (`first..last`), the changes of the section whose title is
--- under the cursor, else every change (`model.stash_plan`).
---@param first? integer
---@param last? integer
function View:stash(first, last)
  if model.clean(self.data.sections) then
    return act.refuse("Nothing to stash")
  end
  local files, section = {}, nil
  if first then
    for _, r in ipairs(self:_rows(first, last)) do
      local it = r.kind == "item" and r.item
      if it and it.path and (it.section == "untracked" or it.section == "unstaged" or it.section == "staged") then
        if files[1] and files[1].section ~= it.section then
          return act.refuse("Select files of one section")
        end
        table.insert(files, it)
      end
    end
    if #files == 0 then
      return act.refuse("No file selected")
    end
  else
    local info = self.h:current()
    local it = info and info.item
    if it and it.path and (it.section == "untracked" or it.section == "unstaged" or it.section == "staged") then
      files = { it }
    elseif info and info.kind == "section" then
      section = self:_section(info)
    end
  end
  local plan = model.stash_plan(section, files)
  confirm.input({ prompt = ("Stash %s · message (empty: none): "):format(plan.what) }, function(msg)
    if msg == nil then
      return
    end
    self:_change("Stash", function()
      return git.stash.push(self.root, vim.tbl_extend("force", plan.opts, { message = vim.trim(msg) }))
    end, function(ok)
      return ok and ("Stashed " .. plan.what) or "Nothing to stash"
    end)
  end)
end

--- `n` on a stash: a new branch where it was made, with it applied there
--- (asks for the name).
function View:branch_stash()
  local s = self:_stash_under()
  if not s then
    return
  end
  confirm.input({ prompt = ("New branch from %s: "):format(s.ref) }, function(name)
    name = name and vim.trim(name) or ""
    if name == "" then
      return
    end
    self:_change("Branch", function()
      return git.stash.branch(self.root, name, s.index)
    end, ("Switched to %s with %s applied"):format(name, s.ref))
  end)
end

--- `r` on a stash: a new message for it (it becomes the newest stash).
function View:rename_stash()
  local s = self:_stash_under()
  if not s then
    return
  end
  confirm.input({ prompt = ("New message for %s: "):format(s.ref), default = s.message }, function(msg)
    msg = msg and vim.trim(msg) or ""
    if msg == "" or msg == s.message then
      return
    end
    self:_change("Rename", function()
      return git.stash.rename(self.root, s.index, msg)
    end, "Renamed " .. s.ref)
  end)
end

---@private
function View:_stash_under()
  local info = self.h:current()
  local s = info and info.item and info.item.stash
  if not s then
    act.refuse("Put the cursor on a stash")
  end
  return s
end

--- `a` (`pop` false) or `A` (`pop` true) on a stash.
---@param pop boolean
function View:apply_stash(pop)
  local s = self:_stash_under()
  if not s then
    return
  end
  self:_change(pop and "Pop" or "Apply", function()
    return (pop and git.stash.pop or git.stash.apply)(self.root, s.index)
  end, (pop and "Popped " or "Applied ") .. s.ref)
end

--- `x` on a stash: drop it (asks first).
---@param s gg.git.Stash
function View:drop_stash(s)
  confirm.ask(("Drop %s (%s)?"):format(s.ref, s.message), function()
    self:_change("Drop", function()
      return git.stash.drop(self.root, s.index)
    end, "Dropped " .. s.ref)
  end)
end

-- ---------------------------------------------------------------- other screens

---@private
function View:_ctx()
  return { stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }
end

--- `l`: the log of HEAD.
function View:log()
  local info = self.h:current()
  local item = info and info.item
  if item and item.path and not item.stash and not item.commit then
    if item.section == "untracked" then
      return act.refuse("The file is not tracked yet: it has no history")
    end
    return require("gg.ui.git").log(self:_ctx(), { paths = { item.path } })
  end
  require("gg.ui.git").log(self:_ctx())
end

--- `b`: the branches.
function View:branches()
  require("gg.ui.git").branches(self:_ctx())
end

--- `B`: blame the file under the cursor.
function View:blame()
  local info = self.h:current()
  local item = info and info.item
  if not item or not item.path or item.section == "untracked" then
    return act.refuse("Put the cursor on a tracked file")
  end
  require("gg.ui.git").blame(self:_ctx(), item.path)
end

-- the branch's merge request (`gm`; `browse`: `gx`), or a new one
---@private
function View:_mr(browse)
  local gl = self.data.gitlab
  if not self.target or not gl then
    return act.refuse(self.target == false and "No GitLab project for this repository (no remote points to a configured GitLab host)" or "Not on a branch")
  end
  if gl.mr then
    return gitlab.open_mr(self:_ctx(), self.target, gl.mr, browse)
  end
  if gl.status == "loading" then
    return act.refuse("Still asking GitLab")
  end
  if browse then
    return act.refuse(("No merge request for %s"):format(gl.branch))
  end
  require("gg.ui.create").merge_request(
    { stack = self.ctx.stack, cfg = self.ctx.cfg, host = self.target.host, project = self.target.project, now = self.ctx.now },
    { source_branch = gl.branch, cwd = self.root }
  )
end

-- the branch's pipeline (`gp`)
---@private
function View:_pipeline()
  local gl = self.data.gitlab
  if not self.target or not gl then
    return act.refuse(self.target == false and "No GitLab project for this repository (no remote points to a configured GitLab host)" or "Not on a branch")
  end
  if gl.pipeline then
    return gitlab.open_pipeline(self:_ctx(), self.target, gl.pipeline)
  end
  act.refuse(gl.status == "loading" and "Still asking GitLab" or ("No pipeline for %s"):format(gl.branch))
end

-- the context of gg.ui.git.rebase and gg.ui.git.operation: this screen's
-- stack, while it is open
---@private
function View:_rebase_ctx()
  local ctx = self:_ctx()
  ctx.alive = function()
    return self:_alive()
  end
  ctx.reload = function()
    if not self.h.scope.suspended then
      self:load()
    end
  end
  return ctx
end

--- `P`: push the current branch; after its first push, offer a merge request.
function View:push()
  local b = self.data.status and self.data.status.branch or nil
  local first = b and not b.detached and b.head and not b.upstream
  remote.push(self:_remote(), b, function(ok)
    self.gitlab_at = nil
    self:load()
    local opts = self.ctx.cfg.git or {}
    if ok and first and opts.offer_merge_request ~= false then
      gitlab.offer_mr(self:_ctx(), b.head, function()
        return self:_alive()
      end)
    end
  end)
end

---@private
function View:_remote()
  return {
    root = self.root,
    stack = self.ctx.stack,
    alive = function()
      return self:_alive()
    end,
  }
end

--- `bn`: a new branch from HEAD, and switch to it (asks for the name).
function View:new_branch()
  confirm.input({ prompt = "New branch: " }, function(name)
    name = name and vim.trim(name) or ""
    if name ~= "" then
      self:_change("Branch", function()
        return git.refs.create(self.root, name, { switch = true })
      end, "Switched to a new branch " .. name)
    end
  end)
end

--- `ro`: the rebase editor, the current branch onto one picked from a list.
function View:rebase_onto()
  ref.pick(self.h.scope, self.root, "Rebase onto", function(r)
    return r.current == true
  end, function(name)
    rebase.onto(self:_rebase_ctx(), name)
  end)
end

--- `Zd`: drop the stash under the cursor.
function View:drop_under()
  local s = self:_stash_under()
  if s then
    self:drop_stash(s)
  end
end

--- `f`: fetch.
function View:fetch()
  remote.fetch(self:_remote(), { prune = (self.ctx.cfg.git or {}).fetch_prune }, function()
    self:load()
  end)
end

--- `p`: pull.
function View:pull()
  remote.pull(self:_remote(), function()
    self:load()
  end)
end

return M
