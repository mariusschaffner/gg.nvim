--- The review of a merge request: the diff viewer (`gg.ui.diff`) on the
--- merge request's diff, with its threads under the lines they are on and a
--- threads pane below the files.
---
--- Besides the viewer's keys: `i` comment on the line (or the visual
--- selection), `gc` reply, `gE` / `gD` edit / delete, `gX` resolve, `gs`
--- submit the review. Comments are added to the pending review (draft
--- notes); `post_now` in the composer posts one at once. In the files pane
--- `i` comments on the whole file.
---
--- `gL` edits the file in the diff (the viewer's edit mode) when the
--- project's local repository is on the merge request's source branch; `gC`
--- saves the files edited there, commits them (the commit popup) and pushes, then reloads once GitLab has the new head.
local activity_render = require("gg.ui.detail.activity.render")
local annotations = require("gg.ui.detail.review.annotations")
local confirm = require("gg.ui.components.confirm")
local date = require("gg.ui.lib.date")
local diff = require("gg.ui.diff")
local doc = require("gg.ui.lib.doc")
local edit = require("gg.ui.runtime.edit")
local editing = require("gg.ui.runtime.editing")
local edits = require("gg.ui.detail.edits")
local git = require("gg.git")
local gg = require("gg.gitlab")
local header = require("gg.ui.detail.header")
local hint = require("gg.ui.lib.hint")
local mr_render = require("gg.ui.detail.merge_request.render")
local keymap = require("gg.ui.lib.keymap")
local position = require("gg.ui.detail.review.position")
local project = require("gg.ui.project")
local source = require("gg.ui.detail.review.source")
local submit = require("gg.ui.detail.review.submit")
local thread_list = require("gg.ui.detail.review.thread_list")
local threads = require("gg.ui.detail.review.threads")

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
    counts = threads.counts({}, nil, nil),
  }, Review)
  self.dv = diff.open(ctx, self:_spec(item.path))
  self.h, self.screen = self.dv.h, self.dv.screen
  return self
end

-- what the diff viewer needs from a review
---@private
function Review:_spec(path)
  local k = self.ctx.cfg.keymaps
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
      place = function(_, file, rows)
        self.file_threads = self:_threads(file)
        return threads.place(rows, self.file_threads)
      end,
      draw = function(d, t, width)
        annotations
          .drawer({
            state = self.tstate,
            me = self.me and self.me.username or nil,
            utc_offset = date.utc_offset(),
            user_colors = self.ctx.cfg.user_colors,
            fold = fk(k.toggle_fold),
          })
          .draw(d, t, width)
      end,
      side = annotations.side,
    },
    before_render = function(dv)
      self.dv = dv
      self.counts = threads.counts(dv.list, self.discussions, self.drafts)
      if dv.status ~= "ready" or not dv:file() then
        self.file_threads = {}
      end
    end,
    header = function()
      self:_header()
    end,
    hints = function(dv, _, own)
      return { dv:hint("comment", "Comment"), own.viewed, own.next_file, dv:hint("submit_review", "Submit"), own.split, own.edit }
    end,
    footer_right = function()
      local pending = self.counts.pending
      return pending > 0 and { { (" %d pending "):format(pending), "GitlabBadgePending" } } or nil
    end,
    badges = function()
      return annotations.badges(self.counts.files)
    end,
    files_hints = function(dv, own)
      return { own.open, dv:hint("comment", "Comment") }
    end,
    actions = {
      {
        key = "comment",
        desc = "Comment",
        run = function()
          self:comment()
        end,
        visual = function(_, first, last)
          self:comment(first, last)
        end,
      },
      { key = "reply", desc = "Reply", run = function() self:reply() end },
      { key = "edit_comment", desc = "Edit the comment", run = function() self:edit_comment() end },
      { key = "delete_comment", desc = "Delete the comment", run = function() self:delete_comment() end },
      { key = "toggle_resolved", desc = "Resolve / unresolve", run = function() self:toggle_resolved() end },
      { key = "submit_review", desc = "Submit the review", run = function() self:submit() end },
      { key = "commit_push", desc = "Commit & push", hint = "Commit & push", live = true, run = function() self:commit_push() end },
    },
    files_actions = {
      {
        key = "comment",
        desc = "Comment on the file",
        run = function(dv)
          if dv:side_open(false) then
            self:comment_file()
          end
        end,
      },
      { key = "submit_review", desc = "Submit the review", run = function() self:submit() end },
    },
    pane = {
      name = "threads",
      render = function(dv, width)
        return self:_threads_pane(dv, width)
      end,
      actions = {
        { key = "submit_review", desc = "Submit the review", run = function() self:submit() end },
        { key = "open_item", desc = "Go to the thread", run = function() self:_threads_open() end },
      },
    },
    on_fold = function(_, info)
      return self:_fold_thread(info)
    end,
    cursor_hint = function(_, info, lnum, rows)
      return self:_hint(info, lnum, rows)
    end,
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

