--- The merge layout of the diff viewer: a conflicted file (status "U")
--- shown as its two sides on top and the file itself below.
---
---   ╭ main · ours ──────────╮╭ topic · theirs ────────╮
---   ╰───────────────────────╯╰───────────────────────╯
---   ╭ Result · src/a.lua ──────────────── conflict 1/2 ╮
---   ╰──────────────────────────────────────────────────╯
---
--- The sides (and the base, `gb`) are docs the viewer renders, level with
--- the result row for row (`gg.ui.diff.align`). The result is the file's
--- own buffer: `:w`, undo, the LSP and the user's mappings work in it. The
--- viewer adds its keys there buffer-locally (the user's own mappings of
--- the same keys come back when the viewer closes), its decorations as
--- extmarks, and parses the conflicts again as the buffer changes.
---
--- `gV` puts the boxes in three columns (ours | result | theirs). Taking a
--- side replaces the conflict under the cursor (one undo step); a conflict
--- already taken remembers its parts, so another side can be taken.
---
--- Like the rest of the viewer it knows nothing about git: the versions and
--- the names come from the spec (`spec.merge`).
local align = require("gg.ui.diff.align")
local conflict = require("gg.ui.diff.conflict")
local doc = require("gg.ui.lib.doc")
local edit = require("gg.ui.runtime.edit")
local float = require("gg.ui.components.float")
local hint = require("gg.ui.lib.hint")
local keys_of = require("gg.ui.runtime.keys")
local line = require("gg.ui.lib.line")
local modified = require("gg.ui.components.modified")
local keymap = require("gg.ui.lib.keymap")
local render = require("gg.ui.diff.render")

local M = {}

--- The result's share of the height, stacked, and its least height.
M.RESULT_SHARE = 0.55
M.RESULT_MIN = 8
--- Milliseconds of quiet after an edit before the conflicts are parsed again.
M.DEBOUNCE_MS = 150

M.RESULT_WIN_OPTS = {
  wrap = false,
  number = true,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  cursorline = true,
}

---@class gg.ui.diff.MergeSide one version of a conflicted file
---@field lines string[]|nil its lines; nil: no text to show (binary, deleted, a submodule)
---@field note? string what is shown instead of lines ("deleted in topic", "binary file")

---@class gg.ui.diff.Merge what a source gives for a conflicted file
---@field path string the result's absolute path
---@field ours gg.ui.diff.MergeSide
---@field theirs gg.ui.diff.MergeSide
---@field base gg.ui.diff.MergeSide|nil nil: no common ancestor
---@field labels { ours: string, theirs: string, base?: string } the sides' names ("main", "1a2b3c4 Fix it")
---@field message? string the file cannot be merged line by line (a deleted side, a binary file): what the result box says instead
---@field choices? gg.ui.Hint[] under the message: the source's keys for it

---@class gg.ui.diff.MergeEntry
---@field status "loading"|"ready"|"error"
---@field err string|nil
---@field data gg.ui.diff.Merge|nil
---@field buf integer|nil the result's buffer (text files)
---@field regions gg.ui.diff.Region[]
---@field layout gg.ui.diff.Layout|nil
---@field changed table<string, table<integer, true>>
---@field picked { id: integer, region: gg.ui.diff.Region, how: string }[] conflicts taken: their lines, and the parts they had

-- the region keys: keymap name -> what is taken
M.TAKES = {
  { name = "merge_ours", how = "ours", desc = "Ours" },
  { name = "merge_theirs", how = "theirs", desc = "Theirs" },
  { name = "merge_both", how = "both", desc = "Both" },
  { name = "merge_both_reverse", how = "both_theirs_first", desc = "Both, theirs first" },
  { name = "merge_none", how = "none", desc = "None" },
  { name = "merge_base", how = "base", desc = "Base" },
}

local function on_result(key, desc, run)
  return {
    key = key,
    desc = desc,
    run = function(dv)
      run(dv.mg)
    end,
  }
end

local function takes()
  local out = {}
  for _, t in ipairs(M.TAKES) do
    table.insert(out, on_result(t.name, t.desc, function(mg)
      mg:take(t.how)
    end))
  end
  return out
end

local BASE_BOX = on_result("merge_base_box", "Show / hide the base", function(mg)
  mg:toggle_base()
end)

