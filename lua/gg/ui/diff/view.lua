--- The diff viewer: the changed files on the left, the diff of one file on
--- the right, side by side on demand. It knows nothing about GitLab or git:
--- everything it shows comes from a `gg.ui.diff.Spec` (see `gg.ui.diff`),
--- which also adds its own keys, panes and annotations (a review's threads).
---
--- Annotations are cards in a box right of the diff, each level with its line
--- and tied to it by a line; the diff gets empty rows where two would
--- overlap (`gg.ui.diff.render`). Both boxes scroll together, and keys on an
--- annotation work from its line as from its card (`View:active`). Without
--- room for the box, and side by side, the lines carry a mark instead and the
--- card of the line under the cursor is laid over the code.
---
--- Keys in the diff: `gf` / `[f` files, `]h` / `[h` hunks, `]c` / `[c`
--- annotations (on into the next file), `za` / `zA` expand unchanged lines (the file's content is
--- loaded once), `gx` viewed, `gV` side by side (the side panes hidden;
--- `<Tab>` switches between the two boxes). In the files pane `<CR>` opens a
--- file and `za` opens or closes a directory.
---
--- A conflicted file (status "U") of a source with `spec.merge` is shown in
--- the merge layout instead (`gg.ui.diff.merge`): its two sides on top, the
--- file's own buffer below; `]h` / `[h` move between its conflicts, `co` /
--- `ct` / `cb` take a side, `gV` puts the boxes in columns.
---
--- With `spec.edit`, `gL` edits the file in the diff box (`gg.ui.diff.editor`):
--- the box shows the file's own buffer with the diff drawn around it.
local actions = require("gg.ui.runtime.actions")
local confirm = require("gg.ui.components.confirm")
local doc = require("gg.ui.lib.doc")
local edit = require("gg.ui.runtime.edit")
local editor = require("gg.ui.diff.editor")
local editing = require("gg.ui.runtime.editing")
local files_pane = require("gg.ui.diff.files")
local float = require("gg.ui.components.float")
local gdiff = require("gg.diff")
local highlights = require("gg.ui.highlights")
local hint = require("gg.ui.lib.hint")
local host = require("gg.ui.runtime.host")
local keys_of = require("gg.ui.runtime.keys")
local layout = require("gg.ui.components.layout")
local merge = require("gg.ui.diff.merge")
local model = require("gg.ui.diff.model")
local keymap = require("gg.ui.lib.keymap")
local render = require("gg.ui.diff.render")
local syntax = require("gg.ui.diff.syntax")
local viewed = require("gg.ui.diff.viewed")

local M = {}

M.TAB = "main"
M.CONTEXT_LINES = 3
--- The box of cards, and the least the diff keeps beside it (borders included).
M.CARDS_WIDTH = 50
M.CODE_MIN = 80
--- The longest reason the border shows when a file is not edited in edit mode.
M.NOTE_MAX = 40

M.PANE_WIN_OPTS = {
  wrap = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  spell = false,
  list = false,
  cursorline = true,
}

---@class gg.ui.diff.Action : gg.ui.Action a key of the source's own; its view is the diff viewer
---@field merge? boolean also a key of the merge layout's result buffer
---@field live? boolean also a key of the file's buffer in edit mode

---@class gg.ui.diff.Shown : gg.ui.diff.Link an annotation and where it is drawn
---@field box "content"|"right" the box of the diff its line is in

---@class gg.ui.diff.Pane a box of the source's own below the files pane
---@field name string the group member
---@field render fun(dv: gg.ui.DiffView, width: integer): gg.ui.Doc, table|string|nil, table|string|nil the doc, title and footer
---@field actions? gg.ui.diff.Action[] its keys
---@field keep? fun(dv: gg.ui.DiffView): boolean it stays when the files pane is hidden because the diff has one file (default: it goes too)

---@class gg.ui.diff.Annotations what a source puts on the lines (a review's threads); every item has an `id`
---@field place fun(dv: gg.ui.DiffView, file: gg.ui.diff.File, rows: gg.ui.diff.Row[]): gg.ui.diff.Placed
---@field draw fun(d: gg.ui.Doc, item: any, width: integer) between the lines (edit mode without room for the box)
---@field card fun(d: gg.ui.Doc, item: any, width: integer, laid?: boolean) in the box beside the diff, or (`laid`) in one of its own over the code; its rows carry `thread` (the id) and `note`
---@field mark fun(item: any): gg.ui.Chunk[] on its line, when there is no box
---@field hl fun(item: any): string the colour of its line to the card
---@field label fun(item: any): string the row of one above the diff
---@field chrome fun(dv: gg.ui.DiffView): table, table|nil the box's title, and its right one
---@field hints fun(dv: gg.ui.DiffView): gg.ui.Hint[] the box's keys that apply now
---@field card_title fun(item: any): table, table|nil the title of the card laid over the code
---@field side? fun(item: any): "left"|"right"
---@field fold? fun(dv: gg.ui.DiffView, item: any, info: table|nil) `za` on it; `info`: the row of the card, when the cursor is in it
---@field next_file? fun(dv: gg.ui.DiffView, dir: integer): integer|nil the next file that has some

---@class gg.ui.diff.Spec
---@field name string screen name (filetype `gg_ui_detail_<name>`)
---@field path? string the file to open on
---@field load fun(dv: gg.ui.DiffView) (re)load; answer with `dv:set_files()` or `dv:fail()`
---@field content? fun(dv: gg.ui.DiffView, file: gg.ui.diff.File, done: fun(lines: string[]|nil, err: table|nil)): boolean|nil, string|nil the new side, to expand gaps; `false, why` refuses
---@field sides? fun(dv: gg.ui.DiffView, file: gg.ui.diff.File, done: fun(old: string[]|nil, new: string[]|nil, err: table|nil)): boolean|nil, string|nil both sides of a file without a diff
---@field annotations? gg.ui.diff.Annotations
---@field header? fun(dv: gg.ui.DiffView) draw the header (`dv.h:set_header`)
---@field hints? fun(dv: gg.ui.DiffView, file: gg.ui.diff.File, own: table<string, table>): table[] the diff box's footer; `own` holds the viewer's hints by name
---@field footer_right? fun(dv: gg.ui.DiffView, file: gg.ui.diff.File): table|nil
---@field badges? fun(dv: gg.ui.DiffView): table<string, table[]> files pane chunks by path
---@field files_hints? fun(dv: gg.ui.DiffView, own: table<string, table>): table[]
---@field actions? gg.ui.diff.Action[] keys in the diff boxes (after the viewer's: they win)
---@field files_actions? gg.ui.diff.Action[] keys in the files pane
---@field pane? gg.ui.diff.Pane
---@field merge? fun(dv: gg.ui.DiffView, file: gg.ui.diff.File, done: fun(m: gg.ui.diff.Merge|nil, err: table|nil)) the versions of a conflicted file (status "U"): it is shown in the merge layout
---@field edit? fun(dv: gg.ui.DiffView, file: gg.ui.diff.File, done: fun(target: gg.ui.diff.EditTarget|nil, err: table|nil)): boolean|nil, string|nil the file on disk to edit in the diff box (`gL`); `false, why` refuses
---@field before_render? fun(dv: gg.ui.DiffView)
---@field after_render? fun(dv: gg.ui.DiffView)
---@field teardown? fun(dv: gg.ui.DiffView)
---@field viewed? boolean false: no viewed marks (default true)
---@field empty? string what an empty diff says
---@field files_title? string default "Files"

---@class gg.ui.DiffView
---@field ctx gg.ui.DetailCtx
---@field spec gg.ui.diff.Spec
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field list gg.ui.diff.File[]
---@field idx integer the file shown
---@field status "loading"|"ready"|"error"
---@field viewed table<string, boolean>
---@field viewed_key string|nil
---@field mode "merge"|nil the layout of the file shown: nil, the diff (unified or side by side)
---@field mg gg.ui.diff.MergeState
---@field ed gg.ui.diff.Editor the edit mode
---@field loaded boolean|nil the source's files arrived once
---@field show_files boolean|nil the files pane was asked for though there is one file
---@field files_hidden boolean|nil no files pane: the diff has one file (or none)
---@field cards_on boolean|nil the box of cards is beside the diff
---@field edit_note string|nil edit mode is on, but not for this file: why
---@field in_files boolean|nil the files pane was asked for where it takes the cards' room
---@field links gg.ui.diff.Shown[] the annotations of the file shown, in order
---@field picked any the id of the annotation chosen among several on one line
local View = {}
View.__index = View
M.View = View
View.TAB = M.TAB
View.PANE_WIN_OPTS = M.PANE_WIN_OPTS

local function fk(k)
  return keymap.first(k)
end
M.first_key = fk

--- The hints that are there of a list with holes (keys switched off).
---@param hints table
---@return gg.ui.Hint[]
function M.listed(hints)
  local out = {}
  for i = 1, table.maxn(hints) do
    if hints[i] then
      table.insert(out, hints[i])
    end
  end
  return out
end

View.listed = M.listed

--- Open a diff viewer on the screen stack of `ctx`.
---@param ctx gg.ui.DetailCtx
---@param spec gg.ui.diff.Spec
---@return gg.ui.DiffView
function M.open(ctx, spec)
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    spec = spec,
    want_path = spec.path,
    status = "loading",
    list = {},
    idx = 1,
    viewed = {},
    collapsed = {}, -- directory path -> closed in the files pane
    expanded = {}, -- path -> gap index -> true
    content = {}, -- path -> { status, lines }
    whole = {}, -- path -> { status, lines }: loaded for the syntax colours
    links = {},
    syn_ns = vim.api.nvim_create_namespace("gg.ui.diff.syntax"),
    link_ns = vim.api.nvim_create_namespace("gg.ui.diff.links"),
    active_ns = vim.api.nvim_create_namespace("gg.ui.diff.active"),
  }, View)
  self.mg = merge.new(self)
  self.ed = editor.new(self)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = spec.name,
    sidebar = true,
    sidebar_left = true,
    sidebar_focus = true,
    gap = 0,
    -- the side pane is the files, and the source's box below them
    rects = function(r)
      if r.sidebar and spec.pane then
        if self.files_hidden then
          r.sidebar, r[spec.pane.name] = nil, r.sidebar
        else
          r.sidebar, r[spec.pane.name] = layout.split(r.sidebar)
        end
      end
      -- the merge layout: ours, theirs (and the base) on top, the result below
      if self.mode == "merge" then
        return self.mg:rects(r)
      end
      -- side by side: the old file in the content box, the new one beside it
      if self.split and r.content then
        r.content, r.right = M.halves(r.content)
      elseif self.cards_on and r.content then
        r.content, r.cards = M.beside(r.content)
      end
      return r
    end,
    on_sidebar = function(f, h)
      self.h = h
      self:_side_maps(f.buf)
    end,
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
  })
  -- (its buffer is there from the start: the keys are mapped in it)
  if spec.annotations then
    self.h:buf("cards")
    self.h:buf("card")
  end
  self.screen = self.h.screen
  self.screen.teardown = function()
    self.mg:teardown()
    self.ed:teardown()
    if spec.teardown then
      spec.teardown(self)
    end
  end
  self:_maps()
  self:load()
  return self
