--- The review of a merge request: the diff viewer (`gg.ui.diff`) on the
--- merge request's diff, with its threads as cards beside the lines they are
--- on.
---
--- Besides the viewer's keys, the menu `c`: `cc` comment on the line (or the
--- visual selection), `cf` on the whole file, `cr` reply, `ce` / `cd` edit /
--- delete, `cx` resolve, `cl` the threads of every file, `cs` submit the
--- review. They work from the line a thread is on as from its card; what does
--- not apply is not in the menu. Comments are added to the pending review
--- (draft notes); `post_now` in the composer posts one at once.
---
--- The composer opens in the box of cards, level with the code it is about:
--- a card of its own is kept free for it (`gg.ui.ReviewSlot`), which grows
--- with the text. Without the box it is laid over the code.
---
--- `gL` edits the file in the diff (the viewer's edit mode) when the
--- project's local repository is on the merge request's source branch; `gC`
--- saves the files edited there, commits them (the commit popup) and pushes, then reloads once GitLab has the new head.
local annotations = require("gg.ui.detail.review.annotations")
local composer = require("gg.ui.components.composer")
local confirm = require("gg.ui.components.confirm")
local date = require("gg.ui.lib.date")
local diff = require("gg.ui.diff")
local edit = require("gg.ui.runtime.edit")
local editing = require("gg.ui.runtime.editing")
local edits = require("gg.ui.detail.edits")
local git = require("gg.git")
local gg = require("gg.gitlab")
local header = require("gg.ui.detail.header")
local mr_render = require("gg.ui.detail.merge_request.render")
local keymap = require("gg.ui.lib.keymap")
local position = require("gg.ui.detail.review.position")
local project = require("gg.ui.project")
local source = require("gg.ui.detail.review.source")
local submit = require("gg.ui.detail.review.submit")
local thread_list = require("gg.ui.detail.review.thread_list")
local text = require("gg.ui.lib.text")
local threads = require("gg.ui.detail.review.threads")
local diff_view = require("gg.ui.diff.view")

local M = {}

---@class gg.ui.ReviewItem
---@field mr gg.MergeRequest|{ iid: integer, project?: string }
---@field path? string the file to open on
---@field only? boolean show the file at `path` alone

---@class gg.ui.Review
---@field ctx gg.ui.DetailCtx
---@field dv gg.ui.DiffView
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field mr gg.MergeRequest
---@field only string|nil the path of the one file shown (nil: every file)
---@field specs gg.ui.diff.FileSpec[] every file of the merge request
---@field truncated boolean|nil the merge request has more files than `specs`
local Review = {}
Review.__index = Review

local function fk(k)
  return keymap.first(k)
end

--- Open the review of a merge request (called through `gg.ui.detail.review`).
---@param ctx gg.ui.DetailCtx
---@param item gg.ui.ReviewItem
---@return gg.ui.Review
function M.open(ctx, item)
  local mr = item.mr
  local self = setmetatable({
    ctx = ctx,
    project = mr.project or ctx.project,
    iid = mr.iid,
    mr = vim.deepcopy(mr),
    full = false,
    only = item.only and item.path or nil,
    specs = {},
    tstate = { folded = {}, expanded_notes = {} },
    opened = {}, -- thread id -> its card is open or folded (nil: open unless resolved)
    counts = threads.counts({}, nil, nil),
  }, Review)
  self.dv = diff.open(ctx, self:_spec(item.path))
  self.h, self.screen = self.dv.h, self.dv.screen
  return self
end

-- what the diff viewer needs from a review
---@private
function Review:_spec(path)
  return {
    name = "review",
    path = path,
    empty = self.only and (self.only .. " is not in the diff that was loaded.") or nil,
    -- the viewer calls these while it is being built: `self.dv` is set
    -- from their argument
    load = function(dv)
      self.dv = dv
      self:_load_into(dv)
    end,
    content = function(dv, file, done)
      local sha = self:_head()
      if not (self.full and sha) then
        return false, "The merge request is still loading"
      end
      source.raw(dv, self.ctx.host, self.mr.source_project_id or self.project, file.new_path, sha, done, self.ctx.root)
    end,
    sides = function(dv, file, done)
      return self:_sides(dv, file, done)
    end,
    edit = function(dv, file, done)
      if not self.full then
        return false, "The merge request is still loading"
      end
      dv:run("edit:" .. file.path, source.workdir(self.mr, file.new_path, self.ctx.root), done)
      return true
    end,
    annotations = {
      place = function(dv, file, rows)
        self.file_threads = self:_threads(file)
        local list = self.file_threads
        if self.slot and not self.slot.thread then
          list = vim.list_extend({ self.slot }, list)
        end
        return threads.place(rows, list, { first = not dv.ed:buffer() or dv:cards_shown() })
      end,
      draw = function(d, t, width)
        annotations.drawer(self:_draw_opts()).draw(d, t, width)
      end,
      card = function(d, t, width, laid)
        annotations.card(d, t, width, vim.tbl_extend("force", self:_draw_opts(), { laid = laid }))
      end,
      card_title = function(t)
        return { { " " .. annotations.where(t) .. " ", "GitlabDetailTabActive" } }, annotations.mark(t)
      end,
      mark = annotations.mark,
      hl = annotations.hl,
      label = annotations.label,
      side = annotations.side,
      chrome = function()
        return self:_threads_title()
      end,
      hints = function(dv)
        return self:_card_hints(dv)
      end,
      fold = function(_, t, card)
        self:_fold_thread(t, card)
      end,
      next_file = function(dv, dir)
        return self:_next_file(dv, dir)
      end,
    },
    before_render = function(dv)
      self.dv = dv
      self.counts = threads.counts(dv.list, self.discussions, self.drafts)
      if dv.status ~= "ready" or not dv:file() then
        self.file_threads = {}
      end
    end,
    after_render = function()
      self:_move_composer()
    end,
    header = function()
      self:_header()
    end,
    hints = function(dv, file, own)
      return self:_hints(dv, file, own)
    end,
    footer_right = function()
      local pending = self.counts.pending
      return pending > 0 and { { (" %d pending "):format(pending), "GitlabThreadPending" } } or nil
    end,
    badges = function()
      return annotations.badges(self.counts.files)
    end,
    files_hints = function(dv, own)
      return { own.open, dv:hint("comment_file", "Comment"), self.counts.pending > 0 and dv:hint("submit_review", "Submit") or nil }
    end,
    actions = self:_actions(),
    files_actions = {
      {
        key = "comment_file",
        menu = "Comment",
        desc = "Comment on the file",
        run = function(dv)
          if dv:side_open(false) then
            self:comment_file()
          end
        end,
      },
      { key = "pick_thread", menu = "Comment", desc = "Go to a thread", run = function() self:pick_thread() end },
      { key = "submit_review", menu = "Comment", desc = "Submit the review", run = function() self:submit() end },
    },
  }
end

-- the keys of a review; `hint` is the label in the menu, nil where the action
-- does not apply (then the menu leaves it out, and its key says why)
---@private
---@return gg.ui.diff.Action[]
function Review:_actions()
  local function act(key, desc, hint, run)
    return { key = key, menu = "Comment", hide = true, desc = desc, hint = hint, run = run }
  end
  local function on_thread(fn)
    return function()
      local t, note = self:_at()
      return t and fn(t, note) or nil
    end
  end
  local comment = act("comment", "Comment on the line", function(dv)
    local info = dv:current()
    return info and info.kind == "line" and "Comment on the line" or nil
  end, function()
    self:comment()
  end)
  comment.visual_desc = "Comment on the lines"
  comment.visual = function(_, first, last)
    self:comment(first, last)
  end
  return {
    comment,
    act("comment_file", "Comment on the file", nil, function()
      self:comment_file()
    end),
    act("reply", "Reply", on_thread(function(t)
      return not t.pending and "Reply" or nil
    end), function()
      self:reply()
    end),
    act("toggle_resolved", "Resolve / unresolve", on_thread(function(t)
      return t.resolvable and (t.resolved and "Reopen" or "Resolve") or nil
    end), function()
      self:toggle_resolved()
    end),
    act("edit_comment", "Edit the comment", on_thread(function(t, note)
      return self:_own_note(t, note) and "Edit your comment" or nil
    end), function()
      self:edit_comment()
    end),
    act("delete_comment", "Delete the comment", on_thread(function(t, note)
      return self:_own_note(t, note) and "Delete your comment" or nil
    end), function()
      self:delete_comment()
    end),
    act("pick_thread", "Go to a thread", function()
      return self.counts.threads + self.counts.pending > 0 and "Go to a thread" or nil
    end, function()
      self:pick_thread()
    end),
    act("submit_review", "Submit the review", nil, function()
      self:submit()
    end),
    {
      key = "commit_push",
      desc = "Commit & push",
      hint = function(dv)
        return next(dv.ed:edited()) and "Commit & push" or nil
      end,
      live = true,
      run = function()
        self:commit_push()
      end,
    },
  }
end

---@private
---@return gg.ui.ReviewDrawOpts
function Review:_draw_opts()
  return {
    state = self.tstate,
    open = self.opened,
    slot = self.slot,
    me = self.me and self.me.username or nil,
    utc_offset = date.utc_offset(),
    user_colors = self.ctx.cfg.user_colors,
    fold = fk(self.ctx.cfg.keymaps.toggle_fold),
  }
end

---@private
function Review:_args(extra)
  return vim.tbl_extend("force", { host = self.ctx.host, project = self.project, iid = self.iid }, extra or {})
end

---@private
function Review:_head()
  local refs = self.mr.diff_refs
  return (refs and refs.head_sha) or self.mr.sha
end

-- ---------------------------------------------------------------- loading

--- (Re)load the merge request, its diffs, discussions and drafts.
function Review:load()
  self.dv:load()
end

-- the files shown: the one the review was opened for, or every one
---@private
function Review:_set_files(dv)
  if self.only then
    return dv:set_files(source.only(self.specs, self.only))
  end
  dv:set_files(self.specs, { truncated = self.truncated })
end

---@private
function Review:_load_into(dv)
  dv:run("mr", gg.merge_requests.get(self:_args()), function(mr, err)
    if err then
      return
    end
    mr.project = mr.project or self.mr.project or self.project
    self.mr, self.full = self.ctx.stack.store:put("merge_request", self.ctx.host, mr, "full", dv.h.scope), true
    dv:set_viewed_key(source.viewed_key(self.ctx.host, self.project, self.iid, self:_head()))
    dv:render()
  end)
  dv:run("diffs", gg.mr_changes.diffs_all(self:_args(), { limit = self.ctx.cfg.limit }), function(res, err)
    if err then
      return dv:fail(err.message or tostring(err))
    end
    self.specs, self.truncated = source.specs(res.items or {}), res.truncated == true
    self:_set_files(dv)
  end)
  if not self.me then
    dv:run("me", gg.users.current({ host = self.ctx.host }), function(u)
      self.me = u
      dv:render()
    end)
  end
  -- the activity tab may know the threads already
  local known = not self.discussions and self.ctx.stack.store:recall("merge_request", self.ctx.host, self:_args(), "discussions")
  self.discussions = known and known.items or self.discussions
  self:_load_threads(nil, dv)
end

-- the discussions and the drafts; afterwards the cursor goes to the thread
-- or the comment with the id `follow`
---@private
function Review:_load_threads(follow, dv)
  dv = dv or self.dv
  local pending = 2
  local function done()
    pending = pending - 1
    if pending > 0 then
      return
    end
    dv:render()
    if follow then
      self:_go_to(follow)
    end
  end
  dv:run("discussions", gg.notes.discussions_all(self:_args({ noteable = "merge_request" }), { limit = self.ctx.cfg.limit }), function(res, err)
    if err then
      vim.notify("gg.ui: " .. (err.message or tostring(err)), vim.log.levels.ERROR)
    else
      self.discussions = res.items or {}
      self.ctx.stack.store:remember("merge_request", self.ctx.host, self:_args(), "discussions", res)
    end
    done()
  end)
  dv:run("drafts", gg.reviews.drafts_all(self:_args(), { limit = self.ctx.cfg.limit }), function(res, err)
    -- no drafts API (or no right to it): the review is read-only, not broken
    self.drafts = not err and res.items or {}
    done()
  end)
end

-- a file GitLab sent without a diff (too large, collapsed): both sides
---@private
function Review:_sides(dv, file, done)
  local refs = self.mr.diff_refs
  if not (self.full and refs and refs.base_sha and refs.head_sha) then
    return false, "The merge request is still loading"
  end
  local old, new
  local left = 2
  local failed
  local function one(err)
    failed = failed or err
    left = left - 1
    if left == 0 then
      done(old, new, failed)
    end
  end
  if file.status == "A" then
    old = {}
    one()
  else
    source.raw(dv, self.ctx.host, self.project, file.old_path, refs.base_sha, function(lines, err)
      old = lines or {}
      one(err)
    end, self.ctx.root)
  end
  if file.status == "D" then
    new = {}
    one()
  else
    source.raw(dv, self.ctx.host, self.mr.source_project_id or self.project, file.new_path, refs.head_sha, function(lines, err)
      new = lines or {}
      one(err)
    end, self.ctx.root)
  end
  return true
end

-- ---------------------------------------------------------------- drawing

---@private
function Review:_threads(file)
  if not file then
    return {}
  end
  return threads.for_file(file, self.discussions, self.drafts, { me = self.me, folded = self.tstate.folded })
end

---@private
function Review:_header()
  local dv, mr = self.dv, self.mr
  local h = dv.h
  local width = h:header_width()
  local body = header.build({
    width = width,
    pill = mr_render.pill(mr),
    title = mr.title or "",
    ref = "!" .. tostring(mr.iid),
  })
  local meta = {}
  if dv.status == "ready" then
    local c = self.counts
    table.insert(meta, { ("%d/%d viewed"):format(dv:viewed_count(), #dv.list) })
    table.insert(meta, { (" · %d thread%s"):format(c.threads, c.threads == 1 and "" or "s") })
    if c.unresolved > 0 then
      table.insert(meta, { (" · %d unresolved"):format(c.unresolved), "GitlabThreadUnresolved" })
    end
    if c.pending > 0 then
      table.insert(meta, { (" · %d pending"):format(c.pending), "GitlabThreadPending" })
    end
  end
  local crumb = header.crumb("merge requests") .. "!" .. tostring(mr.iid) .. " › "
  h:set_header(body, header.border_title(width, crumb, "review", meta))
end

-- the title of the box of cards: how many threads the file has, how many of
-- them are open
---@private
function Review:_threads_title()
  local n, open = #(self.file_threads or {}), 0
  for _, t in ipairs(self.file_threads or {}) do
    if annotations.state(t) == "unresolved" then
      open = open + 1
    end
  end
  return { { n > 0 and (" Threads %d "):format(n) or " Comment ", "GitlabDetailTabActive" } },
    open > 0 and { { (" %d unresolved "):format(open), "GitlabThreadUnresolved" } } or nil
end

-- the hints for the thread the cursor is on: what can be done with it
---@private
---@return (gg.ui.Hint|nil)[]
function Review:_thread_hints(dv)
  local t, note = self:_at()
  if not t then
    return {}
  end
  return {
    not t.pending and dv:hint("reply", "Reply") or nil,
    t.resolvable and dv:hint("toggle_resolved", t.resolved and "Reopen" or "Resolve") or nil,
    self:_own_note(t, note) and dv:hint("edit_comment", "Edit") or nil,
  }
end

-- the footer of the diff: the thread's keys on a line that has one, else
-- how to comment; then the file's
---@private
function Review:_hints(dv, file, own)
  local out = dv.listed(self:_thread_hints(dv))
  local info = dv:current()
  local rest = {
    info and info.kind == "line" and dv:hint("comment", "Comment") or nil,
    dv.split and own.split or nil,
    own.viewed,
    #dv.list > 1 and own.next_file or nil,
    self.counts.pending > 0 and dv:hint("submit_review", "Submit") or nil,
    #out == 0 and file.status ~= "D" and own.edit or nil,
  }
  return vim.list_extend(out, dv.listed(rest))
end

-- the footer of the box of cards; while a comment is written there, how to
-- end that
---@private
function Review:_card_hints(dv)
  if self.slot then
    local k = dv.h.keys
    local c = dv.h.editing and dv.h.editing.composer
    return vim.tbl_filter(function(h)
      return h.key ~= nil
    end, {
      c and c.opts.resolve and { key = fk(k.submit_resolve), desc = "Add & resolve" } or {},
      { key = fk(k.review_focus), desc = "Diff" },
      { key = fk(k.cancel_edit), desc = "Cancel" },
    })
  end
  local out = dv.listed(self:_thread_hints(dv))
  if #out > 0 then
    local open = keymap.list(dv.h.keys.open_item)
    table.insert(out, { key = open[#open], desc = "Code" })
  end
  return out
end

-- the next file with a thread or a pending comment
---@private
function Review:_next_file(dv, dir)
  local n = #dv.list
  for step = 1, n - 1 do
    local f = dv.list[(dv.idx - 1 + dir * step) % n + 1]
    local c = self.counts.files[f.path]
    if c and c.threads + c.pending > 0 then
      return f.index
    end
  end
  return nil
end

-- `za` on a thread: a long comment under the cursor in full (or cut again),
-- else its card open or folded
---@private
function Review:_fold_thread(t, card)
  if t.kind == "slot" then
    return
  end
  if card and card.long and not card.head then
    self.tstate.expanded_notes[card.note] = not self.tstate.expanded_notes[card.note] or nil
  else
    self.opened[t.id] = annotations.folded(t, self.opened)
  end
  self.dv:render()
  self.dv:select(t.id, card and card.note)
end

-- the cursor to the thread, or the one with the comment, of this id
---@private
function Review:_go_to(id)
  for _, t in ipairs(self.file_threads or {}) do
    if t.id == id then
      return self.dv:select(t.id)
    end
    for _, n in ipairs(vim.list_extend({ t.root }, t.replies)) do
      if n.id == id then
        return self.dv:select(t.id, id)
      end
    end
  end
end

--- `cl`: choose a thread of any file, and go to it.
function Review:pick_thread()
  local dv = self.dv
  if dv.h:held() then
    return
  end
  local entries = thread_list.entries(thread_list.groups(dv.list, self.discussions, self.drafts, { me = self.me }))
  if #entries == 0 then
    return edit.refuse("There are no threads")
  end
  confirm.select(entries, {
    prompt = "Threads",
    format_item = function(e)
      return e.text
    end,
  }, function(e)
    if e and not dv.h.closed then
      dv:show(e.index)
      dv.h.group:focus("content")
      dv:select(e.thread)
    end
  end)
end

-- ---------------------------------------------------------------- comments

-- the thread the cursor is on (its line, or its card), and the comment when
-- it is on one
---@private
---@return gg.ui.ReviewThread|nil
---@return gg.Note|nil
function Review:_at()
  local t, card = self.dv:active()
  if not t or t.kind == "slot" then
    return nil
  end
  if card and card.note and not card.folded then
    for _, n in ipairs(vim.list_extend({ t.root }, t.replies)) do
      if n.id == card.note then
        return t, n
      end
    end
  end
  return t, nil
end

---@private
function Review:_mine(note)
  return note.pending or (self.me and note.author and note.author.username == self.me.username) or false
end

-- your comment in thread `t`: the one the cursor is on, or from the line of
-- the code your last one; nil when there is none
---@private
function Review:_own_note(t, note)
  if note then
    return self:_mine(note) and note or nil
  end
  for i = #t.replies, 1, -1 do
    if self:_mine(t.replies[i]) then
      return t.replies[i]
    end
  end
  return self:_mine(t.root) and t.root or nil
end

-- a position with the diff refs the diff was loaded with
---@private
function Review:_with_refs(pos)
  local refs = self.mr.diff_refs
  if refs and refs.base_sha and refs.head_sha and refs.start_sha then
    pos.base_sha, pos.head_sha, pos.start_sha = refs.base_sha, refs.head_sha, refs.start_sha
  end
  return pos
end

-- after a change: reload the threads, tell the screens below
---@private
function Review:_changed(follow)
  self:_load_threads(follow)
  self.ctx.stack:changed("merge_request")
end

-- where a composer goes without the box of cards: over the code like the
-- card of a thread, below the cursor's line or (`under`) below that card
---@private
function Review:_over_code(under)
  local dv = self.dv
  local p = dv:pane()
  local g = dv.h.group
  local down = 0
  if g.members.card and under then
    down = vim.api.nvim_win_get_height(g.members.card.win) + 2
  elseif g.members.card then
    g:remove("card")
  end
  local width = math.min(diff_view.CARDS_WIDTH, dv:width(p.win) - 2)
  return p.win, { bufpos = vim.api.nvim_win_get_cursor(p.win)[1] - 1, down = down }, { col = dv:width(p.win) - width, width = width }
end

-- the rows kept for the composer in the box of cards
---@private
---@return integer|nil first line
---@return integer|nil last line
function Review:_slot_rows()
  local box = self.dv.h.group.members.cards
  local d = box and self.dv.h.docs[box.buf]
  local first, last
  for lnum = 1, d and #d.lines or 0 do
    if d.rows[lnum] and d.rows[lnum].kind == "slot" then
      first, last = first or lnum, lnum
    end
  end
  return first, last
end

-- the boxes were drawn again: the composer stays where its rows are
---@private
function Review:_move_composer()
  local dv = self.dv
  local c = self.slot and dv.h.editing and dv.h.editing.composer
  if not c or c.closed then
    return
  end
  local first = self:_slot_rows()
  if first then
    local win = dv.h.group.members.cards.win
    c:move(win, { bufpos = first - 1, over = true }, { col = 0, width = dv:width(win) })
  elseif not dv:cards_shown() then
    c:move(self:_over_code(true))
  end
end

-- write a comment, `o.slot` where the code or the thread is it goes with
-- (nil: over the bottom of the diff)
---@private
function Review:_compose(o)
  local dv = self.dv
  local h = dv.h
  if editing.busy(h) then
    return
  end
  local from = vim.api.nvim_get_current_win()
  local slot = o.slot
  if slot then
    slot.kind, slot.id = "slot", "slot"
    slot.height = composer.MIN_HEIGHT + 2
    self.slot = slot
    dv.in_files = false
    dv:render()
    local first, last = self:_slot_rows()
    if first then
      local win = h.group.members.cards.win
      o.win, o.place, o.col, o.width = win, { bufpos = first - 1, over = true }, 0, dv:width(win)
      o.brief = true
      dv:reveal(first, last --[[@as integer]])
    else
      local at
      o.win, o.place, at = self:_over_code(slot.thread ~= nil and slot.note == nil)
      o.col, o.width = at.col, at.width
    end
  end
  local c = editing.compose(h, vim.tbl_extend("force", {
    mentions = function()
      return edits.mentions(self.mr, self.discussions)
    end,
    on_height = function(rows)
      if self.slot and self.slot.height ~= rows then
        self.slot.height = rows
        dv:render()
        local first, last = self:_slot_rows()
        if first then
          dv:reveal(first, last --[[@as integer]])
        end
      end
    end,
    leave = {
      key = h.keys.review_focus,
      run = function()
        h.group:focus(dv:pane().name)
      end,
    },
    render = function()
      self.slot = nil
      dv:render()
      if vim.api.nvim_win_is_valid(from) then
        vim.api.nvim_set_current_win(from)
      else
        h.group:focus("content")
      end
      dv:_active_changed()
    end,
  }, o))
  dv:_cards_chrome()
  return c
end

-- a new comment at `pos`, added to the review or posted at once
---@private
function Review:_new_comment(pos)
  pos = self:_with_refs(pos)
  local slot = threads.slot(pos)
  return self:_compose({
    slot = slot,
    what = "comment",
    busy = "Adding the comment to the review…",
    success = "Comment added to the review",
    title = "Comment · " .. annotations.where(slot),
    placeholder = "markdown, @ to mention",
    labels = { submit = "Add to review" },
    alt = { key = self.dv.h.keys.post_now, desc = "Post now", busy = "Posting the comment…", success = "Comment posted" },
    post = function(text, _, alt)
      if alt then
        return gg.notes.add(self:_args({ noteable = "merge_request", body = text, position = pos }))
      end
      return gg.reviews.create_draft(self:_args({ note = text, position = pos }))
    end,
    apply = function(res, alt)
      self:_changed(alt and res and res.notes and res.notes[1] and res.notes[1].id or (res and res.id and ("draft:" .. tostring(res.id))))
    end,
  })
end

--- `cc`: comment on the line under the cursor, or on lines `first` to `last`
--- (buffer lines) of a visual selection. Always a new comment, also where
--- there is a thread already.
---@param first? integer
---@param last? integer
function Review:comment(first, last)
  local dv = self.dv
  local file = dv:file()
  if not file then
    return
  end
  if dv.ed:buffer() then
    local key = fk(dv.h.keys.toggle_edit)
    return edit.refuse("New comments are written in the diff" .. (key and (" · [" .. key .. "] goes back to it") or ""))
  end
  local _, lnum, pane = dv:current()
  local rows = (dv.h.docs[pane.buf] or {}).rows or {}
  first, last = first or lnum, last or lnum
  -- the empty rows beside a card are no lines of the file
  while first < last and rows[first] and rows[first].kind == "filler" do
    first = first + 1
  end
  while last > first and rows[last] and rows[last].kind == "filler" do
    last = last - 1
  end
  local pos, why = position.lines(file, rows[first], rows[last])
  if not pos then
    local key = fk(dv.h.keys.comment_file)
    return edit.refuse(why .. (key and (" ([" .. key .. "] comments on the whole file)") or ""))
  end
  return self:_new_comment(pos)
end

--- `cf`: comment on the whole file shown.
function Review:comment_file()
  local file = self.dv:file()
  if not file then
    return
  end
  return self:_new_comment(position.file(file))
end

-- the thread the cursor is on; without one it says so
---@private
---@return gg.ui.ReviewThread|nil
---@return gg.Note|nil
function Review:_need_thread()
  local t, note = self:_at()
  if not t then
    edit.refuse("There is no thread on this line")
  end
  return t, note
end

--- `cr`: reply to the thread the cursor is on; the reply joins the review,
--- `post_now` sends it at once.
function Review:reply()
  local t, note = self:_need_thread()
  if not t then
    return
  end
  if t.pending then
    return edit.refuse("A pending comment has no replies yet: edit it instead")
  end
  -- from the line of the code: whoever wrote last
  note = note or t.replies[#t.replies] or t.root
  local seed = ""
  local who = not note.pending and note.author and note.author.username
  if who and not (self.me and who == self.me.username) then
    seed = "@" .. who .. " "
  end
  self.opened[t.id] = true
  return self:_compose({
    slot = { thread = t.id },
    what = "reply",
    busy = "Adding the reply to the review…",
    success = "Reply added to the review",
    title = "↩ Reply to thread",
    placeholder = "markdown, @ to mention",
    text = seed,
    resolve = t.resolvable and not t.resolved,
    labels = { submit = "Add to review", resolve = "Add & resolve" },
    alt = { key = self.dv.h.keys.post_now, desc = "Post now", busy = "Sending the reply…", success = "Reply added" },
    post = function(text, resolve, alt)
      if alt then
        return gg.notes.reply(self:_args({ noteable = "merge_request", discussion_id = t.id, body = text }))
      end
      return gg.reviews.create_draft(self:_args({ note = text, in_reply_to_discussion_id = t.id, resolve_discussion = resolve or nil }))
    end,
    apply = function(res, alt)
      self:_changed(res and res.id and (alt and res.id or ("draft:" .. tostring(res.id))) or t.id)
    end,
  })
end

-- your comment the cursor is on, or your last one in the thread on its line
---@private
function Review:_own()
  local t, note = self:_need_thread()
  if not t then
    return nil
  end
  local own = self:_own_note(t, note)
  if not own then
    edit.refuse(note and "Only your own comments can be changed" or "None of these comments is yours")
    return nil
  end
  return own, t
end

--- `ce`: edit your comment (published or pending).
function Review:edit_comment()
  local note, t = self:_own()
  if not note then
    return
  end
  return self:_compose({
    slot = { thread = t.id, note = note.id },
    what = "comment",
    busy = "Editing the comment…",
    success = "Comment updated",
    title = note.pending and "✎ Edit pending comment" or "✎ Edit comment",
    text = note.body or "",
    labels = { submit = "Save" },
    post = function(text)
      if note.pending then
        return gg.reviews.edit_draft(self:_args({ draft_id = note.draft_id, note = text }))
      end
      return gg.notes.edit(self:_args({ noteable = "merge_request", note_id = note.id, discussion_id = t.id, body = text }))
    end,
    apply = function()
      self:_changed(note.id)
    end,
  })
end

--- `cd`: delete your comment (published or pending).
function Review:delete_comment()
  if editing.busy(self.dv.h) then
    return
  end
  local note, t = self:_own()
  if not note then
    return
  end
  local first = text.truncate(text.clean((note.body or ""):match("^%s*([^\n]*)") or ""), 40)
  confirm.ask(("Delete %s \"%s\"?"):format(note.pending and "pending comment" or "comment", first), function()
    edit.run({
      what = "comment",
      busy = "Deleting the comment…",
      success = "Comment deleted",
      task = function()
        if note.pending then
          return gg.reviews.delete_draft(self:_args({ draft_id = note.draft_id }))
        end
        return gg.notes.delete(self:_args({ noteable = "merge_request", note_id = note.id, discussion_id = t.id }))
      end,
      alive = self.dv.h.alive,
      apply = function()
        self:_changed(nil)
      end,
    })
  end)
end

--- `cx`: resolve or reopen the thread the cursor is on (at once).
function Review:toggle_resolved()
  local t = self:_need_thread()
  if not t then
    return
  end
  if not t.resolvable then
    return edit.refuse("This thread cannot be resolved")
  end
  local resolve = not t.resolved
  edit.run({
    what = "thread",
    busy = resolve and "Resolving the thread…" or "Reopening the thread…",
    success = resolve and "Thread resolved" or "Thread reopened",
    task = function()
      return gg.notes.set_resolved(self:_args({ noteable = "merge_request", discussion_id = t.id, resolved = resolve }))
    end,
    alive = self.dv.h.alive,
    apply = function()
      self.opened[t.id] = nil -- folds with it, opens again
      self:_changed(t.id)
    end,
  })
end

-- ---------------------------------------------------------------- commit

--- How often, and how many times, the merge request is read again after a
--- push until GitLab shows the new head.
M.HEAD_POLL_MS = 1500
M.HEAD_POLL_TRIES = 10

-- write the buffers of the files edited here; the paths, or nil and why not
local function save(edited)
  local paths = vim.tbl_keys(edited)
  table.sort(paths)
  for _, path in ipairs(paths) do
    local buf = edited[path]
    if buf and vim.bo[buf].modified then
      local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
        vim.cmd("silent write")
      end)
      if not ok then
        return nil, ("Cannot save %s: %s"):format(path, tostring(err))
      end
    end
  end
  return paths
end

--- `gC`: save the files edited in the diff, stage them, commit (the commit
--- popup) and push; the review reloads on the new head. Only files that
--- were changed here are staged; when others are staged already it asks, as
--- the commit takes them along.
function Review:commit_push()
  local dv = self.dv
  local edited = dv.ed:edited()
  if next(edited) == nil then
    local key = fk(dv.h.keys.toggle_edit)
    return edit.refuse("No file was edited here" .. (key and (" · [" .. key .. "] edits the file in the diff") or ""))
  end
  local paths, why = save(edited)
  if not paths then
    return edit.refuse(why --[[@as string]])
  end
  local t = gg.task.run(function()
    local root = project.clone(self.ctx.root):await()
    if not root then
      return nil, gg.errors.new("validation", "Not in a git repository")
    end
    local staged, err = git.diff.index(root):await()
    if err then
      return nil, err
    end
    local others = {}
    for _, f in ipairs(staged or {}) do
      local path = f.new_path or f.old_path
      if edited[path] == nil then
        table.insert(others, path)
      end
    end
    return { root = root, others = others }
  end)
  dv:run("commit", t, function(r, err)
    if err then
      return edit.refuse("Cannot read the staged changes: " .. (err.message or tostring(err)))
    end
    if #r.others == 0 then
      return self:_stage_commit(r.root, paths)
    end
    local names = table.concat(vim.list_slice(r.others, 1, 3), ", ") .. (#r.others > 3 and (" and %d more"):format(#r.others - 3) or "")
    confirm.ask(("Also staged, and in the commit: %s. Go on?"):format(names), function()
      self:_stage_commit(r.root, paths)
    end)
  end)
end

-- stage `paths` and open the commit popup; once committed, push
---@private
function Review:_stage_commit(root, paths)
  local dv = self.dv
  local t = gg.task.run(function()
    local _, err = git.stage.add(root, paths):await()
    if err then
      return nil, err
    end
    local staged, serr = git.diff.index(root):await()
    if serr then
      return nil, serr
    end
    local head = git.repo.head(root):await()
    return { staged = #(staged or {}), branch = head and head.branch or nil }
  end)
  dv:run("commit", t, function(r, err)
    if err then
      return edit.refuse("Cannot stage the files: " .. (err.message or tostring(err)))
    end
    if r.staged == 0 then
      return edit.refuse("Nothing to commit: the files are as they were committed")
    end
    require("gg.ui.git.commit.view").open({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = root }, {
      branch = r.branch,
      on_commit = function()
        dv.ed:committed(paths)
        self:_push(root)
      end,
    })
  end)
end

-- push the branch; then wait for GitLab to have the new head and reload
---@private
function Review:_push(root)
  local alive = self.dv.h.alive
  require("gg.ui.git.remote").push({ root = root, stack = self.ctx.stack, alive = alive }, nil, function(ok)
    if not ok or not alive() then
      return
    end
    git.repo.head(root):on_done(function(head)
      if alive() then
        self:_await_head(head and head.sha, M.HEAD_POLL_TRIES)
      end
    end)
  end)
end

-- read the merge request until its head is `sha` (GitLab updates it a
-- moment after a push), then reload
---@private
function Review:_await_head(sha, tries)
  local dv = self.dv
  if not sha or tries <= 0 then
    return self:_changed_head()
  end
  dv:run("await_head", gg.merge_requests.get(self:_args()), function(mr)
    local refs = mr and mr.diff_refs
    if mr and ((refs and refs.head_sha) or mr.sha) == sha then
      return self:_changed_head()
    end
    dv.h.scope:after("await_head", M.HEAD_POLL_MS, function()
      self:_await_head(sha, tries - 1)
    end)
  end)
end

---@private
function Review:_changed_head()
  self:load()
  self.ctx.stack:changed("merge_request")
end

-- ---------------------------------------------------------------- submit

--- `cs`: submit the review: choose what it is (comment, approve, request
--- changes), write an optional summary, send. Also lists or discards the
--- pending comments.
function Review:submit()
  if editing.busy(self.dv.h) then
    return
  end
  local pending = #(self.drafts or {})
  confirm.select(submit.actions(pending), {
    prompt = submit.title(pending),
    format_item = function(a)
      return a.label
    end,
  }, function(action)
    if not action or self.dv.h.closed then
      return
    end
    if action.key == "show" then
      return self:_show_pending()
    elseif action.key == "discard" then
      return confirm.ask(("Discard %d pending comment%s?"):format(pending, pending == 1 and "" or "s"), function()
        edit.run({
          what = "review",
          busy = "Discarding the pending comments…",
          success = "Pending comments discarded",
          task = function()
            return gg.reviews.discard_drafts(self:_args(), { limit = self.ctx.cfg.limit })
          end,
          alive = self.dv.h.alive,
          apply = function()
            self:_changed(nil)
          end,
          rollback = function()
            self:_load_threads()
          end,
        })
      end)
    end
    self:_send(action)
  end)
end

-- choose a pending comment and go to it
---@private
function Review:_show_pending()
  local entries = submit.pending(self.drafts, self.discussions)
  confirm.select(entries, {
    prompt = "Pending comments",
    format_item = function(e)
      return e.text
    end,
  }, function(e)
    if not e or self.dv.h.closed then
      return
    end
    if not e.path then
      return edit.refuse("This pending comment is not on a file")
    end
    local shown = self.dv:show_path(e.path)
    if not shown and self.only then
      -- on another file than the one shown: every file from here on
      self.only = nil
      self:_set_files(self.dv)
      shown = self.dv:show_path(e.path)
    end
    if shown then
      self.dv.h.group:focus("content")
      self:_go_to(e.note)
    end
  end)
end

-- the summary, then the requests
---@private
function Review:_send(action)
  local head = self:_head()
  self.dv.h.group:focus("content")
  return self:_compose({
    what = "review",
    busy = "Submitting the review…",
    success = action.approve and "Review submitted and approved" or "Review submitted",
    title = "Review summary · optional",
    placeholder = "an overall comment · leave empty for none",
    place = { bottom = true },
    col = 0,
    width = self.dv.h:content_width(),
    allow_empty = true,
    labels = { submit = action.verb },
    post = function(text)
      return gg.task.run(function()
        -- new commits since the diff was loaded: the review would be on old code
        local version = gg.mr_changes.latest_version(self:_args()):await()
        if version and head and version.head_commit_sha ~= head then
          return nil, gg.errors.new("validation", "the merge request has new commits: reload and look at them first")
        end
        local _, err = gg.reviews.publish(self:_args({
          note = text ~= "" and text or nil,
          reviewer_state = action.reviewer_state,
        })):await()
        if err then
          return nil, err
        end
        if action.approve then
          local _, aerr = gg.reviews.approve(self:_args({ sha = head })):await()
          if aerr then
            return nil, aerr
          end
        end
        return true
      end)
    end,
    apply = function()
      self:_changed(nil)
    end,
  })
end

return M
