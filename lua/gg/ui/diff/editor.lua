--- The edit mode of the diff viewer (`gL`): the diff box shows the file's
--- own buffer instead of the drawn diff. It is edited like any buffer
--- (`:w`, undo, the LSP and the user's mappings work in it); the diff is
--- drawn around it as decorations (`gg.ui.diff.live`): the line numbers
--- and signs as inline virtual text, the diff's removed lines and the
--- source's annotations (a review's threads) as virtual lines, added lines
--- tinted. Lines changed in the buffer are pending: their own sign and
--- tint, the lines they replaced drawn above them, until they are
--- committed and the diff is reloaded.
---
--- Once on, every file shown is edited when it can be (the source's
--- `spec.edit` names the file on disk); one that cannot is drawn as
--- usual, the footer says why. The viewer's keys are added to the
--- buffer as few as possible, so editing stays as it is: `gL` back to the
--- diff, `]c` / `[c` threads, `]h` / `[h` changes, `<Tab>` the next box, and
--- the source's actions marked `live`. The user's own mappings of those
--- keys come back when the mode ends.
---
--- Like the rest of the viewer it knows nothing about git or GitLab.
local float = require("gg.ui.components.float")
local doc = require("gg.ui.lib.doc")
local edit = require("gg.ui.runtime.edit")
local live = require("gg.ui.diff.live")
local merge = require("gg.ui.diff.merge")
local model = require("gg.ui.diff.model")
local modified = require("gg.ui.components.modified")

local M = {}

--- Milliseconds of quiet after an edit before the decorations follow.
M.DEBOUNCE_MS = 120

M.WIN_OPTS = {
  wrap = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  foldenable = false,
  spell = false,
  list = false,
  cursorline = true,
}

---@class gg.ui.diff.EditTarget what a source gives for a file to edit
---@field path string the file's absolute path

---@class gg.ui.diff.EditEntry
---@field status "loading"|"ready"|"error"
---@field err string|nil
---@field path string|nil
---@field buf integer|nil
---@field layout gg.ui.diff.LiveLayout|nil
---@field file_index integer|nil the file it was laid out for

---@class gg.ui.diff.Editor
---@field dv gg.ui.DiffView
---@field on boolean the mode is on
---@field entries table<string, gg.ui.diff.EditEntry> by file path
---@field opened table<string, { path: string, buf: integer, text: string }> by file path: the file as it was when edit mode opened it
local function on_file(key, desc, run)
  return {
    key = key,
    desc = desc,
    run = function(dv)
      run(dv.ed)
    end,
  }
end

--- The keys of the file's buffer in edit mode (the view of these is the diff
--- viewer).
---@type gg.ui.Action[]
M.ACTIONS = {
  on_file("toggle_edit", "Back to the diff", function(ed)
    ed:leave()
  end),
  on_file("next_thread", "Next thread", function(ed)
    ed:jump("thread", 1)
  end),
  on_file("prev_thread", "Previous thread", function(ed)
    ed:jump("thread", -1)
  end),
  on_file("next_hunk", "Next change", function(ed)
    ed:jump("change", 1)
  end),
  on_file("prev_hunk", "Previous change", function(ed)
    ed:jump("change", -1)
  end),
  on_file("review_focus", "Next box", function(ed)
    ed.dv:next_box()
  end),
}

local Editor = {}
Editor.__index = Editor

--- The edit mode of viewer `dv` (off).
---@param dv gg.ui.DiffView
---@return gg.ui.diff.Editor
function M.new(dv)
  local id = tostring(dv):match("0x%x+") or tostring(vim.uv.hrtime())
  return setmetatable({
    dv = dv,
    on = false,
    entries = {},
    opened = {}, -- kept across reloads: what was edited is still to be committed
    attached = {}, -- buf -> { maps = { lhs = saved map|false } }
    ns = vim.api.nvim_create_namespace("gg.ui.diff.live"),
    augroup = vim.api.nvim_create_augroup("gg.ui.diff.live." .. id, { clear = true }),
  }, Editor)
end

