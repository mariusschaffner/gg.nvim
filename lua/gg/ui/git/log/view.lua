--- The git log screen (`l` in the status view, `:GG log [rev] [file]`;
--- of one file, its history across renames: `:GG log %`, `l` in blame): the
--- commit graph, 100 commits at a time, `P` loads more; `a` shows every
--- branch or only the current one, `o` orders the commits by date instead of
--- by branch; `<CR>` opens a commit in the diff
--- viewer (on commits selected in visual mode, the diff between the
--- top and the bottom one: `gg.ui.git.compare`), `y` copies its sha, `gm` opens the merge request that contains
--- it (`gx` in the browser); `r` opens the rebase editor on the commits
--- above it, `F` / `w` / `d` fix it up, reword or drop it, `gu` undoes the
--- last rebase. With `git.log_pipelines` each commit shows its
--- latest GitLab pipeline (see `docs/git_log_design_spec.md`).
---
--- `:GG log` can also show it in an ordinary window (option `git.log_window`,
--- or `:tab GG log`, `:vertical GG log`): one buffer per log, named after
--- what it shows, that can be split, left with `:edit` and come back to
--- with `<C-o>`. It reads the branch again whenever it is entered, and
--- everything when HEAD has moved.
local act = require("gg.ui.git.act")
local git = require("gg.git")
local gitlab = require("gg.ui.git.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.runtime.host")
local keymap = require("gg.ui.lib.keymap")
local ref = require("gg.ui.git.ref")
local render = require("gg.ui.git.log.render")
local source = require("gg.ui.git.source")
local upstream = require("gg.ui.git.upstream")

local M = {}

M.TAB = "main"
M.PER_PAGE = 100
M.ENTER_MS = 100 -- wait this long after entering the window before looking at the branch

-- the logs in ordinary windows, by buffer name
local windows = {}

--- The name of the buffer that shows the log `opts` in an ordinary window.
---@param root string
---@param opts gg.ui.git.LogOpts
---@return string
function M.buffer_name(root, opts)
  local parts = { "gg://" .. root .. "//log" }
  table.insert(parts, opts.all and "--all" or opts.rev or "HEAD")
  vim.list_extend(parts, opts.paths or {})
  return table.concat(parts, "/")
end

--- The log that is in an ordinary window already, or nil.
---@param root string
---@param opts gg.ui.git.LogOpts
---@return gg.ui.git.LogView|nil
function M.find_window(root, opts)
  local v = windows[M.buffer_name(root, opts)]
  return v and not v.h.closed and v or nil
end

---@class gg.ui.git.LogOpts
---@field rev? string default HEAD
---@field paths? string[]
---@field all? boolean every branch, tag and remote branch
---@field follow? boolean the history of one file across renames (default: when `paths` holds one file)
---@field window? gg.ui.Place in an ordinary window instead of over the editor

---@class gg.ui.git.LogView
---@field ctx gg.ui.git.Ctx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field data gg.ui.git.LogData
local View = {}
View.__index = View
M.View = View

local function fk(k)
  return keymap.first(k)
end

local function on_commit(at)
  return at.kind == "commit" or at.kind == "incoming"
end

-- rewrite the history from a commit. One not pulled yet is not on the
-- branch: nothing to rebase; in a file's history the rows are only the
-- commits of the file.
local function rewrite(key, desc, what, hint)
  return {
    key = key,
    menu = "Rebase",
    desc = desc,
    hint = function(v, at)
      return at.kind == "commit" and not v.data.follow and hint or nil
    end,
    run = function(v)
      v:rewrite(what)
    end,
  }
end