--- The keys of the result buffer (the view of these is the diff viewer).
---@type gg.ui.Action[]
M.ACTIONS = takes()
vim.list_extend(M.ACTIONS, {
  on_result("next_hunk", "Next conflict", function(mg)
    mg:jump(1)
  end),
  on_result("prev_hunk", "Previous conflict", function(mg)
    mg:jump(-1)
  end),
  on_result("review_focus", "Next box", function(mg)
    mg:cycle()
  end),
  on_result("toggle_split", "Columns / stacked", function(mg)
    mg:toggle_columns()
  end),
  BASE_BOX,
})

--- The merge layout's keys in the boxes the viewer shares with a diff; they
--- apply while `when(dv)`.
---@param when fun(dv: gg.ui.DiffView): boolean
---@return gg.ui.Action[]
function M.box_actions(when)
  local out = takes()
  table.insert(out, BASE_BOX)
  return vim.tbl_map(function(a)
    return vim.tbl_extend("force", a, { when = when })
  end, out)
end

---@class gg.ui.diff.MergeState
---@field dv gg.ui.DiffView
---@field entries table<string, gg.ui.diff.MergeEntry> by file path
---@field columns boolean three columns instead of stacked
---@field show_base boolean the base box
local State = {}
State.__index = State

--- The merge state of viewer `dv`.
---@param dv gg.ui.DiffView
---@return gg.ui.diff.MergeState
function M.new(dv)
  return setmetatable({
    dv = dv,
    entries = {},
    columns = false,
    show_base = false,
    ns = vim.api.nvim_create_namespace("gg.ui.diff.merge"),
    ns_cur = vim.api.nvim_create_namespace("gg.ui.diff.merge.current"),
    ns_picked = vim.api.nvim_create_namespace("gg.ui.diff.merge.picked"),
    augroup = vim.api.nvim_create_augroup(("gg.ui.diff.merge.%s"):format(tostring(dv):match("0x%x+") or vim.uv.hrtime()), { clear = true }),
    attached = {}, -- buf -> { maps = { lhs = saved map|false } }
  }, State)
end

local function fk(k)
  return keymap.first(k)
end

--- True when `file` is shown in the merge layout.
---@param file gg.ui.diff.File|nil
---@return boolean
function State:wants(file)
  return file ~= nil and file.status == "U" and self.dv.spec.merge ~= nil
end

---@return gg.ui.diff.MergeEntry|nil
function State:entry()
  local file = self.dv:file()
  return file and self.entries[file.path] or nil
end

-- text on both sides: the result is the file's buffer
local function is_text(data)
  return data and not data.message and data.ours and data.ours.lines and data.theirs and data.theirs.lines and true or false
end

--- Forget every file's versions (a reload); the buffers keep their text.
function State:reset()
  for buf in pairs(self.attached) do
    self:_detach(buf)
  end
  self.entries = {}
end

--- Forget one file (its conflicts were written again: the buffer reloads
--- from the disk when it was not modified).
---@param path string
function State:forget(path)
  local e = self.entries[path]
  if e and e.buf then
    self:_detach(e.buf)
  end
  self.entries[path] = nil
end

--- The number of conflicts left in a file shown, nil when it was not
--- opened (its buffer is not known yet).
---@param path string
---@return integer|nil
function State:count(path)
  local e = self.entries[path]
  if e and e.status == "ready" and e.buf then
    return #e.regions
  end
  return nil
end

--- The result buffer of a file, when it has one.
---@param path string
---@return integer|nil
function State:buffer(path)
  local e = self.entries[path]
  return e and e.buf and vim.api.nvim_buf_is_valid(e.buf) and e.buf or nil
end

-- ---------------------------------------------------------------- loading

-- the file's buffer, loaded; reloaded from the disk when it is not modified
local function open_buffer(path)
  local buf = vim.fn.bufadd(path)
  if not vim.api.nvim_buf_is_loaded(buf) then
    pcall(vim.fn.bufload, buf)
  elseif not vim.bo[buf].modified then
    pcall(vim.api.nvim_buf_call, buf, function()
      vim.cmd("silent! edit!")
    end)
  end
  vim.bo[buf].buflisted = true
  return buf
end
M.open_buffer = open_buffer