--- Why `file` cannot be edited, nil when it can.
---@param file gg.ui.diff.File|nil
---@return string|nil
function Editor:why_not(file)
  local dv = self.dv
  if not dv.spec.edit then
    return "This diff cannot be edited"
  elseif not file then
    return "No file"
  elseif file.status == "D" then
    return "The file was deleted"
  elseif file.status == "U" then
    return "A file in conflict is resolved in the merge layout"
  elseif file.unavailable and file.loadable then
    return ("The diff is not shown (%s): load it first"):format(file.unavailable)
  elseif file.unavailable and file.unavailable ~= "no text changes" then
    return ("The diff is not shown: %s"):format(file.unavailable)
  end
  return nil
end

--- The entry of the file shown when the content box shows its buffer.
---@return gg.ui.diff.EditEntry|nil
function Editor:showing()
  local dv = self.dv
  local file = dv:file()
  local e = file and self.entries[file.path]
  local win = dv.h.content_float and dv.h.content_float.win
  if not (self.on and e and e.buf and win and vim.api.nvim_win_is_valid(win)) then
    return nil
  end
  return vim.api.nvim_win_get_buf(win) == e.buf and e or nil
end

--- The buffer of the content box when it is the file's own (edit mode).
---@return integer|nil
function Editor:buffer()
  local e = self:showing()
  return e and e.buf or nil
end

-- ---------------------------------------------------------------- on / off

--- `gL`: edit the file shown in the diff box, or back to the drawn diff.
function Editor:toggle()
  if self.dv.h:held() then
    return
  elseif self.on then
    return self:leave()
  end
  local dv = self.dv
  if dv.mode == "merge" then
    return edit.refuse("A file in conflict is edited in the merge layout")
  end
  local why = self:why_not(dv:file())
  if why then
    return edit.refuse(why)
  end
  -- the line under the cursor, to start there
  self.want = dv:head_line()
  if dv.split then
    dv:toggle_split()
  end
  self.on = true
  dv:render()
  local e = self:showing()
  if e then
    dv.h.group:focus("content")
  end
end

--- Back to the drawn diff, the cursor on the line it was on.
function Editor:leave()
  local dv = self.dv
  local e = self:showing()
  local at
  if e and e.layout then
    local lnum = vim.api.nvim_win_get_cursor(dv.h.content_float.win)[1]
    local l = e.layout.lines[lnum]
    at = l and l.head_line or nil
    if vim.bo[e.buf].modified then
      vim.notify(("gg.ui: %s has changes that are not saved"):format(dv:file().path), vim.log.levels.WARN)
    end
  end
  self.on = false
  self.want = nil
  for buf in pairs(self.attached) do
    self:_detach(buf)
  end
  dv:render()
  if at then
    dv:go(function(i)
      return i.kind == "line" and i.type ~= "delete" and i.new_line == at
    end)
  end
end

--- Forget every file (a reload): the buffers keep their text.
function Editor:reset()
  for buf in pairs(self.attached) do
    self:_detach(buf)
  end
  self.entries = {}
end

--- Everything off the buffers (the viewer closes); a word about the ones
--- not saved.
function Editor:teardown()
  local unsaved = {}
  for path, e in pairs(self.entries) do
    if e.buf and vim.api.nvim_buf_is_valid(e.buf) and vim.bo[e.buf].modified then
      table.insert(unsaved, path)
    end
  end
  self:reset()
  pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
  if #unsaved > 0 then
    table.sort(unsaved)
    vim.notify(("gg.ui: not saved: %s"):format(table.concat(unsaved, ", ")), vim.log.levels.WARN)
  end
end

-- the text of an opened file: its buffer's, else (closed since) the one on
-- disk; nil when it is gone
local function text_of(o)
  if vim.api.nvim_buf_is_loaded(o.buf) then
    return table.concat(vim.api.nvim_buf_get_lines(o.buf, 0, -1, false), "\n"), o.buf
  end
  local ok, lines = pcall(vim.fn.readfile, o.path)
  return ok and table.concat(lines, "\n") or nil, nil
end