-- the discussions and the drafts; afterwards the cursor goes to the row
-- `follow(info)` accepts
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
      dv:go(follow)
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
    if c.pending > 0 then
      table.insert(meta, { (" · %d pending"):format(c.pending), "GitlabBadgePending" })
    end
  end
  local crumb = header.crumb("merge requests") .. "!" .. tostring(mr.iid) .. " › "
  h:set_header(body, header.border_title(width, crumb, "review", meta))
end

-- the threads pane: every thread by file
---@private
function Review:_threads_pane(dv, width)
  local groups, count = {}, 0
  if dv.status == "ready" then
    groups, count = thread_list.groups(dv.list, self.discussions, self.drafts, { me = self.me })
  end
  local d = thread_list.render({ width = width, status = dv.status, groups = groups })
  local padded = doc.new()
  padded:blank()
  padded:append(d)
  local open = keymap.list(dv.h.keys.open_item)
  return padded,
    { { (" Threads %s "):format(dv.status == "ready" and count or ""), "GitlabDetailTabActive" } },
    open[#open] and hint.chunks({ { key = open[#open], desc = "Open" } }) or ""
end

-- `<CR>` in the threads pane: show the file, the cursor on the thread
---@private
function Review:_threads_open()
  local dv = self.dv
  local f = dv.h.group.members.threads
  if not (f and vim.api.nvim_win_is_valid(f.win)) then
    return
  end
  local d = dv.h.docs[f.buf]
  local info = d and d.rows[vim.api.nvim_win_get_cursor(f.win)[1]]
  if not info then
    return
  end
  dv:show(info.index)
  dv.h.group:focus("content")
  if info.kind == "thread" then
    dv:go(function(i)
      return i.kind == "comment" and i.thread == info.thread
    end)
  end
end

-- `za` on a thread: fold its replies, or show a long comment in full
---@private
function Review:_fold_thread(info)
  if not info.thread then
    return false
  end
  local dv, st = self.dv, self.tstate
  if info.kind == "comment" and info.long then
    st.expanded_notes[info.note] = not st.expanded_notes[info.note] or nil
  else
    st.folded[info.thread] = not st.folded[info.thread] or nil
  end
  local note, thread = info.note, info.thread
  dv:render()
  if not dv:go(function(i)
    return i.note == note and i.thread == thread
  end) then
    dv:go(function(i)
      return i.thread == thread
    end)
  end
  return true
end

-- ---------------------------------------------------------------- comments

-- the thread and the note behind a row
---@private
function Review:_find(info)
  for _, t in ipairs(self.file_threads or {}) do
    if t.id == info.thread then
      if t.root.id == info.note then
        return t, t.root
      end
      for _, n in ipairs(t.replies) do
        if n.id == info.note then
          return t, n
        end
      end
      return t, nil
    end
  end
end

---@private
function Review:_mine(note)
  return note.pending or (self.me and note.author and note.author.username == self.me.username)
end

-- "[gc] reply · [gE] edit · [gD] delete · [gX] resolve · [za] expand" in
-- the bottom border of the comment under the cursor
---@private
function Review:_hint(info, lnum, rows)
  if info.kind ~= "comment" then
    return nil
  end
  local t, note = self:_find(info)
  if not t then
    return nil
  end
  local k = self.dv.h.keys
  local parts = {}
  if not t.pending then
    table.insert(parts, { fk(k.reply), "reply" })
  end
  if note and self:_mine(note) then
    table.insert(parts, { fk(k.edit_comment), "edit" })
    table.insert(parts, { fk(k.delete_comment), "delete" })
  end
  if t.resolvable then
    table.insert(parts, { fk(k.toggle_resolved), t.resolved and "unresolve" or "resolve" })
  end
  return activity_render.comment_hint(info, lnum, rows, parts, fk(k.toggle_fold))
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

---@private
function Review:_compose(o)
  return editing.compose(self.dv.h, vim.tbl_extend("force", {
    col = 2,
    width = math.floor(self.dv:width(o.win) * 0.9) - 2,
    mentions = function()
      return edits.mentions(self.mr, self.discussions)
    end,
    render = function()
      self.dv:render()
    end,
  }, o))
end

-- a new comment at `pos`, added to the review or posted at once; `place`
-- is in box `win`
---@private
function Review:_new_comment(pos, label, place, win)
  pos = self:_with_refs(pos)
  return self:_compose({
    win = win,
    what = "comment",
    busy = "Adding the comment to the review…",
    success = "Comment added to the review",
    title = "Comment · " .. label,
    placeholder = "write a comment · markdown, @ to mention",
    place = place,
    labels = { submit = "Add to review" },
    alt = { key = self.dv.h.keys.post_now, desc = "Post now", busy = "Posting the comment…", success = "Comment posted" },
    post = function(text, _, alt)
      if alt then
        return gg.notes.add(self:_args({ noteable = "merge_request", body = text, position = pos }))
      end
      return gg.reviews.create_draft(self:_args({ note = text, position = pos }))
    end,
    apply = function(res, alt)
      local id = alt and res and res.notes and res.notes[1] and res.notes[1].id or (res and res.id and ("draft:" .. tostring(res.id)))
      self:_changed(function(i)
        return i.note == id
      end)
    end,
  })
end

--- `i`: comment on the line under the cursor, or on lines `first` to
--- `last` (buffer lines) of a visual selection. On a thread it replies.
---@param first? integer
---@param last? integer
function Review:comment(first, last)
  local dv = self.dv
  local file = dv:file()
  if not file then
    return
  end
  local info, lnum, pane = dv:current()
  local d = dv.h.docs[pane.buf]
  if not first then
    if info and info.thread then
      return self:reply()
    end
    first, last = lnum, lnum
  end
  local pos, why = position.lines(file, d and d.rows[first], d and d.rows[last])
  if not pos then
    local key = fk(dv.h.keys.comment)
    return edit.refuse(why .. (key and (" ([" .. key .. "] in the files pane comments on the whole file)") or ""))
  end
  return self:_new_comment(pos, position.label(file, pos), { bufpos = last - 1 }, pane.win)
end

--- Comment on the whole file shown.
function Review:comment_file()
  local file = self.dv:file()
  if not file then
    return
  end
  local pos = position.file(file)
  -- side by side, comments on the file are in the new side's box
  local panes = self.dv:panes()
  return self:_new_comment(pos, position.label(file, pos), { bufpos = 0 }, panes[#panes].win)
end

-- the last row of thread `id` (0-based) and the box it is in
---@private
function Review:_thread_end(id)
  for _, p in ipairs(self.dv:panes()) do
    local d = self.dv.h.docs[p.buf]
    local last
    for lnum = 1, d and #d.lines or 0 do
      local info = d.rows[lnum]
      if info and info.thread == id and info.kind ~= "gap" then
        last = lnum
      end
    end
    if last then
      return last - 1, p
    end
  end
  return nil, nil
end

--- `gc`: reply to the thread under the cursor; the reply joins the review,
--- `post_now` sends it at once.
function Review:reply()
  local info = self.dv:current()
  if not (info and info.thread) then
    return
  end
  local t, note = self:_find(info)
  if not t then
    return
  end
  if t.pending then
    return edit.refuse("A pending comment has no replies yet: edit it instead")
  end
  local seed = ""
  local who = note and not note.pending and note.author and note.author.username
  if who and not (self.me and who == self.me.username) then
    seed = "@" .. who .. " "
  end
  local after, pane = self:_thread_end(t.id)
  return self:_compose({
    win = pane and pane.win or nil,
    what = "reply",
    busy = "Adding the reply to the review…",
    success = "Reply added to the review",
    title = "↩ Reply to thread",
    placeholder = "write a reply · markdown, @ to mention",
    text = seed,
    place = after and { bufpos = after } or nil,
    col = 6,
    width = math.floor(self.dv:width(pane and pane.win) * 0.9) - 6,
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
      local id = res and res.id and (alt and res.id or ("draft:" .. tostring(res.id)))
      self:_changed(function(i)
        return i.note == id
      end)
    end,
  })
end

-- the comment under the cursor when it is yours
---@private
function Review:_own()
  local info = self.dv:current()
  if not (info and info.kind == "comment") then
    return nil
  end
  local t, note = self:_find(info)
  if not note then
    return nil
  end
  if not self:_mine(note) then
    edit.refuse("Only your own comments can be changed")
    return nil
  end
  return note, t
end

--- `gE`: edit your comment (published or pending) under the cursor.
function Review:edit_comment()
  local note, t = self:_own()
  if not note then
    return
  end
  local head, win
  for _, p in ipairs(self.dv:panes()) do
    local d = self.dv.h.docs[p.buf]
    for lnum = 1, d and #d.lines or 0 do
      local info = d.rows[lnum]
      if info and info.note == note.id and info.thread == t.id then
        head, win = lnum - 1, p.win
        break
      end
    end
    if head then
      break
    end
  end
  return self:_compose({
    win = win,
    what = "comment",
    busy = "Editing the comment…",
    success = "Comment updated",
    title = note.pending and "✎ Edit pending comment" or "✎ Edit comment",
    text = note.body or "",
    place = head and { bufpos = head } or nil,
    post = function(text)
      if note.pending then
        return gg.reviews.edit_draft(self:_args({ draft_id = note.draft_id, note = text }))
      end
      return gg.notes.edit(self:_args({ noteable = "merge_request", note_id = note.id, discussion_id = t.id, body = text }))
    end,
    apply = function()
      self:_changed(function(i)
        return i.note == note.id
      end)
    end,
  })
end

--- `gD`: delete your comment (published or pending) under the cursor.
function Review:delete_comment()
  local note, t = self:_own()
  if not note then
    return
  end
  confirm.ask(note.pending and "Delete pending comment?" or "Delete comment?", function()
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

--- `gX`: resolve or unresolve the thread under the cursor (at once).
function Review:toggle_resolved()
  local info = self.dv:current()
  if not (info and info.thread) then
    return
  end
  local t = self:_find(info)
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
      self:_changed(function(i)
        return i.thread == t.id
      end)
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

--- `gs`: submit the review: choose what it is (comment, approve, request
--- changes), write an optional summary, send. Also lists or discards the
--- pending comments.
function Review:submit()
  if self.dv.h.editing then
    return edit.refuse("Finish the current edit first")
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
      self.dv:go(function(i)
        return i.note == e.note
      end)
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