---@private
function State:_load(file)
  local e = { status = "loading", regions = {}, changed = {}, picked = {} }
  self.entries[file.path] = e
  -- an answer while `draw` still runs needs no redraw of its own
  local sync = true
  self.dv.spec.merge(self.dv, file, function(data, err)
    if self.dv.h.closed or self.entries[file.path] ~= e then
      return
    end
    if err or not data then
      e.status, e.err = "error", err and (err.message or tostring(err)) or "No versions"
    else
      e.status, e.data = "ready", data
      if is_text(data) then
        e.buf = open_buffer(data.path)
        local base = data.base and data.base.lines or nil
        e.changed = {
          ours = align.changed(base, data.ours.lines),
          theirs = align.changed(base, data.theirs.lines),
        }
        self:_attach(e)
        self:_parse(e)
      end
    end
    if not sync and self.dv:file() and self.dv:file().path == file.path then
      self.dv:render()
      self.dv:first_change()
    end
  end)
  sync = false
end

-- the conflicts of the result and the rows of the sides, from its lines
---@private
function State:_parse(e)
  if not (e.buf and vim.api.nvim_buf_is_valid(e.buf)) then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(e.buf, 0, -1, false)
  e.regions = conflict.regions(lines)
  local sides = { ours = e.data.ours.lines, theirs = e.data.theirs.lines }
  if self.show_base and e.data.base and e.data.base.lines then
    sides.base = e.data.base.lines
  end
  e.layout = align.layout(lines, e.regions, sides)
end

-- ---------------------------------------------------------------- the result buffer

--- Map the keys of `list` and the source's (those with `a[flag]`) in a file's
--- own buffer, keeping the user's mappings there to put them back (`maps`
--- of `st.attached[buf]`).
---@param st { attached: table<integer, { maps: table }>, dv: gg.ui.DiffView }
---@param buf integer
---@param list gg.ui.Action[]
---@param flag "merge"|"live"
function M.map_file(st, buf, list, flag)
  local dv, att = st.dv, st.attached[buf]
  local ctx = dv.h:key_context()
  local own = vim.tbl_filter(function(a)
    return a[flag] == true
  end, dv.spec.actions or {})
  ctx.tab = nil
  ctx.sets = function()
    return { { list = { keys_of.help_action(function()
      return ctx
    end) }, view = dv }, { list = list, view = dv }, { list = own, view = dv } }
  end
  keys_of.bind_file(ctx, function(lhs, fn, desc)
    if att.maps[lhs] == nil then
      local old
      vim.api.nvim_buf_call(buf, function()
        old = vim.fn.maparg(lhs, "n", false, true)
      end)
      att.maps[lhs] = (type(old) == "table" and old.buffer == 1) and old or false
    end
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end)
end

---@private
function State:_attach(e)
  local buf = e.buf
  if self.attached[buf] then
    return
  end
  self.attached[buf] = { maps = {} }
  local dv = self.dv
  M.map_file(self, buf, M.ACTIONS, "merge")
  local function changed()
    dv.h.scope:after("merge:edited", M.DEBOUNCE_MS, function()
      if self.attached[buf] then
        self:refresh()
      end
    end)
  end
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { group = self.augroup, buffer = buf, callback = changed })
  local function chrome()
    if not dv.h.closed and dv.mode == "merge" then
      self:chrome()
    end
  end
  vim.api.nvim_create_autocmd("BufWritePost", { group = self.augroup, buffer = buf, callback = chrome })
  self.attached[buf].modified_au = modified.watch(self.augroup, buf, chrome)
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = self.augroup,
    buffer = buf,
    callback = function()
      if not dv.h.closed and dv.mode == "merge" and self:result_win() == vim.api.nvim_get_current_win() then
        self:follow_result()
        self:_current()
        self:chrome()
      end
    end,
  })
end

-- take the viewer's keys, decorations and autocommands off a buffer
---@private
function State:_detach(buf)
  local att = self.attached[buf]
  if not att then
    return
  end
  self.attached[buf] = nil
  if att.modified_au then
    pcall(vim.api.nvim_del_autocmd, att.modified_au)
  end
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  for lhs, old in pairs(att.maps) do
    pcall(vim.keymap.del, "n", lhs, { buffer = buf })
    if old then
      pcall(vim.api.nvim_buf_call, buf, function()
        vim.fn.mapset("n", false, old)
      end)
    end
  end
  for _, ns in ipairs({ self.ns, self.ns_picked }) do
    pcall(vim.api.nvim_buf_clear_namespace, buf, ns, 0, -1)
  end
  pcall(vim.api.nvim_clear_autocmds, { group = self.augroup, buffer = buf })
end

--- Everything off the buffers (the viewer closes).
function State:teardown()
  self:reset()
  pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
end