--- The files changed since edit mode opened them, by file path, with their
--- buffer (false: closed since). One that was only looked at is not there,
--- whatever else was changed in it before; one edited before a reload is.
---@return table<string, integer|false>
function Editor:edited()
  local out = {}
  for path, o in pairs(self.opened) do
    local text, buf = text_of(o)
    if text and text ~= o.text then
      out[path] = buf or false
    end
  end
  return out
end

--- The files at `paths` were committed: they count as edited again once
--- they change from now on.
---@param paths string[]
function Editor:committed(paths)
  for _, path in ipairs(paths) do
    local o = self.opened[path]
    if o then
      o.text = text_of(o) or o.text
    end
  end
end

-- ---------------------------------------------------------------- loading

---@private
function Editor:_load(file)
  local dv = self.dv
  local e = { status = "loading" }
  self.entries[file.path] = e
  local sync = true
  local ok, why = dv.spec.edit(dv, file, function(res, err)
    if dv.h.closed or self.entries[file.path] ~= e then
      return
    end
    if err or not res then
      e.status, e.err = "error", err and (err.message or tostring(err)) or "The file cannot be opened"
      -- said once; the border keeps a short note
      if self.on and dv:file() and dv:file().path == file.path then
        edit.refuse(e.err)
      end
    else
      e.status, e.path = "ready", res.path
      e.buf = merge.open_buffer(res.path)
      local o = self.opened[file.path] or { path = res.path }
      o.buf = e.buf
      o.text = o.text or text_of(o) or ""
      self.opened[file.path] = o
    end
    if not sync then
      dv:render()
    end
  end)
  sync = false
  if ok == false then
    -- not now (still loading): asked again at the next draw
    self.entries[file.path] = nil
    return { status = "error", err = why or "The file cannot be edited" }
  end
  return e
end

-- ---------------------------------------------------------------- drawing

--- Show the file of the content box in edit mode when it can be; else the
--- drawn diff stays and the answer says why. Called by the viewer's
--- render (unified, not in the merge layout).
---@param file gg.ui.diff.File|nil
---@return boolean shown
---@return string|nil why not
function Editor:draw(file)
  if not self.on then
    self:show_doc()
    return false, nil
  end
  local why = self:why_not(file)
  if why then
    self:show_doc()
    return false, why
  end
  ---@cast file gg.ui.diff.File
  local dv = self.dv
  local e = self.entries[file.path] or self:_load(file)
  if e.status == "error" then
    self:show_doc()
    return false, e.err
  end
  local ready, wait = dv:_need_content(file, true)
  if e.status ~= "ready" or not ready then
    self:show_doc()
    return false, wait or "Opening the file…"
  end
  local fresh = self:_show_buf(e)
  self:_attach(e)
  self:decorate(e, file)
  if fresh then
    self:_place(e)
  end
  return true, nil
end

--- The content box shows the drawn diff.
function Editor:show_doc()
  local h = self.dv.h
  local win = h.content_float and h.content_float.win
  if win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) ~= h:buf(self.dv.TAB) then
    h:show_tab(self.dv.TAB)
  end
end

-- the content box shows the file's buffer; true when it did not before
---@private
function Editor:_show_buf(e)
  local win = self.dv.h.content_float.win
  if vim.api.nvim_win_get_buf(win) == e.buf then
    return false
  end
  float.show(win, e.buf, M.WIN_OPTS)
  return true
end

-- the cursor where edit mode was asked from, else on the first change
---@private
function Editor:_place(e)
  local win = self.dv.h.content_float.win
  local lay = e.layout
  local target
  if self.want and lay then
    for b, l in ipairs(lay.lines) do
      if l.head_line and l.head_line >= self.want then
        target = b
        break
      end
    end
  end
  self.want = nil
  target = target or (lay and lay.changes[1]) or 1
  pcall(vim.api.nvim_win_set_cursor, win, { math.max(1, math.min(target, vim.api.nvim_buf_line_count(e.buf))), 0 })
  vim.api.nvim_win_call(win, function()
    vim.cmd("normal! zz")
  end)
end