---@type gg.ui.Action[]
M.ACTIONS = {
  {
    key = "open_item",
    desc = "Diff of the commit",
    visual_desc = "Diff of the selected commits",
    hint = function(_, at)
      return at.kind == "more" and "More" or (on_commit(at) or at.kind == "worktree") and "Diff" or nil
    end,
    run = function(v)
      v:open()
    end,
    visual = function(v, first, last)
      v:compare(first, last)
    end,
  },
  {
    lhs = "V",
    desc = "Select commits; [<CR>] compares them",
    quiet = true,
    hint = function(_, at)
      return on_commit(at) and "Select to compare" or nil
    end,
  },
  {
    key = "git_mark",
    menu = "Compare",
    desc = "Mark a commit to compare, or compare with the marked one",
    hint = function(v, at)
      if not on_commit(at) then
        return nil
      end
      local marked, c = v.data.marked, v:commit()
      if not marked then
        return "Mark to compare"
      end
      return (c and c.sha == marked.sha) and "Unmark" or ("Compare with " .. marked.short_sha)
    end,
    run = function(v)
      v:mark()
    end,
  },
  rewrite("git_rebase", "Rebase the commits above", "above", "Rebase from here"),
  rewrite("git_fixup", "Fix up the commit", "fixup", "Fix up"),
  rewrite("git_reword", "Reword the commit", "reword", "Reword"),
  rewrite("git_drop", "Drop the commit", "drop", "Drop"),
  {
    key = "git_compare_with",
    menu = "Compare",
    desc = "Compare the commit with a branch or tag",
    hint = function(_, at)
      return on_commit(at) and "With…" or nil
    end,
    run = function(v)
      v:compare_with()
    end,
  },
  {
    key = "git_mr",
    menu = "GitLab",
    desc = "The commit's merge request",
    hint = function(v, at)
      return on_commit(at) and v.target and "Merge request" or nil
    end,
    run = function(v)
      v:merge_request(false)
    end,
  },
  {
    key = "git_browse",
    menu = "GitLab",
    desc = "The commit's merge request in the browser",
    run = function(v)
      v:merge_request(true)
    end,
  },
  {
    key = "next_page",
    desc = "More commits",
    hint = function(v, at)
      return v.data.more and at.kind ~= "more" and "More" or nil
    end,
    run = function(v)
      v:more()
    end,
  },
  {
    key = "git_log_all",
    menu = "View",
    desc = "Every branch, or only the current one",
    hint = function(v)
      local d = v.data
      if d.follow then
        return nil
      end
      return not d.all and "All branches" or d.rev and ("Only " .. d.rev) or "Current branch"
    end,
    run = function(v)
      v:toggle_all()
    end,
  },
  {
    key = "git_log_order",
    menu = "View",
    desc = "The commits by date, or grouped by branch",
    hint = function(v)
      return v.data.by_date and "By branch" or "By date"
    end,
    run = function(v)
      v:toggle_order()
    end,
  },
  {
    key = "git_yank",
    desc = "Copy the sha",
    run = function(v)
      local c = v:commit()
      if c then
        act.yank(c.sha)
      end
    end,
  },
  {
    key = "git_rebase_onto",
    menu = "Rebase",
    desc = "Rebase the current branch onto another",
    quiet = true,
    hint = "Onto…",
    run = function(v)
      v:rebase_onto()
    end,
  },
  {
    key = "git_rebase_undo",
    menu = "Rebase",
    desc = "Undo the last rebase",
    quiet = true,
    hint = "Undo the last rebase",
    run = function(v)
      require("gg.ui.git.rebase").undo(v:_rebase_ctx())
    end,
  },
}

--- Open the log screen on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@param opts? gg.ui.git.LogOpts
---@return gg.ui.git.LogView
function M.open(ctx, opts)
  opts = opts or {}
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    root = ctx.root,
    data = {
      root = ctx.root,
      rev = opts.rev,
      paths = opts.paths,
      -- git loses commits following renames from every ref: no follow then
      follow = (opts.follow ~= false and not opts.all and opts.paths and #opts.paths == 1) or nil,
      all = opts.all or nil,
      commits = {},
      status = "loading",
      more = false,
      loading_more = false,
      now = os.time(),
    },
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "git_log",
    window = opts.window and { name = M.buffer_name(ctx.root, opts), place = opts.window } or nil,
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
  })
  self.screen = self.h.screen
  self.h:actions(M.ACTIONS, self, {
    where = function()
      return self:_where()
    end,
  })
  if opts.window then
    self:_keep_window(M.buffer_name(ctx.root, opts))
  end
  self:render()
  self:load()
  return self
end