--- Parse the result again and redraw the merge layout (after an edit).
function State:refresh()
  local e = self:entry()
  if not (e and e.buf) then
    return
  end
  self:_parse(e)
  if self.dv.mode == "merge" then
    self:draw()
    self.dv:_side()
    if self.dv.spec.header then
      self.dv.spec.header(self.dv)
    end
  end
end

-- ---------------------------------------------------------------- layout

-- `n` boxes side by side in `rect` (borders between them)
local function columns(rect, n)
  local border = 2
  local room = rect.width - border * (n - 1)
  local out, col = {}, rect.col
  for i = 1, n do
    local w = math.max(1, math.floor(room / n) + (i <= room % n and 1 or 0))
    table.insert(out, { row = rect.row, col = col, width = w, height = rect.height })
    col = col + w + border
  end
  return out
end
M.columns = columns

--- The boxes of the merge layout inside the content's rect.
---@param r table<string, gg.ui.Rect>
---@return table<string, gg.ui.Rect>
function State:rects(r)
  local c = r.content
  if not c then
    return r
  end
  local base = self.base_open == true
  if self.columns then
    local names = base and { "content", "base", "result", "right" } or { "content", "result", "right" }
    for i, rect in ipairs(columns(c, #names)) do
      r[names[i]] = rect
    end
    return r
  end
  local border = 2
  local result_h = math.max(M.RESULT_MIN, math.floor((c.height - border) * M.RESULT_SHARE))
  local top_h = c.height - border - result_h
  if top_h < 3 then
    top_h = math.max(1, math.floor((c.height - border) / 2))
    result_h = math.max(1, c.height - border - top_h)
  end
  local top = { row = c.row, col = c.col, width = c.width, height = top_h }
  local names = base and { "content", "base", "right" } or { "content", "right" }
  for i, rect in ipairs(columns(top, #names)) do
    r[names[i]] = rect
  end
  r.result = { row = c.row + top_h + border, col = c.col, width = c.width, height = result_h }
  return r
end

--- The result box's window, nil when it is not open.
---@return integer|nil
function State:result_win()
  local f = self.dv.h.group.members.result
  return f and vim.api.nvim_win_is_valid(f.win) and f.win or nil
end

-- the result box shows `buf` (the file, or a buffer of the host's)
---@private
function State:_result_box(buf)
  local g = self.dv.h.group
  local f = g.members.result
  if not f then
    g:add({
      name = "result",
      focusable = true,
      buf = buf,
      title = " ",
      win_opts = M.RESULT_WIN_OPTS,
      winhighlight = "CursorLine:GitlabCursorLine",
    })
    return true
  end
  if vim.api.nvim_win_get_buf(f.win) ~= buf then
    float.show(f.win, buf, M.RESULT_WIN_OPTS)
    f.buf = buf
  end
  return false
end

-- the base box exists while it is asked for and the file has a base
---@private
function State:_base_box(want)
  local dv = self.dv
  local g = dv.h.group
  self.base_open = want
  if want and not g.members.base then
    g:add({
      name = "base",
      focusable = true,
      buf = dv.h:buf("base"),
      title = " ",
      win_opts = dv.PANE_WIN_OPTS,
      winhighlight = "CursorLine:GitlabCursorLine",
    })
    if not dv._base_ready then
      dv._base_ready = true
      dv:_box_setup("base", function()
        local b = g.members.base
        return b and b.win or nil
      end, "base")
    end
    return true
  elseif not want and g.members.base then
    if vim.api.nvim_get_current_win() == g.members.base.win then
      g:focus("content")
    end
    g:remove("base")
    return true
  end
  return false
end

--- Leave the merge layout (a file that is not in conflict is shown).
function State:leave()
  local g = self.dv.h.group
  for _, buf in pairs(self.dv.h.bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.ns_cur, 0, -1)
    end
  end
  local changed = false
  if g.members.result then
    if vim.api.nvim_get_current_win() == g.members.result.win then
      g:focus("content")
    end
    g:remove("result")
    changed = true
  end
  changed = self:_base_box(false) or changed
  if changed then
    g:relayout()
  end
end

-- ---------------------------------------------------------------- drawing

local function note_doc(text_, hl)
  local d = doc.new()
  d:blank()
  d:text(" " .. text_, hl or "GitlabDetailMuted")
  return d
end

-- a side without alignment (a file that is not merged line by line)
local function plain_doc(side)
  if not side or not side.lines then
    return note_doc(side and side.note or "No version")
  end
  local rows = {}
  for i = 1, #side.lines do
    rows[i] = { line = i, result = i }
  end
  return render.render_merge({ layout = { rows = { s = rows } }, sides = { s = side.lines } }).s
end

--- Draw the merge layout of the file shown (`dv.mode` is "merge").
function State:draw()
  local dv = self.dv
  local h = dv.h
  local file = dv:file()
  if not file then
    return
  end
  local e = self.entries[file.path]
  if not e then
    self:_load(file)
    e = self.entries[file.path]
  end
  local data = e.data
  local base_side = data and data.base
  local want_base = self.show_base and data ~= nil and base_side ~= nil and (base_side.lines ~= nil or not is_text(data))
  local relayout = self:_base_box(want_base)
  dv:_sync_split_pane()
  -- the result box: the file's buffer, else a buffer of the host's with a message
  local docs
  if e.status ~= "ready" then
    local msg = e.status == "loading" and "Loading the versions…" or (e.err or "Failed to load the versions")
    relayout = self:_result_box(h:buf("result")) or relayout
    h:write(h:buf("result"), note_doc(msg, e.status == "error" and "GitlabDetailError" or nil))
    docs = { ours = doc.new(), theirs = doc.new(), base = doc.new() }
  elseif not is_text(data) then
    relayout = self:_result_box(h:buf("result")) or relayout
    local d = note_doc(data.message or "This file cannot be merged line by line", "GitlabDetailValue")
    if data.choices and #data.choices > 0 then
      d:blank()
      local l = line.new():add(" ")
      for _, c in ipairs(hint.chunks(data.choices, { pad = false })) do
        l:add(c[1], c[2])
      end
      d:line(l)
    end
    h:write(h:buf("result"), d)
    docs = { ours = plain_doc(data.ours), theirs = plain_doc(data.theirs), base = plain_doc(base_side) }
  else
    relayout = self:_result_box(e.buf) or relayout
    if not e.layout then
      self:_parse(e)
    end
    local sides = { ours = data.ours.lines, theirs = data.theirs.lines, base = base_side and base_side.lines or nil }
    docs = render.render_merge({ layout = e.layout, sides = sides, changed = e.changed })
    self:_decorate(e)
  end
  if relayout then
    h.group:relayout()
  end
  local boxes = { ours = h:buf(dv.TAB), theirs = h:buf("right"), base = h.group.members.base and h:buf("base") or nil }
  for name, buf in pairs(boxes) do
    local d = docs[name] or doc.new()
    h:write(buf, d)
    dv:_syntax(buf, d, file, "whole")
  end
  self:_current()
  self:chrome()
end

-- the result's extmarks: the markers, the parts, the virtual lines that
-- keep it level with the sides, what was taken
---@private
function State:_decorate(e)
  local buf = e.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
  local k = self.dv.h.keys
  local labels = e.data.labels or {}
  local function mark(row, opts)
    opts.priority = opts.priority or 20
    opts.strict = false
    pcall(vim.api.nvim_buf_set_extmark, buf, self.ns, row, 0, opts)
  end
  local function tint(from, to, hl)
    for l = from, to do
      mark(l - 1, { line_hl_group = hl, priority = 10 })
    end
  end
  local keys = {}
  for _, t in ipairs({ M.TAKES[1], M.TAKES[2], M.TAKES[3] }) do
    table.insert(keys, self.dv:hint(t.name, t.desc:lower()))
  end
  for _, r in ipairs(e.regions) do
    for _, l in ipairs({ r.first, r.base_at, r.split, r.last }) do
      mark(l - 1, { end_row = l, end_col = 0, hl_group = "GitlabMergeMarker", hl_eol = true })
    end
    local virt = { { "  " .. (labels.ours or "ours") .. " · ours  ", "GitlabMergeOursSign" } }
    vim.list_extend(virt, hint.chunks(keys))
    mark(r.first - 1, { virt_text = virt, virt_text_pos = "eol" })
    mark(r.split - 1, { virt_text = { { "  " .. (labels.theirs or "theirs") .. " · theirs below", "GitlabMergeTheirsSign" } }, virt_text_pos = "eol" })
    tint(r.first + 1, (r.base_at or r.split) - 1, "GitlabMergeOurs")
    if r.base_at then
      tint(r.base_at + 1, r.split - 1, "GitlabMergeBase")
    end
    tint(r.split + 1, r.last - 1, "GitlabMergeTheirs")
  end
  local count = vim.api.nvim_buf_line_count(buf)
  for at, n in pairs(e.layout and e.layout.above or {}) do
    local virt = {}
    for _ = 1, n do
      table.insert(virt, { { string.rep(" ", 4) .. render.MERGE_FILLER:rep(2), "GitlabMergeFiller" } })
    end
    if at <= count then
      mark(at - 1, { virt_lines = virt, virt_lines_above = true })
    else
      mark(math.max(0, count - 1), { virt_lines = virt })
    end
  end
  -- conflicts taken: what was taken, on their first line
  for _, p in ipairs(e.picked) do
    local pos = vim.api.nvim_buf_get_extmark_by_id(buf, self.ns_picked, p.id, { details = true })
    if pos[1] and pos[3] and pos[3].end_row and pos[3].end_row > pos[1] then
      mark(pos[1], { virt_text = { { "  ✓ " .. p.how:gsub("_", " "), "GitlabMergeResolved" } }, virt_text_pos = "eol" })
    end
  end
end

-- the rows of the conflict under the cursor, in the side boxes
---@private
function State:_current()
  local dv = self.dv
  local h = dv.h
  local e = self:entry()
  local region = e and e.layout and self:region_here(e) or nil
  for _, name in ipairs({ dv.TAB, "right", "base" }) do
    local buf = h.bufs[name]
    if buf and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, self.ns_cur, 0, -1)
      local d = h.docs[buf]
      if region and d then
        for lnum, info in pairs(d.rows) do
          if info.region == region then
            pcall(vim.api.nvim_buf_set_extmark, buf, self.ns_cur, lnum - 1, 0, { line_hl_group = "GitlabMergeCurrent", priority = 15 })
          end
        end
      end
    end
  end
end

--- The hints of the merge layout, by name (for `spec.hints`).
---@return table<string, gg.ui.Hint>
function State:own_hints()
  local dv = self.dv
  local out = {}
  for _, t in ipairs(M.TAKES) do
    out[t.how] = dv:hint(t.name, t.desc)
  end
  out.next = dv:hint("next_hunk", "Next conflict")
  out.columns = dv:hint("toggle_split", self.columns and "Stacked" or "Columns")
  out.base_box = dv:hint("merge_base_box", self.show_base and "Hide base" or "Base")
  out.focus = dv:hint("review_focus", "Next box")
  return out
end

--- The border labels of the boxes.
function State:chrome()
  local dv = self.dv
  local h = dv.h
  local file = dv:file()
  local e = self:entry()
  if not (file and e) then
    return
  end
  local labels = e.data and e.data.labels or {}
  local function title(name, word)
    return { { " " .. (name or word) .. " ", "GitlabDetailTabActive" }, { "· " .. word .. " ", "GitlabDetailMuted" } }
  end
  h:set_title(title(labels.ours, "ours"))
  h:set_right(nil, nil)
  h:set_hints(dv.TAB, {})
  h.group:set_labels("right", { title = title(labels.theirs, "theirs"), title_right = "", footer = "", footer_right = "" })
  if h.group.members.base then
    h.group:set_labels("base", { title = title(labels.base or "base", "base"), title_right = "", footer = "", footer_right = "" })
  end
  local own = self:own_hints()
  local hints = dv.spec.hints and dv.spec.hints(dv, file, own) or { own.ours, own.theirs, own.both, own.next }
  hints = dv.listed(hints)
  local right = {}
  local buf = e.buf
  local modified = buf and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].modified
  if e.status == "ready" and buf then
    local n = #e.regions
    local at = self:region_here(e)
    local s = n == 0 and " resolved " or (at and (" conflict %d/%d "):format(at, n) or (" %d conflict%s "):format(n, n == 1 and "" or "s"))
    right = { { s, n == 0 and "GitlabMergeResolved" or "GitlabMergeConflict" } }
  end
  local t = { { " Result · " .. file.path .. " ", "GitlabDetailTabActive" } }
  if modified then
    table.insert(t, { "[+] ", "GitlabDetailMuted" })
  end
  local fr = hint.chunks(dv.listed({ own.columns, own.base_box }))
  h.group:set_labels("result", {
    title = t,
    title_right = right,
    footer = #hints > 0 and hint.chunks(hints) or "",
    footer_right = fr,
  })
end

-- ---------------------------------------------------------------- moving

-- the result line the cursor is on, or faces in a side box
---@private
function State:_result_line(e)
  local dv = self.dv
  local cur = vim.api.nvim_get_current_win()
  local rw = self:result_win()
  if rw and (cur == rw or not dv:_side_box_win(cur)) then
    return vim.api.nvim_win_get_cursor(rw)[1], "result"
  end
  local lnum = vim.api.nvim_win_get_cursor(cur)[1]
  local layout = e.layout
  if not layout then
    return lnum, "side"
  end
  -- a row facing a virtual line: the result line below it
  for row = lnum, #(layout.rows.ours or {}) do
    if layout.result_of[row] then
      return layout.result_of[row], "side"
    end
  end
  return vim.api.nvim_buf_line_count(e.buf), "side"
end

--- The index of the conflict under the cursor (or faced by it), else nil.
---@param e gg.ui.diff.MergeEntry
---@return integer|nil
function State:region_here(e)
  if not e.layout then
    return nil
  end
  local dv = self.dv
  local cur = vim.api.nvim_get_current_win()
  if dv:_side_box_win(cur) then
    local d = dv.h.docs[vim.api.nvim_win_get_buf(cur)]
    local info = d and d.rows[vim.api.nvim_win_get_cursor(cur)[1]]
    if info and info.region then
      return info.region
    end
  end
  local lnum = self:_result_line(e)
  return conflict.at(e.regions, lnum)
end

-- a conflict already taken under result line `lnum`: its record and range
local function picked_at(st, e, lnum)
  for _, p in ipairs(e.picked) do
    local pos = vim.api.nvim_buf_get_extmark_by_id(e.buf, st.ns_picked, p.id, { details = true })
    local first, last = pos[1], pos[3] and pos[3].end_row
    if first and last and lnum - 1 >= first and lnum - 1 < math.max(last, first + 1) then
      return p, first, last
    end
  end
  return nil
end

--- Take `how` for the conflict under the cursor (or the one taken there
--- before: its parts are remembered).
---@param how gg.ui.diff.Take
function State:take(how)
  local e = self:entry()
  if not (e and e.buf and e.layout) then
    return edit.refuse("No conflict here")
  end
  local k = self:region_here(e)
  local region, first, last, prev
  if k then
    region = e.regions[k]
    first, last = region.first - 1, region.last
  else
    local lnum = self:_result_line(e)
    local p, f, l = picked_at(self, e, lnum)
    if not p then
      return edit.refuse("Put the cursor on a conflict")
    end
    prev, region, first, last = p, p.region, f, l
  end
  local lines, why = conflict.take(region, how)
  if not lines then
    if why == "no base" then
      return edit.refuse(("No base in the markers · [%s] writes the conflict again with it"):format(fk(self.dv.h.keys.merge_restore) or "gR"))
    end
    return edit.refuse("Cannot take that")
  end
  vim.api.nvim_buf_set_lines(e.buf, first, last, false, lines)
  if prev then
    pcall(vim.api.nvim_buf_del_extmark, e.buf, self.ns_picked, prev.id)
    for i, p in ipairs(e.picked) do
      if p == prev then
        table.remove(e.picked, i)
        break
      end
    end
  end
  local id = vim.api.nvim_buf_set_extmark(e.buf, self.ns_picked, first, 0, {
    end_row = first + #lines,
    end_col = 0,
    right_gravity = false,
    end_right_gravity = true,
    strict = false,
  })
  table.insert(e.picked, { id = id, region = region, how = how })
  self.dv.h.scope:stop("merge:edited")
  self:_parse(e)
  self:draw()
  self.dv:_side()
  if self.dv.spec.header then
    self.dv.spec.header(self.dv)
  end
  -- the cursor on what was taken
  local rw = self:result_win()
  if rw and vim.api.nvim_get_current_win() == rw then
    pcall(vim.api.nvim_win_set_cursor, rw, { math.min(first + 1, math.max(1, vim.api.nvim_buf_line_count(e.buf))), 0 })
  end
  self:follow_result()
end

--- Take a side whole for the conflict under the cursor of a side box
--- (`<CR>` there): the side of that box.
function State:take_box_side()
  local name = self.dv:_side_box_win(vim.api.nvim_get_current_win())
  if name == "content" then
    return self:take("ours")
  elseif name == "right" then
    return self:take("theirs")
  elseif name == "base" then
    return self:take("base")
  end
end

--- The next (1) or previous (-1) conflict, wrapping around.
---@param dir 1|-1
function State:jump(dir)
  local e = self:entry()
  if not (e and e.buf and e.layout) then
    return
  end
  if #e.regions == 0 then
    return edit.refuse("No conflicts left in this file")
  end
  local lnum = self:_result_line(e)
  local k = conflict.step(e.regions, lnum, dir) or (dir > 0 and 1 or #e.regions)
  self:goto_region(k)
end

--- The cursor to conflict `k` (in the box in use).
---@param k integer
function State:goto_region(k)
  local e = self:entry()
  local r = e and e.regions[k]
  if not r then
    return
  end
  local cur = vim.api.nvim_get_current_win()
  local rw = self:result_win()
  if self.dv:_side_box_win(cur) then
    pcall(vim.api.nvim_win_set_cursor, cur, { e.layout.row_of[r.first] or 1, 0 })
    self:follow_side(cur)
  elseif rw then
    pcall(vim.api.nvim_win_set_cursor, rw, { r.first, 0 })
    self:follow_result()
  end
  self:_current()
  self:chrome()
end

--- The cursor to the first conflict of the file (in the result).
function State:first()
  local e = self:entry()
  local rw = self:result_win()
  if not (e and e.buf and rw) then
    return
  end
  local r = e.regions[1]
  pcall(vim.api.nvim_win_set_cursor, rw, { r and r.first or 1, 0 })
  self:follow_result()
  self:_current()
  self:chrome()
end

--- `<Tab>`: ours → base → theirs → result → files → ours.
function State:cycle()
  local g = self.dv.h.group
  local order = { "content", "base", "right", "result", "sidebar" }
  local cur = g:name_of(vim.api.nvim_get_current_win())
  local at = 0
  for i, n in ipairs(order) do
    if n == cur then
      at = i
    end
  end
  for step = 1, #order do
    local n = order[(at - 1 + step) % #order + 1]
    if g.members[n] then
      return g:focus(n)
    end
  end
end

--- `gV`: three columns, or stacked again.
function State:toggle_columns()
  local dv = self.dv
  self.columns = not self.columns
  dv.h:want_sidebar_shown(not self.columns)
  dv.h.group:relayout()
  dv:render()
end

--- `gb`: show or hide the base.
function State:toggle_base()
  local e = self:entry()
  if e and e.data and not e.data.base then
    return edit.refuse("No common ancestor: both sides added the file")
  end
  self.show_base = not self.show_base
  if e and e.buf then
    self:_parse(e)
  end
  self.dv:render()
end

-- ---------------------------------------------------------------- following

--- The other boxes follow side box window `win` (rows are shared).
---@param win integer
function State:follow_side(win)
  local dv = self.dv
  local e = self:entry()
  if dv._following or not (e and e.layout) then
    return
  end
  dv._following = true
  local lnum = vim.api.nvim_win_get_cursor(win)[1]
  local top = vim.fn.line("w0", win)
  for _, p in ipairs(dv:panes()) do
    if p.win ~= win and vim.api.nvim_win_is_valid(p.win) then
      pcall(vim.api.nvim_win_call, p.win, function()
        local v = vim.fn.winsaveview()
        v.lnum, v.topline = lnum, top
        vim.fn.winrestview(v)
      end)
    end
  end
  local rw = self:result_win()
  if rw then
    local function result_of(row)
      for r = row, #(e.layout.rows.ours or {}) do
        if e.layout.result_of[r] then
          return e.layout.result_of[r]
        end
      end
      return vim.api.nvim_buf_line_count(e.buf)
    end
    pcall(vim.api.nvim_win_call, rw, function()
      local v = vim.fn.winsaveview()
      v.lnum, v.topline = result_of(lnum), result_of(top)
      vim.fn.winrestview(v)
    end)
  end
  dv._following = false
  self:_current()
end

--- The side boxes follow the result box.
function State:follow_result()
  local dv = self.dv
  local e = self:entry()
  local rw = self:result_win()
  if dv._following or not (e and e.layout and rw) then
    return
  end
  dv._following = true
  local lnum = vim.api.nvim_win_get_cursor(rw)[1]
  local top = vim.fn.line("w0", rw)
  local row = e.layout.row_of[lnum] or lnum
  local top_row = (e.layout.row_of[top] or top) - (e.layout.above[top] or 0)
  for _, p in ipairs(dv:panes()) do
    if vim.api.nvim_win_is_valid(p.win) then
      pcall(vim.api.nvim_win_call, p.win, function()
        local v = vim.fn.winsaveview()
        v.lnum, v.topline = row, math.max(1, top_row)
        vim.fn.winrestview(v)
      end)
    end
  end
  dv._following = false
end

return M