--- Lay the diff out over the buffer again and draw it.
---@param e gg.ui.diff.EditEntry
---@param file gg.ui.diff.File
function Editor:decorate(e, file)
  local dv = self.dv
  local buf = e.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local c = dv.content[file.path]
  local head = c and c.lines or {}
  local rows = model.rows(file, { content = head, expanded = true })
  local ann = dv.spec.annotations
  local placed = ann and ann.place(dv, file, rows) or nil
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if #lines == 1 and lines[1] == "" and vim.api.nvim_buf_line_count(buf) == 1 and #head == 0 then
    lines = {}
  end
  local lay = live.layout({ head = head, lines = lines, rows = rows, placed = placed })
  e.layout, e.file_index = lay, file.index
  local width = dv:width()
  local ts = vim.bo[buf].tabstop
  vim.api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
  local function mark(row, opts)
    opts.strict = false
    pcall(vim.api.nvim_buf_set_extmark, buf, self.ns, row, 0, opts)
  end
  -- the annotations are cards beside the file when there is room for them:
  -- then a mark on their line; else they are drawn between the lines
  local beside = dv:cards_shown()
  local function virt(items)
    local out = {}
    for _, it in ipairs(items) do
      if it.kind == "annotation" and beside then
        -- (in the box)
      elseif it.kind == "annotation" then
        local d = doc.new()
        ann.draw(d, it.item, width)
        vim.list_extend(out, live.virt_lines(d, width))
      else
        table.insert(out, live.removed(it, lay.w, width, ts))
      end
    end
    return out
  end
  local count = vim.api.nvim_buf_line_count(buf)
  local first = 0 -- virtual lines above the first line
  for b, l in ipairs(lay.lines) do
    if b <= count then
      mark(b - 1, { virt_text = live.gutter(l, b, lay.w), virt_text_pos = "inline", right_gravity = false, priority = 200 })
      local tint = live.tint(l)
      if tint then
        mark(b - 1, { end_row = b, end_col = 0, hl_group = tint, hl_eol = true, priority = 10 })
      end
    end
    local v = lay.above[b] and virt(lay.above[b]) or {}
    if #v > 0 then
      mark(b - 1, { virt_lines = v, virt_lines_above = true })
      if b == 1 then
        first = #v
      end
    end
  end
  local tail = virt(lay.tail)
  if #tail > 0 then
    mark(math.max(0, count - 1), { virt_lines = tail })
  end
  for _, a in ipairs(beside and lay.annotations or {}) do
    mark(math.min(a.lnum, count) - 1, { virt_text = ann.mark(a.item), virt_text_pos = "right_align", hl_mode = "combine" })
  end
  -- Neovim shows lines above the first one only when scrolled to them
  local win = dv.h.content_float and dv.h.content_float.win
  if first > 0 and win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
    vim.api.nvim_win_call(win, function()
      if vim.fn.line("w0") == 1 then
        vim.fn.winrestview({ topline = 1, topfill = first })
      end
    end)
  end
end

-- the decorations follow an edit (after a moment of quiet)
---@private
function Editor:_changed(e)
  local dv = self.dv
  dv.h.scope:after("edit:edited", M.DEBOUNCE_MS, function()
    local file = dv:file()
    if file and self:showing() == e then
      self:decorate(e, file)
      dv:list_cards()
      self:chrome(file)
      dv:_active_changed()
    end
  end)
end

-- ---------------------------------------------------------------- keys

---@private
function Editor:_attach(e)
  local buf = e.buf
  if self.attached[buf] then
    return
  end
  self.attached[buf] = { maps = {} }
  local dv = self.dv
  merge.map_file(self, buf, M.ACTIONS, "live")
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = self.augroup,
    buffer = buf,
    callback = function()
      local cur = self:showing()
      if cur and cur.buf == buf then
        self:_changed(cur)
      end
    end,
  })
  local function chrome()
    local file = dv:file()
    if not dv.h.closed and file and self:buffer() == buf then
      self:chrome(file)
    end
  end
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = self.augroup,
    buffer = buf,
    callback = function()
      if self:buffer() == buf then
        dv:_active_changed()
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", { group = self.augroup, buffer = buf, callback = chrome })
  self.attached[buf].modified_au = modified.watch(self.augroup, buf, chrome)