end

--- A box's rect split into two boxes side by side (borders included).
---@param rect gg.ui.Rect
---@return gg.ui.Rect left
---@return gg.ui.Rect right
function M.halves(rect)
  local border = 2
  local lw = math.max(1, math.floor((rect.width - border) / 2))
  return { row = rect.row, col = rect.col, width = lw, height = rect.height },
    { row = rect.row, col = rect.col + lw + border, width = math.max(1, rect.width - lw - border), height = rect.height }
end

--- A box's rect with the box of cards cut off on its right.
---@param rect gg.ui.Rect
---@return gg.ui.Rect diff
---@return gg.ui.Rect cards
function M.beside(rect)
  local border = 2
  local width = math.max(1, rect.width - M.CARDS_WIDTH)
  return { row = rect.row, col = rect.col, width = width, height = rect.height },
    { row = rect.row, col = rect.col + width + border, width = M.CARDS_WIDTH - border, height = rect.height }
end

--- The file shown.
---@return gg.ui.diff.File|nil
function View:file()
  return self.list[self.idx]
end

-- ---------------------------------------------------------------- keys

local function act(key, desc, run, when)
  return { key = key, desc = desc, run = run, when = when }
end

-- a key that does one thing on a diff and another in the merge layout
local function either(on_merge, on_diff)
  return function(dv)
    if dv.mode == "merge" then
      return on_merge(dv.mg)
    end
    on_diff(dv)
  end
end

local function on_diff(dv)
  return dv.mode ~= "merge"
end

local function on_merge(dv)
  return dv.mode == "merge"
end

local function has_viewed(dv)
  return dv.spec.viewed ~= false
end

--- The keys of the diff's boxes.
---@type gg.ui.Action[]
M.ACTIONS = {
  act("next_file", "Next file", function(dv)
    dv:step_file(1)
  end),
  act("prev_file", "Previous file", function(dv)
    dv:step_file(-1)
  end),
  act("next_hunk", "Next hunk", either(function(mg)
    mg:jump(1)
  end, function(dv)
    dv:jump("hunk", 1)
  end)),
  act("prev_hunk", "Previous hunk", either(function(mg)
    mg:jump(-1)
  end, function(dv)
    dv:jump("hunk", -1)
  end)),
  act("next_thread", "Next thread", function(dv)
    dv:jump("thread", 1)
  end),
  act("prev_thread", "Previous thread", function(dv)
    dv:jump("thread", -1)
  end),
  act("review_focus", "Next box", either(function(mg)
    mg:cycle()
  end, function(dv)
    dv:next_box()
  end)),
  act("pick_file", "Pick a file", function(dv)
    dv:pick_file()
  end),
  act("open_item", "Expand", either(function(mg)
    mg:take_box_side()
  end, function(dv)
    if dv:in_cards() then
      return dv:to_line()
    end
    dv:toggle_fold()
  end)),
  act("toggle_fold", "Expand / fold", function(dv)
    dv:toggle_fold()
  end, on_diff),
  act("toggle_all_folds", "Expand the whole file", function(dv)
    dv:toggle_all()
  end, on_diff),
  act("toggle_viewed", "Viewed", function(dv)
    dv:toggle_viewed()
  end, has_viewed),
  act("toggle_split", "Side by side / unified", either(function(mg)
    mg:toggle_columns()
  end, function(dv)
    dv:toggle_split()
  end)),
}

--- The key of a source whose files can be edited in the diff.
---@type gg.ui.Action[]
M.EDIT_ACTIONS = {
  act("toggle_edit", "Edit the file", function(dv)
    dv.ed:toggle()
  end),
}

--- The keys of the files pane.
---@type gg.ui.Action[]
M.FILES_ACTIONS = {
  act("open_item", "Open the file", function(dv)
    dv:_side_open(true)
  end),
  act("toggle_fold", "Open / close the directory", function(dv)
    dv:_side_open(false)
  end),
  act("review_focus", "Next box", function(dv)
    local pane = dv.spec.pane
    dv.h.group:focus(pane and dv.h.group.members[pane.name] and pane.name or "content")
  end),
  act("toggle_viewed", "Viewed", function(dv)
    if dv:_side_open(false) then
      dv:toggle_viewed()
    end
  end, has_viewed),
  act("pick_file", "Pick a file", function(dv)
    dv:pick_file()
  end),
  act("next_file", "Next file", function(dv)
    dv:step_file(1)
  end),
  act("prev_file", "Previous file", function(dv)
    dv:step_file(-1)
  end),
  act("toggle_split", "Side by side", either(function(mg)
    mg:toggle_columns()
  end, function(dv)
    dv:toggle_split()
  end)),
}

--- The keys of the source's own box.
---@type gg.ui.Action[]
M.PANE_ACTIONS = {
  act("review_focus", "Diff", function(dv)
    dv.h.group:focus("content")
  end),
}

--- The keys of a box beside the diff ("files", or the source's "pane"), in
--- the order they are mapped.
---@param box "files"|"pane"
---@return gg.ui.KeyContext
function View:_box_keys(box)
  local own = box == "files" and (self.spec.files_actions or {}) or (self.spec.pane and self.spec.pane.actions or {})
  local ctx = self.h:key_context()
  local sets = {
    { list = host.SHARED, view = self.h },
    { list = box == "files" and M.FILES_ACTIONS or M.PANE_ACTIONS, view = self },
    { list = own, view = self },
  }
  ctx.tab = nil
  ctx.sets = function()
    return sets
  end
  return ctx
end

-- map the keys of a box beside the diff in its buffer
---@private
function View:_bind_box(buf, box)
  local ctx = self:_box_keys(box)
  for _, set in ipairs(ctx.sets()) do
    keys_of.bind(ctx, buf, set.list, set.view)
  end
end

--- The hint of one of the viewer's or the source's keys, by its option.
---@param key string
---@param desc string
---@return gg.ui.Hint|nil nil: the key is switched off
function View:hint(key, desc)
  local all = {}
  for _, list in ipairs({ self.spec.actions or {}, self.spec.files_actions or {}, M.ACTIONS, M.EDIT_ACTIONS, merge.ACTIONS, editor.ACTIONS }) do
    vim.list_extend(all, list)
  end
  return actions.pick(all, self.h.keys, { { key, desc, full = true } })[1]
end

---@private
function View:_maps()
  local h = self.h
  h:actions(M.ACTIONS, self, { footer = false })
  if self.spec.edit then
    h:actions(M.EDIT_ACTIONS, self, { footer = false })
  end
  -- the merge layout's keys (nothing on a diff)
  if self.spec.merge then
    h:actions(merge.box_actions(on_merge), self, { footer = false })
  end
  -- the source's keys come last: they win over the viewer's
  h:actions(self.spec.actions or {}, self, { footer = false })
  self:_box_setup(M.TAB, function()
    return h.content_float.win
  end, "content")
  if self.spec.annotations then
    self:_box_setup("cards", function()
      return h.group.members.cards and h.group.members.cards.win
    end, "cards")
  end
  -- side by side: the boxes scroll together; the focused one has the hints
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = h.augroup,
    callback = function(ev)
      local win = tonumber(ev.match)
      if self.mode == "merge" and win == self.mg:result_win() then
        return self.mg:follow_result()
      end
      for _, p in ipairs(self:boxes()) do
        if p.win == win then
          self:_follow(p)
          self:_lay_card()
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = h.augroup,
    callback = function()
      if h.closed then
        return
      end
      if self.mode == "merge" then
        self.mg:_current()
        return self.mg:chrome()
      end
      local cur = vim.api.nvim_get_current_win()
      if self.in_files and not self._to_files and cur == h.content_float.win then
        -- back from the files: their room is the cards' again
        self.in_files = false
        h.scope:invalidate()
      end
      if not (self.split or self:cards_shown()) then
        return
      end
      for _, p in ipairs(self:boxes()) do
        if p.win == cur then
          self.last_pane = p.name
          if self.ed:buffer() then
            self:_cards_chrome()
          else
            self:_chrome(self.status == "ready" and self:file() or nil, self.edit_note)
          end
          self:_active_changed()
        end
      end
    end,
  })
