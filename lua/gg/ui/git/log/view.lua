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
local act = require("gg.ui.git.act")
local git = require("gg.git")
local gitlab = require("gg.ui.git.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.detail.host")
local picker = require("gg.ui.components.picker")
local render = require("gg.ui.git.log.render")
local source = require("gg.ui.git.source")
local upstream = require("gg.ui.git.upstream")

local M = {}

M.TAB = "main"
M.PER_PAGE = 100

---@class gg.ui.git.LogOpts
---@field rev? string default HEAD
---@field paths? string[]
---@field all? boolean every branch, tag and remote branch
---@field follow? boolean the history of one file across renames (default: when `paths` holds one file)

---@class gg.ui.git.LogView
---@field ctx gg.ui.git.Ctx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field data gg.ui.git.LogData
local View = {}
View.__index = View
M.View = View

local function fk(k)
  return picker.first_key(k)
end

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
    tasks = {},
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
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
  })
  self.screen = self.h.screen
  self.screen.teardown = function()
    for _, t in pairs(self.tasks) do
      t:cancel()
    end
    self.tasks = {}
  end
  self:_maps()
  self:render()
  self:load()
  return self
end

---@private
function View:_run(name, t, done)
  if self.tasks[name] then
    self.tasks[name]:cancel()
  end
  self.tasks[name] = t
  t:on_done(function(v, err)
    if self.h.closed or self.tasks[name] ~= t then
      return
    end
    self.tasks[name] = nil
    done(v, err)
  end)
end

---@private
function View:_page(skip, done)
  local d = self.data
  local opts = { rev = d.rev, paths = d.paths, follow = d.follow, all = d.all, graph = true, date_order = d.by_date, skip = skip, per_page = M.PER_PAGE }
  self:_run("page", git.log.list(self.root, opts), done)
end