end

-- take the mode's keys and decorations off a buffer
---@private
function Editor:_detach(buf)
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
  pcall(vim.api.nvim_buf_clear_namespace, buf, self.ns, 0, -1)
  pcall(vim.api.nvim_clear_autocmds, { group = self.augroup, buffer = buf })
end

--- The annotations of the file shown, with the buffer lines they are on, in
--- order.
---@return { lnum: integer, item: any }[]
function Editor:annotations()
  local e = self:showing()
  local out = vim.list_extend({}, e and e.layout and e.layout.annotations or {})
  for i, a in ipairs(out) do
    out[i] = { lnum = a.lnum, item = a.item, order = i }
  end
  table.sort(out, function(a, b)
    if a.lnum ~= b.lnum then
      return a.lnum < b.lnum
    end
    return a.order < b.order
  end)
  return out
end

--- `]c` / `[c`, `]h` / `[h` in the buffer: the next thread or change.
---@param what "thread"|"change"
---@param dir integer 1 or -1
function Editor:jump(what, dir)
  local e = self:showing()
  if not (e and e.layout) then
    return
  end
  local list = {}
  if what == "change" then
    list = e.layout.changes
  else
    local seen = {}
    for _, a in ipairs(e.layout.annotations) do
      if not seen[a.lnum] then
        seen[a.lnum] = true
        table.insert(list, a.lnum)
      end
    end
    table.sort(list)
  end
  local win = self.dv.h.content_float.win
  local lnum = vim.api.nvim_win_get_cursor(win)[1]
  local to = live.step(list, lnum, dir)
  if not to then
    return edit.refuse(what == "thread" and "No threads in this file" or "No changes in this file")
  end
  pcall(vim.api.nvim_win_set_cursor, win, { to, 0 })
  self.dv:_active_changed()
end

--- The hints of the edit mode, by name.
---@return table<string, gg.ui.Hint>
function Editor:own_hints()
  local dv = self.dv
  return {
    leave = dv:hint("toggle_edit", "Diff"),
    next_thread = dv:hint("next_thread", "Next thread"),
    next_change = dv:hint("next_hunk", "Next change"),
    save = { key = ":w", desc = "Save" },
  }
end

--- The content box's border in edit mode: the file, its counts, the
--- pending changes, the hints.
---@param file gg.ui.diff.File
function Editor:chrome(file)
  local dv = self.dv
  local h = dv.h
  local e = self:showing()
  if not e then
    return
  end
  local own = self:own_hints()
  local hints = dv.listed({ own.leave })
  for _, a in ipairs(dv.spec.actions or {}) do
    local label = a.live and a.hint
    if type(label) == "function" then
      label = label(dv)
    end
    if label then
      table.insert(hints, dv:hint(a.key --[[@as string]], label --[[@as string]]))
    end
  end
  vim.list_extend(hints, dv.listed({ #dv.links > 0 and own.next_thread or nil, own.next_change }))
  if vim.bo[e.buf].modified then
    table.insert(hints, own.save)
  end
  local t = { { " " .. file.path .. " ", "GitlabDetailTabActive" }, { "✎ editing ", "GitlabDiffPending" } }
  if vim.bo[e.buf].modified then
    table.insert(t, { "[+] ", "GitlabDetailMuted" })
  end
  h:set_title(t)
  local right = { { " ", "GitlabDetailMuted" } }
  if file.additions ~= nil then
    table.insert(right, { "+" .. file.additions, "GitlabDiffAdd" })
    table.insert(right, { " −" .. file.deletions, "GitlabDiffDelete" })
  end
  table.insert(right, { (" · %s · %d/%d "):format(file.status, file.index, #dv.list), "GitlabDetailMuted" })
  local pending = e.layout and e.layout.pending or 0
  local fr = pending > 0 and { { (" %d pending "):format(pending), "GitlabDiffPending" } } or nil
  h:set_right(right, fr)
  h:set_hints(dv.TAB, hints)
end

return M