end

-- the keys of the files pane (its buffer is new after every resize)
---@private
function View:_side_maps(buf)
  self:_bind_box(buf, "files")
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = buf,
    callback = function()
      -- moving through the files shows them
      local info = self:side_info()
      if info and info.kind == "file" and info.index ~= self.idx and not self.h.editing then
        self:show(info.index, { keep_side = true })
      end
    end,
  })
end

--- The row under the files pane's cursor.
---@return table|nil
function View:side_info()
  local f = self.h.sidebar_float
  if not (f and vim.api.nvim_win_is_valid(f.win)) then
    return nil
  end
  local d = self.h.docs[f.buf]
  return d and d.rows[vim.api.nvim_win_get_cursor(f.win)[1]] or nil
end

--- Show the file under the cursor of the files pane (a directory opens or
--- closes); true when there is one. `focus` moves to the diff.
---@param focus? boolean
---@return boolean
function View:side_open(focus)
  return self:_side_open(focus)
end

---@private
function View:_side_open(focus)
  local info = self:side_info()
  if info and info.kind == "dir" then
    self.collapsed[info.path] = not self.collapsed[info.path] or nil
    self:_side()
    return false
  end
  if not (info and info.kind == "file") then
    return false
  end
  if info.index ~= self.idx then
    self:show(info.index, { keep_side = true })
  end
  if focus then
    self.h.group:focus("content")
  end
  return true
end

-- ---------------------------------------------------------------- loading

--- Cancel every task the viewer runs.
function View:cancel()
  self.h.scope:cancel()
end

--- Run task `t` under `name` (a newer one of the same name replaces it);
--- `done(result, err)` is called while the viewer is open.
---@param name string
---@param t gg.Task
---@param done fun(result: any, err: table|nil)
function View:run(name, t, done)
  self.h.scope:run(name, t, done)
end

--- (Re)load through the source.
function View:load()
  self:cancel()
  self.mg:reset()
  self.ed:reset()
  self.status = "loading"
  self.reload_path = self:file() and self:file().path or self.want_path
  self.spec.load(self)
  self:render()
end

--- The source's files arrived: show them (the file shown before stays).
---@param specs gg.ui.diff.FileSpec[]
---@param opts? { truncated?: boolean }
function View:set_files(specs, opts)
  local keep = self.reload_path or self.want_path
  self.status, self.err = "ready", nil
  self.loaded = true
  self.list = files_pane.sorted(model.files(specs))
  self.picked = nil
  self.truncated = opts and opts.truncated == true
  self.content, self.expanded = {}, {}
  self.whole, self.coloured = {}, nil
  self.idx = 1
  for _, f in ipairs(self.list) do
    if f.path == keep or f.old_path == keep then
      self.idx = f.index
    end
  end
  self:render()
  self:first_change()
  self:sync_side()
end

--- The source failed to load.
---@param message string
function View:fail(message)
  self.status, self.err = "error", message
  self:render()
end

--- Use the viewed marks stored under `key` (nil: none are kept).
---@param key string|nil
function View:set_viewed_key(key)
  self.viewed_key = key
  self.viewed = key and viewed.load(key) or {}
end

--- How many files are marked viewed.
---@return integer
function View:viewed_count()
  local n = 0
  for _, f in ipairs(self.list) do
    if self.viewed[f.path] then
      n = n + 1
    end
  end
  return n
end

-- the file's content after the change, for expanded gaps: true when it is
-- there, false while it loads (or cannot: then why, told unless `quiet`)
---@private
function View:_need_content(file, quiet)
  local c = self.content[file.path]
  if c then
    return c.status == "ready", c.status == "loading" and "Loading the file…" or nil
  end
  if not self.spec.content then
    return false, "The file's content cannot be loaded"
  end
  local w = self.whole[file.path]
  if w and w.lines then
    self.content[file.path] = { status = "ready", lines = w.lines }
    return true
  end
  self.content[file.path] = { status = "loading" }
  local ok, why = self.spec.content(self, file, function(lines, err)
    if self.h.closed then
      return
    end
    if err or not lines then
      self.content[file.path] = nil
      self.expanded[file.path] = nil
      vim.notify("gg.ui: cannot load the file: " .. (err and (err.message or tostring(err)) or "no content"), vim.log.levels.ERROR)
    else
      self.content[file.path] = { status = "ready", lines = lines }
    end
    self:render()
  end)
  if ok == false then
    self.content[file.path] = nil
    if not quiet then
      edit.refuse(why or "The file cannot be loaded")
    end
    return false, why or "The file cannot be loaded"
  end
  return false, "Loading the file…"
end