--- (Re)load the first page and the branch line, and for a log of HEAD
--- (or of every branch) what the branch and its upstream do not share.
function View:load()
  local d = self.data
  d.status = "loading"
  self.next = nil
  self.branch_read = false
  local root = self.root
  local track = not d.rev and not (d.paths and #d.paths > 0)
  self:_run(
    "branch",
    git.task.run(function()
      local s = git.status.get(root, { untracked = track and "normal" or "no" }):await()
      local up = (s and track) and upstream.read(root, s.branch, M.PER_PAGE):await() or nil
      return { status = s, up = up }
    end),
    function(r)
      self.branch_read = true
      if r then
        d.branch = r.status and r.status.branch or d.branch
        d.upstream = r.up or nil
        d.worktree = r.status and track and render.worktree(r.status.entries) or nil
      end
      self:render()
      self:_place()
    end
  )
  if self.target == nil and not self.tasks.target then
    self:_run("target", gitlab.target(self.root), function(t)
      self.target = t or false
      self:_hints(true)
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
  self:_run(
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
      return self:_hints()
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
  self:_hints(true)
end

--- The key hints of the row under the cursor.
---@param kind? "commit"|"incoming"|"worktree"|"rule"|"more"|"none" default: the row under the cursor ("incoming": a commit not pulled yet)
---@return { key: string|nil, desc: string }[]
function View:hints(kind)
  local k = self.h.keys
  if not kind then
    kind = self:_kind()
  end
  local list = {}
  local function add(key, desc)
    table.insert(list, { key = fk(key), desc = desc })
  end
  if kind == "commit" or kind == "incoming" then
    add(k.open_item, "Diff")
    table.insert(list, { key = "V", desc = "Select to compare" })
    local marked = self.data.marked
    if not marked then
      add(k.git_mark, "Mark to compare")
    else
      local c = self:commit()
      add(k.git_mark, (c and c.sha == marked.sha) and "Unmark" or ("Compare with " .. marked.short_sha))
    end
    -- a commit not pulled yet is not on the branch: nothing to rebase; in
    -- a file's history the rows are only the commits of the file
    if kind == "commit" and not self.data.follow then
      add(k.git_rebase, "Rebase from here")
      add(k.git_fixup, "Fix up")
      add(k.git_reword, "Reword")
      add(k.git_drop, "Drop")
    end
    if self.target then
      add(k.git_mr, "Merge request")
    end
  elseif kind == "worktree" then
    add(k.open_item, "Diff")
  elseif kind == "more" then
    add(k.open_item, "More")
  end
  if self.data.more and kind ~= "more" then
    add(k.next_page, "More")
  end
  local d = self.data
  if not d.follow then
    add(k.git_log_all, not d.all and "All branches" or d.rev and ("Only " .. d.rev) or "Current branch")
  end
  add(k.git_log_order, d.by_date and "By branch" or "By date")
  return list
end

-- the footer's hints; on a cursor move only when the kind of row changed
-- the kind of the row under the cursor, a commit not pulled yet apart
---@private
function View:_kind()
  local info = self.h:current()
  if info and info.kind == "commit" and info.incoming then
    return "incoming"
  end
  return info and info.kind or "none"
end

---@private
function View:_hints(force)
  local kind = self:_kind()
  local m = self.data.marked
  if m then
    local c = self:commit()
    kind = kind .. ((c and c.sha == m.sha) and ":marked" or ":other")
  end
  if kind == self.hint_kind and not force then
    return
  end
  self.hint_kind = kind
  self.h:set_hints(M.TAB, self:hints((kind:gsub(":.*$", ""))))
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

--- `m`: mark the commit under the cursor; `m` on another commit then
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

---@private
function View:_maps()
  local h, k = self.h, self.h.keys
  h:map_all(k.open_item, function()
    local info = h:current()
    if info and info.kind == "more" then
      return self:more()
    elseif info and info.kind == "worktree" then
      return self:open_worktree()
    end
    local c = self:commit()
    if c then
      self:open_commit(c)
    end
  end, "Diff of the commit")
  for _, lhs in ipairs(picker.lhs_list(k.open_item)) do
    vim.keymap.set("x", lhs, function()
      local first, last = vim.fn.line("v"), vim.fn.line(".")
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
      self:compare(math.min(first, last), math.max(first, last))
    end, { buffer = h:buf(M.TAB), nowait = true, silent = true, desc = "Diff of the selected commits" })
  end
  h:map_all(k.git_yank, function()
    local c = self:commit()
    if c then
      act.yank(c.sha)
    end
  end, "Copy the sha")
  h:map_all(k.next_page, function()
    self:more()
  end, "More commits")
  for key, browse in pairs({ git_mr = false, git_browse = true }) do
    h:map_all(k[key], function()
      local c = self:commit()
      if c then
        gitlab.commit_mr({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }, c.sha, browse, function()
          return not h.closed
        end)
      end
    end, browse and "The commit's merge request in the browser" or "The commit's merge request")
  end
  h:map_all(k.git_mark, function()
    self:mark()
  end, "Mark a commit to compare, or compare with the marked one")
  h:map_all(k.git_log_all, function()
    self:toggle_all()
  end, "Every branch, or only the current one")
  h:map_all(k.git_log_order, function()
    self:toggle_order()
  end, "The commits by date, or grouped by branch")
  local function rctx()
    return {
      stack = self.ctx.stack,
      cfg = self.ctx.cfg,
      root = self.root,
      now = self.ctx.now,
      alive = function()
        return not h.closed
      end,
    }
  end
  for what, name in pairs({ above = "git_rebase", fixup = "git_fixup", reword = "git_reword", drop = "git_drop" }) do
    h:map_all(k[name], function()
      if self.data.follow then
        return act.refuse("Rebase from the full log: a file's history shows only the file's commits")
      end
      local c = self:commit()
      if not c then
        return act.refuse("Put the cursor on a commit")
      end
      require("gg.ui.git.rebase")[what](rctx(), c)
    end, ({ above = "Rebase the commits above", fixup = "Fix up the commit", reword = "Reword the commit", drop = "Drop the commit" })[what])
  end
  h:map_all(k.git_rebase_undo, function()
    require("gg.ui.git.rebase").undo(rctx())
  end, "Undo the last rebase")
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = h.augroup,
    buffer = h:buf(M.TAB),
    callback = function()
      if not h.closed then
        self:_hints()
      end
    end,
  })
end

return M