-- in an ordinary window the log stays while the user works elsewhere: look
-- at the repository again when they come back
---@private
function View:_keep_window(name)
  windows[name] = self
  self.h.scope:defer(function()
    if windows[name] == self then
      windows[name] = nil
    end
  end)
  -- `:GG` in this window is about the log's repository
  vim.b[self.h:buf(M.TAB)].gg_root = self.root
  local function look()
    self.h.scope:after("enter", M.ENTER_MS, function()
      if self.data.status == "ready" and not self.h.scope:busy("branch") then
        self:_read_branch(true)
      end
    end)
  end
  vim.api.nvim_create_autocmd("BufEnter", { group = self.h.augroup, buffer = self.h:buf(M.TAB), callback = look })
  vim.api.nvim_create_autocmd("FocusGained", { group = self.h.augroup, callback = look })
end

---@private
function View:_page(skip, done)
  local d = self.data
  local opts = { rev = d.rev, paths = d.paths, follow = d.follow, all = d.all, graph = true, date_order = d.by_date, skip = skip, per_page = M.PER_PAGE }
  self.h.scope:run("page", git.log.list(self.root, opts), done)
end

-- the branch line, the working tree, and what the branch and its upstream do
-- not share; with `moved`, everything again when HEAD is not where it was
---@private
function View:_read_branch(moved)
  local d, root = self.data, self.root
  local track = not d.rev and not (d.paths and #d.paths > 0)
  self.h.scope:run(
    "branch",
    git.task.run(function()
      local s = git.status.get(root, { untracked = track and "normal" or "no" }):await()
      local up = (s and track) and upstream.read(root, s.branch, M.PER_PAGE):await() or nil
      return { status = s, up = up }
    end),
    function(r)
      self.branch_read = true
      if r then
        local was, now = d.branch, r.status and r.status.branch
        if moved and was and now and (was.oid ~= now.oid or was.head ~= now.head) then
          return self:_reshape()
        end
        d.branch = now or d.branch
        d.upstream = r.up or nil
        d.worktree = r.status and track and render.worktree(r.status.entries) or nil
      end
      self:render()
      self:_place()
    end
  )
end

--- (Re)load the first page and the branch line, and for a log of HEAD
--- (or of every branch) what the branch and its upstream do not share.
function View:load()
  local d = self.data
  d.status = "loading"
  self.next = nil
  self.branch_read = false
  self:_read_branch()
  if self.target == nil and not self.h.scope:busy("target") then
    self.h.scope:run("target", gitlab.target(self.root), function(t)
      self.target = t or false
      self.h:sync_hints(true)
    end)
  end
  self:_page(0, function(page, err)
    d.loading_more = false
    if err then
      d.status, d.err = "error", err.message or tostring(err)
      return self:render()
    end
    d.status, d.err = "ready", nil
    d.commits = page.items
    self.next = page.next
    d.more = page.next ~= nil
    self:render()
    self:_place()
  end)
  self:_pipelines()
  self:render()
end

-- each commit's latest pipeline (`git.log_pipelines`): those of the
-- current branch for a log of HEAD, else the project's latest
---@private
function View:_pipelines()
  local opts = self.ctx.cfg.git or {}
  if not opts.log_pipelines then
    return
  end
  local d, root = self.data, self.root
  self.h.scope:run(
    "pipelines",
    git.task.run(function()
      local target = gitlab.target(root):await()
      if not target then
        return false
      end
      local ref
      if not d.rev then
        local head = git.repo.head(root):await()
        ref = head and head.branch or nil
      end
      return gitlab.pipelines_by_sha(target, ref):await()
    end),
    function(map)
      d.pipelines = map or nil
      self:render()
    end
  )
end

-- once the first page and the branch are read: the cursor on the first
-- commit (after `a` or `o`, on the commit it was on)
---@private
function View:_place()
  if not self.placed and self.branch_read and self.data.status == "ready" then
    self.placed = true
    local want = self.want
    self.want = nil
    if not (want and self:_goto(want)) then
      self:_first()
    end
  end
end

-- the cursor on the commit `sha`; false when it is not listed
---@private
function View:_goto(sha)
  local h = self.h
  local doc = h.docs[h:buf(M.TAB)]
  for lnum = 1, doc and #doc.lines or 0 do
    local r = doc.rows[lnum]
    if r and r.commit and r.commit.sha == sha then
      h:set_cursor(lnum)
      return true
    end
  end
  return false
end

-- load the log anew in another shape; the cursor stays on its commit
---@private
function View:_reshape()
  local c = self:commit()
  self.want = c and c.sha or self.want
  self.placed = false
  self.data.commits = {}
  self:load()
end

-- the cursor on the first commit (HEAD, not the incoming commits above it)
---@private
function View:_first()
  local h = self.h
  local doc = h.docs[h:buf(M.TAB)]
  for lnum = 1, doc and #doc.lines or 0 do
    if doc.rows[lnum] and doc.rows[lnum].kind == "commit" and not doc.rows[lnum].incoming then
      h:set_cursor(lnum)
      return self.h:sync_hints()
    end
  end
end

--- `a`: every branch, or back to the one shown before. Not in a file's
--- history: git follows a file's renames from one start only.
function View:toggle_all()
  local d = self.data
  if d.follow then
    return act.refuse("A file's history follows the current branch only")
  end
  d.all = not d.all or nil
  self:_reshape()
end

--- `o`: the commits by date, with a line between the days, or a branch's
--- commits together (git's order for a graph).
function View:toggle_order()
  self.data.by_date = not self.data.by_date or nil
  self:_reshape()
end

--- `P`: the next page, below the rows already shown.
function View:more()
  local d = self.data
  if not self.next or d.loading_more then
    return
  end
  d.loading_more = true
  self:render()
  self:_page(self.next, function(page, err)
    d.loading_more = false
    if err then
      act.refuse(act.failure("Log", err))
      return self:render()
    end
    vim.list_extend(d.commits, page.items)
    self.next = page.next
    d.more = page.next ~= nil
    self:render()
  end)
end

--- Redraw.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  local k = h.keys
  self.data.now = self.ctx.now and self.ctx.now() or os.time()
  self.data.more_key = fk(k.next_page)
  local body, title = render.header(self.data, h:header_width())
  h:set_header(body, title)
  local info, lnum = h:current()
  h:set_content(M.TAB, render.content(self.data, h:content_width()))
  -- on the same commit, also when rows came in above it
  if lnum and not (info and info.commit and self:_goto(info.commit.sha)) then
    h:set_cursor(lnum)
  end
  self.h:sync_hints(true)
end

--- The key hints of the row under the cursor.
---@param kind? "commit"|"incoming"|"worktree"|"rule"|"more"|"none" default: the row under the cursor ("incoming": a commit not pulled yet)
---@return gg.ui.Hint[]
function View:hints(kind)
  return self.h:hints(M.TAB, kind and { kind = kind } or nil)
end

-- the kind of the row under the cursor (a commit not pulled yet apart), and
-- while a commit is marked whether it is this one: the hints follow both
---@private
function View:_where()
  local info = self.h:current()
  local kind = info and info.kind or "none"
  if kind == "commit" and info.incoming then
    kind = "incoming"
  end
  local m, c = self.data.marked, info and info.commit
  return { kind = kind, marked = m and (c ~= nil and c.sha == m.sha) }
end

--- The commit under the cursor, or nil.
---@return gg.git.Commit|nil
function View:commit()
  local info = self.h:current()
  return info and info.commit or nil
end

--- `<CR>` on a commit: its diff; in a file's history, only the file's,
--- and `[c` / `]c` there step to the file's change before / after it.
---@param c gg.git.Commit
function View:open_commit(c)
  local ctx = { stack = self.ctx.stack, cfg = self.ctx.cfg }
  local d = self.data
  if not d.follow then
    return source.open(ctx, { root = self.root, kind = "commit", rev = c.sha, commit = c })
  end
  local index = 1
  for i, x in ipairs(d.commits) do
    if x.sha == c.sha then
      index = i
    end
  end
  source.open(ctx, {
    root = self.root,
    kind = "commit",
    rev = c.sha,
    commit = c,
    history = {
      file = d.paths[1],
      commits = d.commits,
      index = index,
      more = function()
        return d.more
      end,
    },
  })
end

--- `<CR>` on the working tree: the diff of its unstaged changes, or of the
--- staged ones when there are no others.
function View:open_worktree()
  local w = self.data.worktree
  if w then
    local kind = w.unstaged + w.untracked + w.conflicts > 0 and "worktree" or "index"
    source.open({ stack = self.ctx.stack, cfg = self.ctx.cfg }, { root = self.root, kind = kind })
  end
end

--- The commits on rows `first..last`, top to bottom.
---@param first integer
---@param last integer
---@return gg.git.Commit[]
function View:commits(first, last)
  local d = self.h.docs[self.h:buf(M.TAB)]
  local out = {}
  for lnum = first, last do
    local r = d and d.rows[lnum]
    if r and r.kind == "commit" and r.commit then
      table.insert(out, r.commit)
    end
  end
  return out
end

--- `<CR>` in visual mode: the diff of the commits on rows `first..last`.
---@param first integer
---@param last integer
function View:compare(first, last)
  local ctx = { stack = self.ctx.stack, cfg = self.ctx.cfg, now = self.ctx.now }
  require("gg.ui.git.compare").open(ctx, self.root, self:commits(first, last), function()
    return not self.h.closed
  end)
end

--- `dw`: what the commit under the cursor has that a branch or tag picked
--- from a list does not, since their merge base.
function View:compare_with()
  local c = self:commit()
  if not c then
    return act.refuse("Put the cursor on a commit")
  end
  ref.pick(self.h.scope, self.root, ("Compare %s with"):format(c.short_sha), function()
    return false
  end, function(base)
    local ctx = { stack = self.ctx.stack, cfg = self.ctx.cfg, now = self.ctx.now }
    require("gg.ui.git.compare").branch(ctx, self.root, base, c.short_sha)
  end)
end

--- `ro`: the rebase editor, the current branch onto one picked from a list.
function View:rebase_onto()
  ref.pick(self.h.scope, self.root, "Rebase onto", function(r)
    return r.current == true
  end, function(name)
    require("gg.ui.git.rebase").onto(self:_rebase_ctx(), name)
  end)
end

--- `dm`: mark the commit under the cursor; `m` on another commit then
--- shows the diff of the two (like selecting from one to the other), on
--- the marked one unmarks it.
function View:mark()
  local c = self:commit()
  if not c then
    return act.refuse("Put the cursor on a commit")
  end
  local d = self.data
  local marked = d.marked
  if not marked then
    d.marked = c
    self:render()
    return act.notice(("Marked %s · [%s] on another commit compares the two"):format(c.short_sha, fk(self.h.keys.git_mark)))
  end
  d.marked = nil
  self:render()
  if marked.sha == c.sha then
    return
  end
  -- the two in the order they are shown: the upper one is the newer side
  local doc = self.h.docs[self.h:buf(M.TAB)]
  local at = {}
  for lnum = 1, doc and #doc.lines or 0 do
    local r = doc.rows[lnum]
    if r and r.commit and (r.commit.sha == marked.sha or r.commit.sha == c.sha) and not at[r.commit.sha] then
      at[r.commit.sha] = lnum
    end
  end
  local pair = (at[marked.sha] or 0) < (at[c.sha] or 0) and { marked, c } or { c, marked }
  local ctx = { stack = self.ctx.stack, cfg = self.ctx.cfg, now = self.ctx.now }
  require("gg.ui.git.compare").open(ctx, self.root, pair, function()
    return not self.h.closed
  end)
end

--- `<CR>`: the diff of the commit or the working tree under the cursor, or
--- the next page.
function View:open()
  local info = self.h:current()
  if info and info.kind == "more" then
    return self:more()
  elseif info and info.kind == "worktree" then
    return self:open_worktree()
  end
  local c = self:commit()
  if c then
    self:open_commit(c)
  end
end

--- `gm` / `gx`: the merge request that contains the commit under the cursor.
---@param browse boolean
function View:merge_request(browse)
  local c = self:commit()
  if c then
    local ctx = { stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }
    gitlab.commit_mr(ctx, c.sha, browse, function()
      return not self.h.closed
    end)
  end
end

-- the context of gg.ui.git.rebase: this screen's stack, while it is open
---@private
function View:_rebase_ctx()
  return {
    stack = self.ctx.stack,
    cfg = self.ctx.cfg,
    root = self.root,
    now = self.ctx.now,
    alive = function()
      return not self.h.closed
    end,
  }
end

--- Rewrite the history from the commit under the cursor.
---@param what "above"|"fixup"|"reword"|"drop"
function View:rewrite(what)
  if self.data.follow then
    return act.refuse("Rebase from the full log: a file's history shows only the file's commits")
  end
  local c = self:commit()
  if not c then
    return act.refuse("Put the cursor on a commit")
  end
  require("gg.ui.git.rebase")[what](self:_rebase_ctx(), c)
end

return M