-- a file without a diff (too large, collapsed): both sides from the
-- source, diffed here
---@private
function View:_load_diff(file)
  if not self.spec.sides or self.content[file.path] then
    return
  end
  self.content[file.path] = { status = "loading" }
  local ok, why = self.spec.sides(self, file, function(old, new, err)
    if self.h.closed then
      return
    end
    self.content[file.path] = nil
    if err then
      vim.notify("gg.ui: cannot load the file: " .. (err.message or tostring(err)), vim.log.levels.ERROR)
      return self:render()
    end
    old, new = old or {}, new or {}
    local a, b = table.concat(old, "\n") .. "\n", table.concat(new, "\n") .. "\n"
    local text = vim.diff(#old > 0 and a or "", #new > 0 and b or "", { result_type = "unified", ctxlen = M.CONTEXT_LINES })
    ---@cast text string
    self.list[file.index] = model.with_hunks(file, gdiff.parse(text))
    if #new > 0 then
      self.content[file.path] = { status = "ready", lines = new }
    end
    self:render()
    self:first_change()
  end)
  if ok == false then
    self.content[file.path] = nil
    return edit.refuse(why or "The file cannot be loaded")
  end
  self:render()
end

-- ---------------------------------------------------------------- drawing

-- the viewer's own hints, by name
---@private
function View:_own_hints(file)
  return {
    viewed = self.spec.viewed ~= false and self:hint("toggle_viewed", self.viewed[file.path] and "Not viewed" or "Viewed") or nil,
    edit = self.spec.edit and self:hint("toggle_edit", "Edit") or nil,
    next_file = self:hint("next_file", "Next file"),
    split = self:hint("toggle_split", self.split and "Unified" or "Side by side"),
  }
end

-- the files pane is there when there are files to choose from, or it was
-- asked for; without it the source's box goes too, or (`keep`) takes its
-- room. Neither is there when the layout needs the room.
---@private
function View:_sync_files()
  local wide = self.split
  if self.mode == "merge" then
    wide = self.mg.columns
  end
  self.files_hidden = self.loaded == true and #self.list < 2 and not self.show_files
  local pane = self.spec.pane
  local keep = pane ~= nil and pane.keep ~= nil and pane.keep(self)
  -- the cards come first where there is no room for both
  local squeezed = self.cards_on and not self:_room(true)
  self.h:want_sidebar_shown(not wide and not squeezed and (keep or not self.files_hidden))
  self.h:sync_sidebar()
end

-- is there room for the box of cards (and `files`: for the files pane too)?
---@private
---@param files boolean
---@return boolean
function View:_room(files)
  local side = files and not self.files_hidden and layout.SIDEBAR_WIDTH or 0
  return self.h:area().columns - side - M.CARDS_WIDTH >= M.CODE_MIN
end

-- whether the box of cards is there: the file has something to show in it,
-- and there is room for it
---@private
---@param placed gg.ui.diff.Placed|nil
function View:_sync_cards(placed)
  local some = placed ~= nil and (#placed.top > 0 or next(placed.at) ~= nil)
  self.cards_on = some and not self.split and self.mode ~= "merge" and self:_room(self.in_files == true)
end

-- the box of cards exists while it is on
---@private
function View:_sync_cards_box()
  local g = self.h.group
  if self.cards_on and not g.members.cards then
    g:add({
      name = "cards",
      focusable = true,
      buf = self.h:buf("cards"),
      title = " ",
      win_opts = M.PANE_WIN_OPTS,
      winhighlight = "CursorLine:GitlabCursorLine",
    })
    g:relayout()
  elseif not self.cards_on and g.members.cards then
    if vim.api.nvim_get_current_win() == g.members.cards.win then
      g:focus("content")
    end
    g:remove("cards")
    if self.last_pane == "cards" then
      self.last_pane = nil
    end
    g:relayout()
  end
end

--- The focus to the files pane. Hidden because the diff has one file: to
--- the source's box when that stayed, else the files pane opens.
function View:focus_files()
  local g = self.h.group
  local pane = self.spec.pane
  if self.files_hidden and not (pane and g.members[pane.name]) then
    self.show_files = true
    self.in_files = true
    self:render()
    self:sync_side()
  elseif not self.h:has_sidebar() and self.cards_on then
    -- (the box of cards closes: the focus is in the diff for a moment)
    self.in_files, self._to_files = true, true
    self:render()
    self._to_files = nil
    self:sync_side()
  end
  g:focus(self.h:has_sidebar() and "sidebar" or pane and pane.name or "")
end

---@private
function View:_side()
  local h = self.h
  local f = h.sidebar_float
  if not f then
    return
  end
  h:set_sidebar(files_pane.render({
    width = h:sidebar_width(),
    status = self.status,
    error = self.err,
    files = self.list,
    current = self.idx,
    viewed = self.viewed,
    badges = self.spec.badges and self.spec.badges(self) or nil,
    collapsed = self.collapsed,
  }))
  local k = h.keys
  local open = keymap.list(k.open_item)
  local own = { open = { key = open[#open], desc = "Open" } }
  local hints = self.spec.files_hints and self.spec.files_hints(self, own) or { own.open }
  hints = M.listed(hints)
  float.set_text(f.win, {
    title = { { (" %s %s "):format(self.spec.files_title or "Files", self.status == "ready" and #self.list or ""), "GitlabDetailTabActive" } },
    footer = #hints > 0 and hint.chunks(hint.fit(hints, h:sidebar_width() or 0)) or "",
  })
end

-- the source's box exists while the layout has a place for it
---@private
function View:_sync_pane()
  local pane = self.spec.pane
  if not pane then
    return
  end
  local h = self.h
  local g = h.group
  local want = g._layout()[pane.name] ~= nil
  if want and not g.members[pane.name] then
    local f = g:add({
      name = pane.name,
      focusable = true,
      filetype = "gg_ui_detail_sidebar",
      win_opts = M.PANE_WIN_OPTS,
      winhighlight = "CursorLine:GitlabCursorLine",
    })
    self:_bind_box(f.buf, "pane")
    g:relayout()
  elseif not want and g.members[pane.name] then
    if vim.api.nvim_get_current_win() == g.members[pane.name].win then
      g:focus("content")
    end
    g:remove(pane.name)
    g:relayout()
  end
end

---@private
function View:_pane_box()
  self:_sync_pane()
  local pane = self.spec.pane
  local f = pane and self.h.group.members[pane.name]
  if not f then
    return
  end
  local d, title, footer = pane.render(self, vim.api.nvim_win_get_width(f.win))
  self.h:write(f.buf, d)
  float.set_text(f.win, { title = title or "", footer = footer or "" })
end

--- The files pane's cursor follows the file shown.
function View:sync_side()
  local f = self.h.sidebar_float
  if not (f and vim.api.nvim_win_is_valid(f.win)) then
    return
  end
  local d = self.h.docs[f.buf]
  local lnum = d and files_pane.lnum_of(d, self.idx)
  if lnum then
    pcall(vim.api.nvim_win_set_cursor, f.win, { lnum, 0 })
  end
end

-- the keys only a diff box has, its cursor hint and its sync, once per
-- buffer: `key` is the host's buffer key, `win()` the box's window
---@private
function View:_box_setup(key, win, name)
  local h = self.h
  local buf = h:buf(key)
  -- (Normal mode's are in every box, `h:actions`; so are those of the main one)
  if key ~= M.TAB then
    for _, m in ipairs(keys_of.maps(h:key_context(), self.spec.actions or {}, self)) do
      if m.visual then
        keys_of.visual(buf, m.lhs, m.fn, m.desc)
      end
    end
  end
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = h.augroup,
    buffer = buf,
    callback = function()
      local w = win()
      if w and vim.api.nvim_win_is_valid(w) then
        self:_follow({ name = name, win = w, buf = buf })
        self:_active_changed()
      end
    end,
  })
end

-- the new side's box exists while side by side
---@private
function View:_sync_split_pane()
  local h = self.h
  local g = h.group
  local want = self.split or self.mode == "merge"
  if want and not g.members.right then
    local buf = h:buf("right")
    g:add({
      name = "right",
      focusable = true,
      buf = buf,
      title = " ",
      win_opts = M.PANE_WIN_OPTS,
      winhighlight = "CursorLine:GitlabCursorLine",
    })
    if not self._right_ready then
      self._right_ready = true
      self:_box_setup("right", function()
        local r = g.members.right
        return r and r.win or nil
      end, "right")
    end
    g:relayout()
  elseif not want and g.members.right then
    if vim.api.nvim_get_current_win() == g.members.right.win then
      g:focus("content")
    end
    g:remove("right")
    g:relayout()
  end
end

---@private
function View:_chrome(file, note)
  local h = self.h
  if not file then
    h:set_title({ { " Changes ", "GitlabDetailTabActive" } })
    h:set_right(nil, nil)
    h:set_hints(M.TAB, {})
    return
  end
  self:_cards_chrome()
  local own = self:_own_hints(file)
  local hints = self.spec.hints and self.spec.hints(self, file, own) or { own.viewed, own.next_file, own.split }
  if self:in_cards() then
    hints = {} -- the box with the focus has them
  end
  hints = h:with_help(M.listed(hints))
  local footer_right = self.spec.footer_right and self.spec.footer_right(self, file) or nil
  local place = { " · %s · %d/%d ", file.status, file.index, #self.list }
  local box = self.split and h.group.members.right
  if box then
    -- the old file left, the new one right; the hints in the box in use
    local on_right = self:pane().name == "right"
    h:set_title({ { " " .. file.old_path .. " ", "GitlabDetailTabActive" } })
    h:set_right(file.deletions and { { " −" .. file.deletions .. " ", "GitlabDiffDelete" } } or nil, nil)
    h:set_hints(M.TAB, on_right and {} or hints)
    local right = { { " ", "GitlabDetailMuted" } }
    table.insert(right, { file.additions and ("+" .. file.additions) or "±?", file.additions and "GitlabDiffAdd" or "GitlabDetailMuted" })
    table.insert(right, { place[1]:format(place[2], place[3], place[4]), "GitlabDetailMuted" })
    h.group:set_labels("right", {
      title = { { " " .. file.new_path .. " ", "GitlabDetailTabActive" } },
      title_right = right,
      footer = on_right and #hints > 0 and hint.chunks(hint.fit(hints, self:width(box.win))) or "",
      footer_right = footer_right or "",
    })
    return
  end
  local name = file.status == "R" and file.old_path ~= file.new_path and (file.old_path .. " → " .. file.new_path) or file.path
  h:set_title({ { " " .. name .. " ", "GitlabDetailTabActive" } })
  local right = { { " ", "GitlabDetailMuted" } }
  if file.additions == nil then
    table.insert(right, { "±?", "GitlabDetailMuted" })
  else
    table.insert(right, { "+" .. file.additions, "GitlabDiffAdd" })
    table.insert(right, { " −" .. file.deletions, "GitlabDiffDelete" })
  end
  table.insert(right, { place[1]:format(place[2], place[3], place[4]), "GitlabDetailMuted" })
  if note then
    -- edit mode is on, this file is not edited: why (a long reason was told)
    footer_right = { { (" ✎ %s "):format(vim.fn.strdisplaywidth(note) <= M.NOTE_MAX and note or "not editable"), "GitlabDiffPending" } }
  end
  h:set_right(right, footer_right)
  h:set_hints(M.TAB, hints)
end

-- the border of the box of cards; its keys while it has the focus, or a
-- composer in it
---@private
function View:_cards_chrome()
  local g = self.h.group
  local box = g.members.cards
  if not box then
    return
  end
  local ann = self.spec.annotations --[[@as gg.ui.diff.Annotations]]
  local title, right = ann.chrome(self)
  local hints = {}
  if self:in_cards() or self.h.editing then
    hints = hint.fit(ann.hints(self), vim.api.nvim_win_get_width(box.win))
  end
  g:set_labels("cards", { title = title, title_right = right or "", footer = #hints > 0 and hint.chunks(hints) or "" })
end

--- The rows of `file` as drawn (gaps expanded where asked).
---@param file gg.ui.diff.File
---@return gg.ui.diff.Row[]
function View:rows(file)
  local c = self.content[file.path]
  return model.rows(file, { content = c and c.lines or nil, expanded = self.expanded[file.path] })
end

--- Redraw everything.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  if self.spec.before_render then
    self.spec.before_render(self)
  end
  local file0 = self.status == "ready" and self:file() or nil
  if self.mg:wants(file0) then
    local entering = self.mode ~= "merge"
    self.mode = "merge"
    self:_sync_cards(nil)
    self:_sync_cards_box()
    h.group:remove("card")
    self:_sync_files()
    if entering then
      h.group:relayout()
    end
    self.ed:show_doc()
    if self.spec.header then
      self.spec.header(self)
    end
    self:_side()
    self:_pane_box()
    self.drawn = nil
    self.mg:draw()
    return
  end
  if self.mode == "merge" then
    self.mode = nil
    self.mg:leave()
    self:_sync_files()
    h.group:relayout()
  end
  local file = self.status == "ready" and self:file() or nil
  local ann = self.spec.annotations
  local rows = file and self:rows(file) or nil
  local placed = file and ann and ann.place(self, file, rows --[[@as table]]) or nil
  self:_sync_cards(placed)
  self:_sync_files()
  self:_sync_split_pane()
  self:_sync_cards_box()
  if self.spec.header then
    self.spec.header(self)
  end
  self:_side()
  self:_pane_box()
  local box = self.split and h.group.members.right or nil
  local cards_box = h.group.members.cards
  local d, right, cards
  self.links = {}
  if file then
    local c = self.content[file.path]
    local input = {
      width = h:content_width(),
      width_right = box and self:width(box.win) or nil,
      status = "ready",
      file = file,
      rows = rows,
      placed = placed,
      label = ann and ann.label or nil,
      cards = cards_box and ann and { draw = ann.card, width = self:width(cards_box.win) } or nil,
      keys = { fold = fk(h.keys.toggle_fold) },
      fetching = c ~= nil and c.status == "loading",
      truncated = self.truncated,
      empty = self.spec.empty,
    }
    if box then
      input.placed = placed and { top = placed.top, at = {} } or nil
      d, right = render.render_split(input)
      self.links = self:_split_links(d, right, placed)
    elseif ann then
      d, cards, self.links = render.render_beside(input)
      for _, l in ipairs(self.links) do
        l.box = "content"
      end
    else
      d = render.render(input)
    end
  else
    d = render.render({ width = h:content_width(), status = self.status, error = self.err, empty = self.spec.empty })
    right = box and doc.new() or nil
  end
  if self.status ~= "ready" then
    local padded = doc.new()
    padded:blank()
    padded:append(d)
    d = padded
  end
  local buf = h:buf(M.TAB)
  local back = self:_keep_place(file)
  h:write(buf, d)
  -- side by side each box is one file: the old one, the new one
  if box then
    h:write(box.buf, right)
  end
  if cards_box then
    h:write(cards_box.buf, cards or doc.new())
  end
  back()
  self.drawn = { buf = buf, doc = d, right_buf = box and box.buf, right = box and right, file = file }
  self:_colours()
  self:_draw_links()
  if box or cards_box then
    self:_follow(self:pane())
  end
  -- edit mode: the file's own buffer in the box, when it can be
  local shown, why = false, nil
  if not box then
    shown, why = self.ed:draw(file)
  end
  if shown and file then
    self:list_cards()
    self.ed:chrome(file)
    self:_cards_chrome()
  else
    self:_chrome(file, why)
  end
  self.edit_note = not shown and why or nil
  self._active_key = nil
  self:_active_changed()
  if self.spec.after_render then
    self.spec.after_render(self)
  end
end

-- the file shown is about to be drawn again, maybe with other empty rows:
-- the function returned puts the cursor back on its line of the diff (or on
-- its comment), as far down the window as it was
---@private
---@param file gg.ui.diff.File|nil
---@return fun()
function View:_keep_place(file)
  local h, was = self.h, self.drawn and self.drawn.file
  local nothing = function() end
  if not (file and was and was.path == file.path) or self.ed:buffer() then
    return nothing
  end
  local cards = h.group.members.cards
  local card
  if cards and cards.win == vim.api.nvim_get_current_win() and h.docs[cards.buf] then
    card = h.docs[cards.buf].rows[vim.api.nvim_win_get_cursor(cards.win)[1]]
  end
  local _, lnum, p = self:current()
  local old = lnum and h.docs[p.buf]
  -- (an empty row goes with the line above it)
  local info
  for n = lnum or 0, 1, -1 do
    info = old and old.rows[n]
    if info and info.index then
      break
    end
  end
  if not (info and info.index) then
    return nothing
  end
  local down = lnum - vim.fn.line("w0", p.win)
  local same = info.kind == "line" and M.same_line(info) or function(i)
    return i.kind == info.kind and i.index == info.index
  end
  return function()
    local d = h.docs[p.buf]
    if not (d and vim.api.nvim_win_is_valid(p.win)) then
      return
    end
    local now = d.rows[lnum]
    if not (now and same(now)) then
      for n = 1, #d.lines do
        if d.rows[n] and same(d.rows[n]) then
          vim.api.nvim_win_call(p.win, function()
            vim.fn.winrestview({ lnum = n, topline = math.max(1, n - down) })
          end)
          break
        end
      end
    end
    if card and card.thread then
      local at = vim.api.nvim_win_get_cursor(cards.win)[1]
      local here = h.docs[cards.buf].rows[at]
      if not (here and here.thread == card.thread and here.note == card.note) then
        self:select(card.thread, card.note)
      end
    end
  end
end

-- side by side: where each annotation is, in the boxes just drawn
---@private
function View:_split_links(left, right, placed)
  local ann, out = self.spec.annotations, {}
  if not (ann and placed) then
    return out
  end
  for lnum = 1, math.max(#left.lines, #right.lines) do
    for _, side in ipairs({ "left", "right" }) do
      local info = (side == "left" and left or right).rows[lnum]
      local list = {}
      if info and info.kind == "top" then
        list = { info.item }
      elseif info and info.index then
        list = vim.tbl_filter(function(item)
          return (ann.side and ann.side(item) or "right") == side
        end, placed.at[info.index] or {})
      end
      for _, item in ipairs(list) do
        table.insert(out, { item = item, lnum = lnum, box = side == "left" and "content" or "right" })
      end
    end
  end
  return out
end

--- Edit mode: the cards one below the other (the file's buffer has rows of
--- its own, so they cannot be level with their lines).
function View:list_cards()
  local box, ann = self.h.group.members.cards, self.spec.annotations
  if not ann then
    return
  end
  local d = doc.new()
  self.links = {}
  for _, a in ipairs(self.ed:annotations()) do
    if #d.lines > 0 then
      d:blank()
    end
    table.insert(self.links, { item = a.item, lnum = a.lnum, row = box and #d.lines + 1 or nil, box = "content" })
    if box then
      ann.card(d, a.item, self:width(box.win))
    end
  end
  if box then
    self.h:write(box.buf, d)
  end
end

-- a line from the code to its card, a bracket along the lines of one that is
-- on several; without the box a mark at the end of the line
---@private
function View:_draw_links()
  local ann = self.spec.annotations
  if not ann then
    return
  end
  local bufs = { content = self.h:buf(M.TAB), right = self.h.group.members.right and self.h.group.members.right.buf }
  for _, buf in pairs(bufs) do
    vim.api.nvim_buf_clear_namespace(buf, self.link_ns, 0, -1)
  end
  if self:cards_shown() then
    return self:_draw_lines(bufs.content)
  end
  local marks = {}
  for _, l in ipairs(self.links) do
    local buf = bufs[l.box]
    if buf then
      marks[buf] = marks[buf] or {}
      local at = marks[buf][l.lnum] or {}
      marks[buf][l.lnum] = at
      table.insert(at, { " " })
      vim.list_extend(at, ann.mark(l.item))
    end
  end
  for buf, by in pairs(marks) do
    for lnum, chunks in pairs(by) do
      table.insert(chunks, { " " })
      pcall(vim.api.nvim_buf_set_extmark, buf, self.link_ns, lnum - 1, 0, { virt_text = chunks, virt_text_pos = "right_align", hl_mode = "combine" })
    end
  end
end

---@private
function View:_draw_lines(buf)
  local ann = self.spec.annotations --[[@as gg.ui.diff.Annotations]]
  local width = self:width(self.h.content_float.win)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local cells, taken = {}, {}
  local function used(lnum)
    cells[lnum] = cells[lnum] or vim.fn.strdisplaywidth(lines[lnum] or "")
    return cells[lnum]
  end
  -- after the text: Neovim leaves one cell, then `s` from cell `col` on
  local function put(lnum, col, s, hl)
    local pad = col - used(lnum) - 1
    if pad >= 0 then
      pcall(vim.api.nvim_buf_set_extmark, buf, self.link_ns, lnum - 1, 0, {
        virt_text = { { (" "):rep(pad) .. s, hl } },
        virt_text_pos = "eol",
        hl_mode = "combine",
      })
    end
  end
  for _, l in ipairs(self.links) do
    taken[l.lnum] = true
  end
  local tail = 9
  local col = width - tail - 1
  for _, l in ipairs(self.links) do
    local hl = ann.hl(l.item)
    if l.row == l.lnum then
      local bracket = l.to ~= nil and l.to > l.lnum
      for n = l.lnum, l.to or l.lnum do
        bracket = bracket and used(n) < col and (n == l.lnum or not taken[n])
      end
      if bracket then
        put(l.lnum, col, "┬" .. ("╌"):rep(tail), hl)
        for n = l.lnum + 1, l.to do
          taken[n] = true
          put(n, col, n == l.to and "╯" or "│", hl)
        end
      else
        put(l.lnum, used(l.lnum) + 2, ("╌"):rep(width - used(l.lnum) - 2), hl)
      end
    end
  end
end

-- the file after the change, for its syntax colours alone (`_need_content`
-- is for what the user asked to see): nil while it loads, or when the
-- source cannot tell. `_need_content` takes it over.
---@private
---@param file gg.ui.diff.File
---@return string[]|nil
function View:_whole(file)
  local c = self.content[file.path]
  if c then
    return c.lines
  end
  local w = self.whole[file.path]
  if w or not self.spec.content then
    return w and w.lines or nil
  end
  w = { status = "loading" }
  self.whole[file.path] = w
  local ok = self.spec.content(self, file, function(lines)
    if self.h.closed or self.whole[file.path] ~= w then
      return
    end
    -- (without it the colours stay as they are)
    w.status, w.lines = lines and "ready" or "error", lines
    if lines and w.asked and self:file() == file then
      self:_colours()
    end
  end)
  w.asked = true
  if ok == false then
    self.whole[file.path] = nil -- not now: asked again with the next redraw
  end
  return w.lines
end

-- both sides of `file` parsed for their syntax colours, each as the whole
-- file; nil when only the lines of the diff are there
---@private
---@param file gg.ui.diff.File
---@param lang string
---@return { old: gg.ui.diff.Syntax, new: gg.ui.diff.Syntax }|nil
function View:_parsed(file, lang)
  -- the diff of an added or deleted file is the whole file
  if file.status == "A" or file.status == "D" then
    return nil
  end
  local lines = self:_whole(file)
  if not lines then
    return nil
  end
  local cached = self.coloured
  if not (cached and cached.lines == lines and cached.hunks == file.hunks) then
    cached = { lines = lines, hunks = file.hunks }
    local old, new = model.sides(file, lines)
    if old and new then
      local a, b = syntax.parse(old, lang), syntax.parse(new, lang)
      cached.sides = a and b and { old = a, new = b } or nil
    end
    self.coloured = cached
  end
  return cached.sides
end

-- treesitter colours for the code, laid over the buffer lines. Each side is
-- parsed as the whole file, so a hunk that starts inside a comment or a
-- string is coloured as one. Until the file is there, or without it, the
-- lines of the diff are parsed: the new side and the removed lines as two
-- texts. `side`: the one side the box shows ("whole": a text of its own)
---@private
---@param buf integer
---@param d gg.ui.Doc
---@param file gg.ui.diff.File|nil
---@param side "old"|"new"|"whole"|nil nil: unified
function View:_syntax(buf, d, file, side)
  if not vim.api.nvim_buf_is_valid(buf) then
    return -- (the box closed while the file was loading)
  end
  vim.api.nvim_buf_clear_namespace(buf, self.syn_ns, 0, -1)
  local lang = file and syntax.lang(file.new_path)
  if not (file and lang) then
    return
  end
  local whole = side ~= "whole" and self:_parsed(file, lang) or nil
  -- the lines of each side: the buffer line, the line of the text
  local shown = { old = { at = {}, nums = {}, lines = {} }, new = { at = {}, nums = {}, lines = {} } }
  for lnum = 1, #d.lines do
    local info = d.rows[lnum]
    if info and info.kind == "line" then
      local name = side == "old" and "old" or (side == nil and info.type == "delete" and "old") or "new"
      local t = shown[name]
      table.insert(t.at, lnum)
      if whole then
        table.insert(t.nums, name == "old" and info.old_line or info.new_line)
      else
        table.insert(t.lines, d.lines[lnum]:sub(info.col + 1))
        table.insert(t.nums, #t.lines)
      end
    end
  end
  for name, t in pairs(shown) do
    local text
    if whole then
      text = whole[name]
    else
      text = syntax.parse(t.lines, lang)
    end
    local captures = text and syntax.captures(text, t.nums) or {}
    for i, lnum in ipairs(t.at) do
      local col = d.rows[lnum].col
      for _, c in ipairs(captures[t.nums[i]] or {}) do
        vim.api.nvim_buf_set_extmark(buf, self.syn_ns, lnum - 1, col + c[1], {
          end_col = col + c[2],
          hl_group = c[3],
          priority = 90,
          strict = false,
        })
      end
    end
  end
end

-- the syntax colours of what the diff's boxes show
---@private
function View:_colours()
  local s = self.drawn
  if not s then
    return
  end
  if s.right then
    self:_syntax(s.buf, s.doc, s.file, "old")
    self:_syntax(s.right_buf, s.right, s.file, "new")
  else
    self:_syntax(s.buf, s.doc, s.file)
  end
end

-- ---------------------------------------------------------------- moving

---@class gg.ui.diff.Box
---@field name "content"|"right" the group member
---@field win integer
---@field buf integer

--- The boxes of the diff: the content, and side by side the new side's box.
---@return gg.ui.diff.Box[]
function View:panes()
  local h = self.h
  local out = { { name = "content", win = h.content_float.win, buf = h:buf(M.TAB) } }
  local r = (self.split or self.mode == "merge") and h.group.members.right
  if r and vim.api.nvim_win_is_valid(r.win) then
    table.insert(out, { name = "right", win = r.win, buf = r.buf })
  end
  local b = self.mode == "merge" and h.group.members.base
  if b and vim.api.nvim_win_is_valid(b.win) then
    table.insert(out, { name = "base", win = b.win, buf = b.buf })
  end
  return out
end

--- The boxes that scroll together: the diff's (`panes`) and the one of cards.
---@return { name: string, win: integer, buf: integer }[]
function View:boxes()
  local out = self:panes()
  local c = self.h.group.members.cards
  if c and vim.api.nvim_win_is_valid(c.win) then
    table.insert(out, { name = "cards", win = c.win, buf = c.buf })
  end
  return out
end

--- Is the box of cards there?
---@return boolean
function View:cards_shown()
  return self.h.group.members.cards ~= nil
end

--- Is the cursor in the box of cards, or in a card laid over the code?
---@return boolean
function View:in_cards()
  local cur, m = vim.api.nvim_get_current_win(), self.h.group.members
  return (m.cards ~= nil and m.cards.win == cur) or (m.card ~= nil and m.card.win == cur)
end

--- The name of the rendered diff box ("content", "right", "base") that
--- window `win` is, else nil.
---@param win integer
---@return string|nil
function View:_side_box_win(win)
  for _, p in ipairs(self:panes()) do
    if p.win == win then
      return p.name
    end
  end
  return nil
end

--- The diff box with the focus, else the one that had it last.
---@return gg.ui.diff.Box
function View:pane()
  local panes = self:panes()
  local cur = vim.api.nvim_get_current_win()
  for _, p in ipairs(panes) do
    if p.win == cur then
      return p
    end
  end
  for _, p in ipairs(panes) do
    if p.name == self.last_pane then
      return p
    end
  end
  return panes[1]
end

---@private
---@param item any
---@return gg.ui.diff.Shown|nil
function View:_link(id)
  for _, l in ipairs(self.links) do
    if l.item.id == id then
      return l
    end
  end
  return nil
end

--- The annotation the keys are for: that of the card the cursor is in, else
--- the one on the line of the diff the cursor is on (among several the one
--- `]c` went to, else the first).
---@return any|nil item
---@return table|nil info the row of the card under the cursor (its `note`)
function View:active()
  if self.mode == "merge" or not self.spec.annotations then
    return nil
  end
  if self:in_cards() then
    local win = vim.api.nvim_get_current_win()
    local d = self.h.docs[vim.api.nvim_win_get_buf(win)]
    local info = d and d.rows[vim.api.nvim_win_get_cursor(win)[1]]
    local l = info and info.thread and self:_link(info.thread)
    return l and l.item or nil, l and info or nil
  end
  local lnum
  if self.ed:buffer() then
    lnum = vim.api.nvim_win_get_cursor(self.h.content_float.win)[1]
  else
    local _, at = self:current()
    lnum = at
  end
  local first
  for _, l in ipairs(self.links) do
    if l.lnum == lnum then
      if l.item.id == self.picked then
        return l.item
      end
      first = first or l.item
    end
  end
  return first
end

-- what the cursor is on may have changed: the card of the active annotation
-- stands out, and the hints are those that apply to it
---@private
function View:_active_changed()
  local h, ann = self.h, self.spec.annotations
  if h.closed or self.status ~= "ready" then
    return
  end
  local item, note = self:active()
  local box = h.group.members.cards
  if box then
    vim.api.nvim_buf_clear_namespace(box.buf, self.active_ns, 0, -1)
    local l = item and self:_link(item.id)
    if l and l.row and l.row <= vim.api.nvim_buf_line_count(box.buf) then
      vim.api.nvim_buf_set_extmark(box.buf, self.active_ns, l.row - 1, 0, { end_row = l.row, hl_group = "GitlabThreadActive", hl_eol = true, priority = 20, strict = false })
      if self.ed:buffer() and not self:in_cards() then
        pcall(vim.api.nvim_win_set_cursor, box.win, { l.row, 0 })
      end
    end
  end
  self:_lay_card()
  if not ann or self.mode == "merge" then
    return
  end
  local info = self:current()
  local key = table.concat({ tostring(item and item.id), tostring(note and note.note), info and info.kind or "", info and info.type or "", tostring(self:in_cards()) }, "|")
  if key ~= self._active_key then
    self._active_key = key
    if self.ed:buffer() then
      self:_cards_chrome()
    else
      self:_chrome(self:file(), self.edit_note)
    end
  end
end

-- without the box: the card of the active annotation over the code, below
-- its line (above it near the bottom)
---@private
function View:_lay_card()
  local h, ann = self.h, self.spec.annotations
  if not ann or h.closed or h.editing or h.group:is_hidden() then
    return
  end
  local g = h.group
  if g.members.card and g.members.card.win == vim.api.nvim_get_current_win() then
    return -- the cursor is in it
  end
  local item = not self.cards_on and self.mode ~= "merge" and self.status == "ready" and not self.ed:buffer() and self:active() or nil
  local side = g.members.sidebar
  if side and side.win == vim.api.nvim_get_current_win() then
    item = nil -- choosing a file: the code is what is looked at
  end
  local rect = item and self:_card_rect()
  if not (item and rect) then
    return g:remove("card")
  end
  local d = doc.new()
  ann.card(d, item, rect.width, true)
  local below, above = rect.below - 2, rect.above - 2
  local height = math.max(1, math.min(#d.lines, math.max(below, above)))
  if height <= below or below >= above then
    rect.row = rect.row + 1
  else
    rect.row = rect.row - height - 2
  end
  rect.height = height
  local box = { row = rect.row, col = rect.col, width = rect.width, height = height }
  local buf = h:buf("card")
  if not g.members.card then
    g:add({ name = "card", focusable = true, buf = buf, rect = box, zindex = 60, title = " ", win_opts = M.PANE_WIN_OPTS, winhighlight = "CursorLine:GitlabCursorLine" })
  else
    float.update(g.members.card.win, box)
  end
  h:write(buf, d)
  pcall(vim.api.nvim_win_set_cursor, g.members.card.win, { 1, 0 })
  g:set_border("card", ann.hl(item))
  local title, right = ann.card_title(item)
  g:set_labels("card", { title = title, title_right = right or "", footer = "" })
end

-- where a card over the code goes: the row of the cursor's line, how many
-- rows there are below and above it; nil while that line is not shown
---@private
---@return { row: integer, col: integer, width: integer, height: integer, below: integer, above: integer }|nil
function View:_card_rect()
  local p = self:pane()
  local r = self.h.group._layout()[p.name]
  if not (r and vim.api.nvim_win_is_valid(p.win)) then
    return nil
  end
  local at = vim.api.nvim_win_call(p.win, vim.fn.winline) - 1
  local outer = math.min(M.CARDS_WIDTH, r.width - 2)
  return {
    row = r.row + 1 + at,
    col = r.col + 1 + r.width - outer,
    width = math.max(1, outer - 2),
    height = 1,
    below = r.height - at - 1,
    above = at,
  }
end

--- Go to annotation `id`: its line, or while the cursor is in the box of
--- cards its card (there on comment `note`).
---@param id any
---@param note? any
---@return boolean
function View:select(id, note)
  local l = self:_link(id)
  if not l then
    return false
  end
  self.picked = id
  local g = self.h.group
  local cards = g.members.cards
  if g.members.card and self:in_cards() then
    g:focus(l.box)
  end
  if cards and vim.api.nvim_get_current_win() == cards.win then
    local d = self.h.docs[cards.buf]
    local lnum = l.row
    for n = l.row, #d.lines do
      local info = d.rows[n]
      if note and info and info.note == note and info.thread == id then
        lnum = n
        break
      end
    end
    pcall(vim.api.nvim_win_set_cursor, cards.win, { lnum, 0 })
    self:_follow({ name = "cards", win = cards.win, buf = cards.buf })
  elseif self.ed:buffer() then
    pcall(vim.api.nvim_win_set_cursor, self.h.content_float.win, { l.lnum, 0 })
  else
    for _, p in ipairs(self:panes()) do
      if p.name == l.box then
        self:put(p, l.lnum)
      end
    end
  end
  self:_active_changed()
  return true
end

--- Scroll so that rows `first` to `last` of the box of cards are shown (the
--- first one when there is no room for all).
---@param first integer
---@param last integer
function View:reveal(first, last)
  local box = self.h.group.members.cards
  if not box or not vim.api.nvim_win_is_valid(box.win) then
    return
  end
  local height = vim.api.nvim_win_get_height(box.win)
  vim.api.nvim_win_call(box.win, function()
    local v = vim.fn.winsaveview()
    local top = v.topline
    if last >= top + height then
      top = last - height + 1
    end
    top = math.min(top, first)
    if top ~= v.topline then
      vim.fn.winrestview({ topline = top, lnum = math.max(top, math.min(v.lnum, top + height - 1)) })
    end
  end)
  self:_follow({ name = "cards", win = box.win, buf = box.buf })
end

--- `<CR>` on a card: to its line in the diff.
function View:to_line()
  local item = self:active()
  local l = item and self:_link(item.id)
  if not l then
    return
  end
  self.h.group:focus(l.box)
  self:select(item.id)
  self:_lay_card()
end

--- `<Tab>`: a composer that is open, the cards, the files, the diff; side by
--- side the other side.
function View:next_box()
  local h = self.h
  local g = h.group
  local c = h.editing and h.editing.composer
  if c and not c.closed then
    return c:focus()
  elseif self.split and not self:in_cards() then
    return self:switch_side()
  elseif not self:in_cards() then
    if g.members.cards then
      local item = self:active()
      g:focus("cards")
      if item then
        self:select(item.id)
      end
      return
    elseif g.members.card then
      return g:focus("card")
    end
  elseif self.split or self.files_hidden then
    g:focus("content")
    return self:_active_changed()
  end
  self:focus_files()
end

--- The row under the cursor of the diff box in use, its line number and box.
---@return table|nil info
---@return integer|nil lnum
---@return gg.ui.diff.Box box
function View:current()
  local p = self:pane() -- (in the box of cards: the diff's line beside)
  if not vim.api.nvim_win_is_valid(p.win) or (p.name == "content" and self.ed:buffer()) then
    return nil, nil, p
  end
  local lnum = vim.api.nvim_win_get_cursor(p.win)[1]
  local d = self.h.docs[p.buf]
  return d and d.rows[lnum] or nil, lnum, p
end

-- the other box's cursor and view follow box `p` (side by side)
---@private
function View:_follow(p)
  if self.mode == "merge" then
    return self.mg:follow_side(p.win)
  end
  if self._following or not (self.split or self:cards_shown()) or self.ed:buffer() then
    return
  end
  for _, o in ipairs(self:boxes()) do
    if o.win ~= p.win and vim.api.nvim_win_is_valid(p.win) then
      self._following = true
      local lnum = vim.api.nvim_win_get_cursor(p.win)[1]
      local top = vim.fn.line("w0", p.win)
      pcall(vim.api.nvim_win_call, o.win, function()
        local v = vim.fn.winsaveview()
        v.lnum, v.topline = lnum, top
        vim.fn.winrestview(v)
      end)
      self._following = false
    end
  end
end

--- The cursor on line `lnum` of box `p`; the focus goes there when the
--- other box had it.
---@param p gg.ui.diff.Box
---@param lnum integer
---@param col? integer
function View:put(p, lnum, col)
  -- edit mode: the box shows the file, not the drawn rows
  if not vim.api.nvim_win_is_valid(p.win) or (p.name == "content" and self.ed:buffer()) then
    return
  end
  local count = vim.api.nvim_buf_line_count(p.buf)
  pcall(vim.api.nvim_win_set_cursor, p.win, { math.max(1, math.min(count, lnum)), col or 0 })
  local cur = vim.api.nvim_get_current_win()
  if cur ~= p.win then
    for _, o in ipairs(self:boxes()) do
      if o.win == cur then
        self.h.group:focus(p.name)
        break
      end
    end
  end
  self.last_pane = p.name
  self:_follow(p)
  self:_active_changed()
end

--- A predicate for the row of the same diff line as `info`.
---@param info table
---@return fun(i: table): boolean
function M.same_line(info)
  return function(i)
    return i.kind == "line" and i.type == info.type and i.old_line == info.old_line and i.new_line == info.new_line
  end
end

--- `<Tab>` side by side: the focus to the other box, the cursor on the same
--- line (on the text when the line has some there).
function View:switch_side()
  local _, lnum, from = self:current()
  for _, p in ipairs(self:panes()) do
    if p.name ~= from.name then
      local d = self.h.docs[p.buf]
      local info = d and lnum and d.rows[lnum]
      self.h.group:focus(p.name)
      self:put(p, lnum or 1, info and info.kind == "line" and info.col or 0)
      return
    end
  end
end

--- `gV`: side by side, the old file and the new one in two boxes (the side
--- panes hidden for the room), or unified again; the cursor stays on its
--- line of the diff.
function View:toggle_split()
  local h = self.h
  if h:held() then
    return
  end
  if self.ed.on then
    self.ed:leave()
  end
  local info = self:current()
  -- the right box is about to close: the focus must not be in it
  h.group:focus("content")
  self.split = not self.split
  self.last_pane = nil
  self:render()
  if info and info.kind == "line" then
    self:go(M.same_line(info))
  elseif info and info.index then
    self:go(function(i)
      return i.kind == info.kind and i.index == info.index
    end)
  end
end

--- The line of the new side under the cursor of the drawn diff (a removed
--- line or a thread: the next line, else the one before), nil when none.
---@return integer|nil
function View:head_line()
  local _, lnum, p = self:current()
  local d = lnum and self.h.docs[p.buf]
  if not d then
    return nil
  end
  for _, dir in ipairs({ 1, -1 }) do
    local n = lnum
    while n >= 1 and n <= #d.lines do
      local info = d.rows[n]
      if info and info.kind == "line" and info.type ~= "delete" and info.new_line then
        return info.new_line
      end
      n = n + dir
    end
  end
  return nil
end

--- The cursor to the first row `pred(info)` accepts (side by side: in
--- either box, the one in use first). True when one was found.
---@param pred fun(info: table): boolean
---@return boolean
function View:go(pred)
  local first = self:pane()
  local panes = { first }
  for _, p in ipairs(self:panes()) do
    if p.name ~= first.name then
      table.insert(panes, p)
    end
  end
  local n = 0
  for _, p in ipairs(panes) do
    local d = self.h.docs[p.buf]
    n = math.max(n, d and #d.lines or 0)
  end
  for lnum = 1, n do
    for _, p in ipairs(panes) do
      local d = self.h.docs[p.buf]
      local info = d and d.rows[lnum]
      if info and pred(info) then
        self:put(p, lnum)
        return true
      end
    end
  end
  return false
end

--- The cursor to the first change of the file (else its first line).
function View:first_change()
  if self.mode == "merge" then
    return self.mg:first()
  end
  if not self:go(function(info)
    return info.kind == "line" and info.type ~= "context"
  end) then
    self:put(self:pane(), 1)
  end
end

--- Show file `index`.
---@param index integer
---@param opts? { keep_side?: boolean } leave the files pane's cursor alone
function View:show(index, opts)
  if not self.list[index] or (index ~= self.idx and self.h:held()) then
    return
  end
  self.idx = index
  self.picked = nil
  self:render()
  self:first_change()
  if not (opts and opts.keep_side) then
    self:sync_side()
  end
end

--- Show the file at `path` (old or new); true when there is one.
---@param path string
---@return boolean
function View:show_path(path)
  for _, f in ipairs(self.list) do
    if f.new_path == path or f.old_path == path then
      self:show(f.index)
      return true
    end
  end
  return false
end

--- The next (1) or previous (-1) file, wrapping around.
---@param dir integer
function View:step_file(dir)
  local n = #self.list
  if n > 0 then
    self:show((self.idx - 1 + dir) % n + 1)
  end
end

--- Choose a file from a list.
function View:pick_file()
  if #self.list == 0 then
    return
  end
  confirm.select(self.list, {
    prompt = "Files",
    format_item = function(f)
      return ("%s%s"):format(self.viewed[f.path] and "✓ " or "  ", f.path)
    end,
  }, function(f)
    if f then
      self:show(f.index)
      self.h.group:focus("content")
    end
  end)
end

-- `]c` / `[c`: the next annotation of the file, then those of the next file
-- that has some
---@private
function View:_jump_annotation(dir)
  local ann = self.spec.annotations
  if not ann or self.mode == "merge" then
    return
  end
  local item = self:active()
  local at, before = nil, 0
  local _, lnum = self:current()
  for i, l in ipairs(self.links) do
    if item and l.item.id == item.id then
      at = i
    elseif l.lnum < (lnum or 1) then
      before = i
    end
  end
  local to = at and at + dir or (dir > 0 and before + 1 or before)
  if not self.links[to] then
    local file = ann.next_file and ann.next_file(self, dir)
    if file and file ~= self.idx then
      self:show(file)
      if self.idx ~= file then
        return -- (a comment is being written)
      end
    end
    to = dir > 0 and 1 or #self.links
  end
  local l = self.links[to]
  if l then
    self:select(l.item.id)
  end
end

--- Jump to the next / previous hunk (a run of changed lines) or annotation
--- ("thread").
---@param what "hunk"|"thread"
---@param dir integer 1 or -1
function View:jump(what, dir)
  if what == "thread" then
    return self:_jump_annotation(dir)
  end
  local h = self.h
  local _, cur, first = self:current()
  if not cur then
    return
  end
  -- side by side the boxes are searched together, the one in use first
  local panes = { first }
  for _, p in ipairs(self:panes()) do
    if p.name ~= first.name then
      table.insert(panes, p)
    end
  end
  local function starts(d, lnum)
    local info, prev = d.rows[lnum], d.rows[lnum - 1]
    if not info then
      return false
    end
    -- empty rows between the lines of a change do not split it
    local at = lnum - 1
    while prev and prev.kind == "filler" do
      at = at - 1
      prev = d.rows[at]
    end
    return info.kind == "line" and info.type ~= "context" and not (prev and prev.kind == "line" and prev.type ~= "context")
  end
  local d0 = h.docs[first.buf]
  local n = d0 and #d0.lines or 0
  for step = 1, n do
    local lnum = (cur - 1 + dir * step) % n + 1
    for _, p in ipairs(panes) do
      local d = h.docs[p.buf]
      if d and starts(d, lnum) then
        return self:put(p, lnum)
      end
    end
  end
end

--- `za` / `<CR>`: open or fold the annotation the cursor is on, expand the
--- gap under it (or fold it again from one of its lines), load a diff that
--- was not sent.
function View:toggle_fold()
  local info = self:current()
  local file = self:file()
  local ann = self.spec.annotations
  local item, card = self:active()
  if item and ann and ann.fold and (self:in_cards() or not (info and info.kind == "fold")) then
    return ann.fold(self, item, card)
  end
  if not (info and file) then
    return
  end
  if info.kind == "unavailable" then
    if info.loadable then
      self:_load_diff(file)
    end
    return
  end
  if info.kind == "fold" or (info.kind == "line" and info.gap) then
    local e = self.expanded[file.path] or {}
    self.expanded[file.path] = e
    local gap = info.gap
    if info.kind == "line" then
      e[gap] = nil
      self:render()
      self:go(function(i)
        return i.kind == "fold" and i.gap == gap
      end)
      return
    end
    e[gap] = true
    self:_need_content(file)
    self:render()
  end
end

--- `zA`: show the whole file, or collapse the unchanged lines again.
function View:toggle_all()
  local file = self:file()
  if not file or file.unavailable then
    return
  end
  local info = self:current()
  if next(self.expanded[file.path] or {}) then
    self.expanded[file.path] = nil
  else
    self.expanded[file.path] = model.all_gaps(file)
    self:_need_content(file)
  end
  self:render()
  if info and info.kind == "line" then
    self:go(M.same_line(info))
  end
end

--- `gx`: mark the file viewed (and go to the next one not viewed) or not.
function View:toggle_viewed()
  local file = self:file()
  if not file or self.h:held() then
    return
  end
  local on = not self.viewed[file.path]
  self.viewed[file.path] = on or nil
  if self.viewed_key then
    viewed.save(self.viewed_key, self.viewed)
  end
  if on then
    local n = #self.list
    for step = 1, n - 1 do
      local f = self.list[(self.idx - 1 + step) % n + 1]
      if not self.viewed[f.path] then
        return self:show(f.index)
      end
    end
  end
  self:render()
end

--- The inner width of diff box `win` (default: the content).
---@param win? integer
---@return integer
function View:width(win)
  if win and vim.api.nvim_win_is_valid(win) then
    return vim.api.nvim_win_get_width(win)
  end
  return self.h:content_width()
end

return M
