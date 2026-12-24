--- The windows of one detail view: a header across the top, the content
--- below it and an optional sidebar on the right (only when the editor has
--- at least `layout.NARROW` columns). The view takes the whole editor, or
--- the area `opts.area` gives (one half of a split, `gg.ui.detail.split`).
---
--- Every tab has its own buffer, so a tab keeps its cursor and its own
--- keymaps; switching tabs shows another buffer in the content window. The
--- host writes rendered documents (`gg.ui.lib.doc`) into the buffers and
--- maps the keys every detail view shares: back (`q`), close all (`Q`),
--- reload (`R`) and the tab keys.
---
--- A detail view is a screen of the picker's stack: `host.screen` is what
--- the view hands to `stack:push`. `host.scope` is the view's lifetime
--- (`gg.ui.runtime.scope`): its requests, timers and redraws run through it.
---
--- With `opts.window` the view is shown in an ordinary window instead of
--- floats (`gg.ui.components.window_group`): one buffer, the header on top
--- of the content, the border's title in the window's winbar and the hints
--- in its statusline. The view does not notice.
---
--- `actions(list, view)` maps the view's keys and draws its hints from one
--- list (`gg.ui.runtime.actions`).
local actions = require("gg.ui.runtime.actions")
local keymap = require("gg.ui.lib.keymap")
local float = require("gg.ui.components.float")
local doc = require("gg.ui.lib.doc")
local float_group = require("gg.ui.components.float_group")
local hint = require("gg.ui.lib.hint")
local keys_of = require("gg.ui.runtime.keys")
local layout = require("gg.ui.components.layout")
local scope = require("gg.ui.runtime.scope")
local store = require("gg.ui.runtime.store")
local tabline = require("gg.ui.components.tabs")
local window_group = require("gg.ui.components.window_group")

local M = {}

--- Rows a dock takes at the bottom of the content box (border, line, border).
M.DOCK_ROWS = 3

local CONTENT_WIN_OPTS = {
  wrap = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  spell = false,
  list = false,
  cursorline = true,
}

local SIDE_WIN_OPTS = {
  wrap = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  spell = false,
  list = false,
  cursorline = false,
}

---@class gg.ui.DetailHostOpts
---@field stack gg.ui.Stack
---@field cfg gg.ui.Config
---@field name string e.g. "issue" (filetype "gg_ui_detail_issue")
---@field tabs? gg.ui.TabSpec[] nil: one unnamed content buffer
---@field sidebar? boolean wants a sidebar
---@field sidebar_left? boolean the sidebar sits left of the content
---@field sidebar_focus? boolean the sidebar takes the focus and has a cursor line
---@field on_sidebar? fun(float: gg.ui.Float, h: gg.ui.DetailHost) the sidebar was (re)created: map its keys (the first time before `new` returns)
---@field gap? integer empty rows between the header and the boxes below it (default `layout.DETAIL_GAP`)
---@field rects? fun(rects: table<string, gg.ui.Rect>): table<string, gg.ui.Rect> adjust the layout (e.g. add a pane of the view's own)
---@field window? { name: string, place: gg.ui.Place } show it in an ordinary window, in a buffer called `name` (one tab, no sidebar)
---@field area? fun(): gg.ui.Area the part of the editor the view takes (default: all of it)
---@field on_render? fun() redraw everything (resize, colourscheme, sidebar change, `scope:invalidate`)
---@field on_refresh? fun() `R`, and a change made in another screen
---@field on_change? fun(kinds: table<string, true>) a change made in another screen (default: `on_refresh`)
---@field on_tab? fun(key: string) a tab became active

---@class gg.ui.DetailHost
---@field stack gg.ui.Stack
---@field cfg gg.ui.Config
---@field keys gg.ui.Keymaps
---@field group gg.ui.FloatGroup|gg.ui.WindowGroup
---@field tabs gg.ui.TabSpec[]
---@field active string active tab key
---@field bufs table<string, integer> tab key -> buffer
---@field docs table<integer, gg.ui.Doc> buffer -> its last document
---@field ns integer
---@field scope gg.ui.Scope
---@field closed boolean
---@field editing { kind: "text"|"field"|"composer", id?: string }|nil an edit in progress
local Host = {}
Host.__index = Host

-- chunks as the text of a statusline or winbar
local function status_text(chunks)
  return table.concat(vim.tbl_map(function(c)
    return ("%%#%s#%s"):format(c[2] or "StatusLine", (c[1]:gsub("%%", "%%%%")))
  end, chunks))
end

local function map(buf, k, fn, desc)
  for _, lhs in ipairs(keymap.list(k)) do
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end
end

--- Open the windows (the content window takes the focus).
---@param opts gg.ui.DetailHostOpts
---@return gg.ui.DetailHost
function M.new(opts)
  local self = setmetatable({
    stack = opts.stack,
    cfg = opts.cfg,
    keys = opts.cfg.keymaps,
    name = opts.name,
    tabs = opts.tabs or { { key = "main", label = "" } },
    named_tabs = opts.tabs ~= nil,
    want_sidebar = opts.sidebar == true,
    sidebar_left = opts.sidebar_left == true,
    sidebar_focus = opts.sidebar_focus == true,
    _on_sidebar = opts.on_sidebar,
    gap = opts.gap,
    _adjust = opts.rects,
    _area = opts.area,
    bufs = {},
    docs = {},
    docks = {}, -- tab key -> the box pinned to its bottom (false: none)
    header_h = 1,
    closed = false,
    _on_render = opts.on_render,
    _on_refresh = opts.on_refresh,
    _on_tab = opts.on_tab,
    _action_sets = {},
    _maps = {}, -- keymaps for every tab buffer: { k, fn, desc }
    ns = vim.api.nvim_create_namespace("gg.ui.detail"),
    _title = " ",
    _footers = {},
  }, Host)
  self.active = self.tabs[1].key
  self.scope = scope.new(function()
    if self._on_render then
      self._on_render()
    end
  end)
  if opts.window then
    self:_open_window(opts.window)
  else
    self:_open_floats()
  end
  self:_sync_sidebar()
  self:_shared_maps()
  self.augroup = vim.api.nvim_create_augroup(("gg.ui.detail.%d"):format(self:buf(self.active)), { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = self.augroup,
    callback = function()
      vim.schedule(function()
        self:render()
      end)
    end,
  })
  self.group:on_resize(function()
    self:_sync_sidebar()
    self:render()
  end)
  self.group:on_close(function()
    self:_teardown()
  end)
  self:_chrome()
  local function reload()
    if self._on_refresh then
      self._on_refresh()
    end
  end
  ---@type gg.ui.Screen
  self.screen = { group = self.group, scope = self.scope, reload = reload }
  -- a change made in another screen: load again
  self.stack.store:subscribe(self.scope, { on_change = opts.on_change or reload })
  return self
end

-- the header, the content and (`_sync_sidebar`) the sidebar as floats
---@private
function Host:_open_floats()
  -- every border gray, focused or not
  self.group = float_group.new({
    layout = function()
      return self:_rects()
    end,
    border_hl = "GitlabDetailBorder",
    border_active_hl = "GitlabDetailBorder",
  })
  self.header_float = self.group:add({
    name = "header",
    focusable = false,
    filetype = "gg_ui_detail_header",
    win_opts = SIDE_WIN_OPTS,
  })
  self.content_float = self.group:add({
    name = "content",
    enter = true,
    buf = self:buf(self.active),
    title = " ",
    win_opts = CONTENT_WIN_OPTS,
    winhighlight = "CursorLine:GitlabCursorLine",
  })
end

-- one ordinary window; while no window shows the buffer the view rests
---@private
function Host:_open_window(o)
  self.window = true
  self.group = window_group.new({
    name = o.name,
    place = o.place,
    filetype = ("gg_ui_detail_%s"):format(self.name),
    win_opts = vim.tbl_extend("force", {}, CONTENT_WIN_OPTS),
  })
  self.content_float = self.group.members.content
  self.bufs[self.active] = self.group.buf
  self.group:on_hidden(function()
    self.scope:suspend()
  end)
  self.group:on_shown(function()
    self.scope:resume()
    self.scope:invalidate()
  end)
end

---@private
function Host:_rects()
  local a = self:area()
  local r = layout.detail({
    header_h = self.header_h,
    sidebar = self.want_sidebar,
    left = self.sidebar_left,
    gap = self.gap,
    area = { columns = a.columns, lines = a.lines },
  })
  r = layout.offset(r, a.row, a.col)
  -- the dock: a one-line box over the last rows inside the content box
  local c = r.content
  r.dock = { row = c.row + c.height - M.DOCK_ROWS + 1, col = c.col + 1, width = math.max(1, c.width - 2), height = 1 }
  if self._adjust then
    r = self._adjust(r)
  end
  return r
end

--- The part of the editor the view takes.
---@return gg.ui.Area
function Host:area()
  if self._area then
    return self._area()
  end
  local e = layout.editor()
  return { row = 0, col = 0, columns = e.columns, lines = e.lines }
end

--- The view's area changed (see `opts.area`): lay the windows out again.
function Host:relayout()
  if not self.closed then
    self.group:relayout()
  end
end

--- True while the sidebar is shown.
---@return boolean
function Host:has_sidebar()
  return self.group.members.sidebar ~= nil
end

--- Show or hide the sidebar (it still needs a wide enough editor); the
--- content takes the room. Focus moves to the content when the sidebar had it.
---@param want boolean
function Host:want_sidebar_shown(want)
  if self.want_sidebar == want then
    return
  end
  self.want_sidebar = want
  if not want and self.group.members.sidebar and vim.api.nvim_get_current_win() ~= self.content_float.win then
    self.group:focus("content")
  end
  self:_sync_sidebar()
end

-- add or remove the sidebar after a resize
---@private
function Host:_sync_sidebar()
  local a = self:area()
  local want = self.want_sidebar and layout.has_sidebar({ columns = a.columns, lines = a.lines })
  if want and not self:has_sidebar() then
    self.sidebar_float = self.group:add({
      name = "sidebar",
      focusable = self.sidebar_focus,
      filetype = "gg_ui_detail_sidebar",
      win_opts = self.sidebar_focus and CONTENT_WIN_OPTS or SIDE_WIN_OPTS,
      winhighlight = self.sidebar_focus and "CursorLine:GitlabCursorLine" or nil,
    })
    self.group:relayout()
    if self._on_sidebar then
      self._on_sidebar(self.sidebar_float, self)
    end
  elseif not want and self:has_sidebar() then
    self.group:remove("sidebar")
    self.sidebar_float = nil
    self.group:relayout()
  end
end

--- The buffer of tab `key` (created on first use).
---@param key string
---@return integer
function Host:buf(key)
  local buf = self.bufs[key]
  if buf and vim.api.nvim_buf_is_valid(buf) then
    return buf
  end
  buf = float.scratch(("gg_ui_detail_%s"):format(self.name))
  -- tabs are swapped in and out of the content window: keep them loaded
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].modifiable = false
  self.bufs[key] = buf
  for _, m in ipairs(self._maps) do
    map(buf, m[1], m[2], m[3])
  end
  return buf
end

--- Map `k` in every tab buffer (now and later ones).
---@param k gg.ui.Keymap
---@param fn fun()
---@param desc string
function Host:map_all(k, fn, desc)
  table.insert(self._maps, { k, fn, desc })
  for _, buf in pairs(self.bufs) do
    map(buf, k, fn, desc)
  end
end

--- Map `k` in the buffer of tab `key` only.
---@param key string
---@param k gg.ui.Keymap
---@param fn fun()
---@param desc string
function Host:map(key, k, fn, desc)
  map(self:buf(key), k, fn, desc)
end

-- the keys every screen has, last in the help
local function shared(key, desc, run, when)
  return { key = key, desc = desc, section = "Screen", run = run, when = when }
end

local function many_tabs(h)
  return #h.tabs > 1
end

---@type gg.ui.Action[]
M.SHARED = {
  shared("close", "Back", function(h)
    h.stack:back()
  end),
  shared("close_all", "Close gg", function(h)
    h.stack:quit()
  end),
  shared("refresh", "Reload", function(h)
    if h._on_refresh then
      h._on_refresh()
    end
  end),
  keys_of.help_action(function(h)
    return h:key_context()
  end),
}

---@type gg.ui.Action[]
M.TAB_KEYS = {
  shared("detail_next_tab", "Next tab", function(h)
    h:cycle_tab(1)
  end, many_tabs),
  shared("detail_prev_tab", "Previous tab", function(h)
    h:cycle_tab(-1)
  end, many_tabs),
}

---@private
function Host:_shared_maps()
  if #self.tabs > 1 then
    self:actions(M.TAB_KEYS, self, { footer = false })
  end
  self:actions(M.SHARED, self, { footer = false })
end

--- The view's actions: map their keys (an action with a `tab` in that tab
--- only) and take the footer's hints from them. `where` tells `when` and
--- `hint` what the cursor is on; the hints follow the cursor when it is
--- given. A part of a view (the Activity tab) adds its own list;
--- `footer = false` leaves its hints out of the footer.
---@param list gg.ui.Action[]
---@param view any passed to the actions
---@param opts? { where?: fun(): any, footer?: boolean }
function Host:actions(list, view, opts)
  opts = opts or {}
  table.insert(self._action_sets, { list = list, view = view, where = opts.where, footer = opts.footer ~= false })
  for _, m in ipairs(keys_of.maps(self:key_context(), list, view)) do
    if m.visual then
      keys_of.visual(self:buf(m.tab or self.active), m.lhs, m.fn, m.desc)
    else
      local fn = function()
        m.fn()
      end
      if m.tab then
        self:map(m.tab, m.lhs, fn, m.desc)
      else
        self:map_all(m.lhs, fn, m.desc)
      end
    end
  end
  if opts.where and opts.footer ~= false then
    vim.api.nvim_create_autocmd("CursorMoved", {
      group = self.augroup,
      buffer = self:buf(self.active),
      callback = function()
        self:sync_hints()
      end,
    })
  end
end

--- A list whose keys the view maps itself (they come and go with a mode), for
--- the menus and the help; change `list` of the set returned as they do.
---@param set gg.ui.ActionSet
---@return gg.ui.ActionSet
function Host:add_keys(set)
  table.insert(self._action_sets, set)
  return set
end

--- What the menus and the help of this screen need.
---@return gg.ui.KeyContext
function Host:key_context()
  return {
    keys = self.keys,
    title = self.title or (self.name:gsub("^git_", ""):gsub("_", " ")),
    sets = function()
      return self._action_sets
    end,
    tab = function()
      return self.active
    end,
    area = function()
      return self:area()
    end,
  }
end

--- Call `fn(item)` when another screen gets a newer version of an item this
--- one shows (see `gg.ui.runtime.store`), then redraw.
---@param kind gg.ui.StoreKind
---@param item table its identity: { host, project, iid } or { host, id }
---@param fn fun(item: table)
function Host:follow(kind, item, fn)
  local want = store.key(kind, item.host, item)
  self.stack.store:subscribe(self.scope, {
    kinds = { kind },
    on_put = function(_, new, key)
      if key == want then
        fn(new)
        self.scope:invalidate()
      end
    end,
  })
end

-- what the cursor is on, for each action set
---@private
function Host:_wheres()
  return vim.tbl_map(function(set)
    return set.where and set.where() or false
  end, self._action_sets)
end

--- Draw the hints of the actions that apply now. Without `force` only when
--- the cursor is on another kind of row than before.
---@param force? boolean
function Host:sync_hints(force)
  if self.closed then
    return
  end
  local wheres = self:_wheres()
  if not force and self._hinted and vim.deep_equal(wheres, self._hinted) then
    return
  end
  self._hinted = wheres
  for _, t in ipairs(self.tabs) do
    self:set_hints(t.key, self:hints(t.key), self._tails and self._tails[t.key])
  end
end

--- The hints of the actions that apply now in tab `tab` (default: the
--- active one). `where` replaces what the cursor is on.
---@param tab? string
---@param where? any
---@return gg.ui.Hint[]
function Host:hints(tab, where)
  tab = tab or self.active
  local out = {}
  for _, set in ipairs(self._action_sets) do
    if set.footer then
      local at = where
      if at == nil and set.where then
        at = set.where()
      end
      vim.list_extend(out, actions.hints(set.list, set.view, self.keys, at, tab))
    end
  end
  return self:with_help(out)
end

--- `hints` with the help's key at the end, unless there are none.
---@param hints gg.ui.Hint[]
---@return gg.ui.Hint[]
function Host:with_help(hints)
  local key = keymap.first(self.keys.help)
  if key and #hints > 0 then
    table.insert(hints, { key = key, desc = "Help" })
  end
  return hints
end

--- Map keymap `name` in tab `key` to a feature that comes later (the key
--- says so) and return its hint `[<key>] <desc>`.
---@param key string
---@param name string a keymap option, e.g. "edit"
---@param desc string
---@param what string e.g. "editing"
---@return gg.ui.Hint
function Host:map_later(key, name, desc, what)
  self:map(key, self.keys[name], function()
    vim.notify(("gg.ui: %s is not available yet"):format(what), vim.log.levels.INFO)
  end, desc)
  return { key = keymap.first(self.keys[name]), desc = desc }
end

--- An edit starts: the content box turns orange for a text edit, its
--- footer shows how to save or cancel. One edit at a time.
---@param e { kind: "text"|"field"|"choice"|"composer", id?: string }
function Host:begin_edit(e)
  self.editing = e
  if e.kind == "text" then
    self.group:set_border("content", "GitlabDetailBorderEditing")
  end
  -- a composer or a choice has its own footer: the content box shows none meanwhile
  if e.kind == "composer" or e.kind == "choice" then
    self._edit_footer = ""
  else
    local pk = keymap.first
    local hints = { { key = pk(self.keys.submit), desc = "Save" }, { key = pk(self.keys.cancel_edit), desc = "Cancel" } }
    self._edit_footer = hint.chunks(vim.tbl_filter(function(h)
      return h.key ~= nil
    end, hints))
  end
  self:_sync_dock()
  self:_chrome()
end

--- The edit ended: the border and footer are back.
function Host:end_edit()
  self.editing = nil
  self._edit_footer = nil
  if not self.closed then
    self.group:set_border("content", nil)
    self:_sync_dock()
    self:_chrome()
  end
end

--- Pin `d` (one line) in a box to the bottom of tab `key`, inside the
--- content box over its last rows, or drop it (`nil`). The tab's content
--- ends with blank rows so nothing stays under the box, and the cursor
--- keeps clear of it. Shown while the tab is, hidden during an edit.
--- Call it before `set_content` of the tab.
---@param key string
---@param d gg.ui.Doc|nil
function Host:set_dock(key, d)
  self._dock_watch = self._dock_watch or {}
  if d and not self._dock_watch[key] then
    self._dock_watch[key] = true
    local buf = self:buf(key)
    vim.api.nvim_create_autocmd("CursorMoved", {
      group = self.augroup,
      buffer = buf,
      callback = function()
        local win = self.content_float.win
        if not self.docks[key] or self.editing or vim.api.nvim_win_get_buf(win) ~= buf then
          return
        end
        local max = vim.api.nvim_buf_line_count(buf) - M.DOCK_ROWS
        local pos = vim.api.nvim_win_get_cursor(win)
        if max >= 1 and pos[1] > max then
          pcall(vim.api.nvim_win_set_cursor, win, { max, pos[2] })
        end
      end,
    })
  end
  self.docks[key] = d or false
  self:_sync_dock()
end

-- show the active tab's dock, or none
---@private
function Host:_sync_dock()
  if self.closed then
    return
  end
  local d = not self.editing and self.docks[self.active] or nil
  local win = self.content_float.win
  if d then
    if not self.group.members.dock then
      self.dock_float = self.group:add({
        name = "dock",
        focusable = false,
        zindex = 60,
        filetype = "gg_ui_detail_dock",
        win_opts = SIDE_WIN_OPTS,
      })
    end
    self:write(self.dock_float.buf, d)
  elseif self.group.members.dock then
    self.group:remove("dock")
    self.dock_float = nil
  end
  if vim.api.nvim_win_is_valid(win) then
    -- the cursor stays above the box (the rows under it are padding)
    vim.wo[win].scrolloff = d and M.DOCK_ROWS or -1
  end
end

--- Show tab `key` in the content window.
---@param key string
function Host:show_tab(key)
  if self.closed then
    return
  end
  self.active = key
  local win = self.content_float.win
  if vim.api.nvim_win_is_valid(win) then
    float.show(win, self:buf(key), CONTENT_WIN_OPTS)
  end
  self:_sync_dock()
  self:_chrome()
  if self._on_tab then
    self._on_tab(key)
  end
end

--- Next (1) or previous (-1) tab, wrapping around.
---@param dir integer
function Host:cycle_tab(dir)
  local idx = 1
  for i, t in ipairs(self.tabs) do
    if t.key == self.active then
      idx = i
    end
  end
  self:show_tab(self.tabs[(idx - 1 + dir) % #self.tabs + 1].key)
end

--- Update the tab labels (counts) without switching.
---@param tabs gg.ui.TabSpec[]
function Host:set_tabs(tabs)
  self.tabs = tabs
  self:_chrome()
end

--- Set the footer hints of tab `key` (`[<key>] <description>`); `tail`
--- chunks follow them (e.g. a summary).
---@param key string
---@param hints gg.ui.Hint[]
---@param tail? gg.ui.Chunk[]
function Host:set_hints(key, hints, tail)
  local list = {}
  for _, h in ipairs(hints) do
    if h.key then
      table.insert(list, h)
    end
  end
  self._footers[key] = list
  self._tails = self._tails or {}
  self._tails[key] = tail
  if key == self.active then
    self:_chrome()
  end
end

---@private
function Host:_chrome()
  local win = self.content_float and self.content_float.win
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  if self.window then
    -- the header's title above, the keys below
    self.group:set_option("winbar", self._bar and status_text(self._bar) or "")
    local keys = self._footers[self.active]
    self.group:set_option("statusline", status_text(keys and #keys > 0 and hint.chunks(keys) or {}) .. "%#StatusLine#")
    return
  end
  local title = self.named_tabs and tabline.title(self.tabs, self.active) or (self._title or " ")
  local hints = self._footers[self.active]
  local footer = hints and #hints > 0 and hint.chunks(hints) or nil
  local tail = self._tails and self._tails[self.active]
  if tail then
    footer = vim.list_extend(footer or {}, tail)
  end
  if self._edit_footer then
    footer = self._edit_footer
  end
  -- no hints: no footer at all (a placeholder would break the border)
  footer = footer or ""
  if not (self._title_right or self._footer_right) then
    float.set_text(win, { title = title, footer = footer })
    return
  end
  float.set_text(win, {
    title = title,
    footer = footer,
    title_right = self._title_right,
    footer_right = not self._edit_footer and self._footer_right or nil,
    label_hl = (self.editing and self.editing.kind == "text") and "GitlabDetailBorderEditing" or "GitlabDetailBorder",
  })
end

--- Set the content window's title (views without tabs).
---@param title string|gg.ui.Chunk[]
function Host:set_title(title)
  self._title = title
  self:_chrome()
end

--- Set the right-hand labels of the content window's border: next to the
--- title and next to the footer (nil: none).
---@param title_right gg.ui.Chunk[]|nil
---@param footer_right gg.ui.Chunk[]|nil
function Host:set_right(title_right, footer_right)
  self._title_right, self._footer_right = title_right, footer_right
  self:_chrome()
end

--- Write `d` into `buf` (lines, highlights, whole-line backgrounds).
---@param buf integer
---@param d gg.ui.Doc
function Host:write(buf, d)
  float.write(buf, d, self.ns)
  self.docs[buf] = d
end

--- Write the content of tab `key` below an empty first line (space
--- between the border and the text); the cursor stays on its line
--- (clamped).
---@param key string
---@param d gg.ui.Doc
function Host:set_content(key, d)
  local padded = doc.new()
  if self._head then
    padded:append(self._head)
  end
  padded:blank()
  padded:append(d)
  if self.docks[key] then
    for _ = 1, M.DOCK_ROWS do
      padded:blank()
    end
  end
  self:write(self:buf(key), padded)
end

--- Write the header body and its border texts; resizes the header to fit.
---@param d gg.ui.Doc
---@param title gg.ui.Chunk[] border title (see `header.border_title`)
---@param footer? gg.ui.Chunk[]|string border footer
function Host:set_header(d, title, footer)
  if self.closed then
    return
  end
  if self.window then
    -- drawn above the content (`set_content` comes next)
    self._head, self._bar = d, title
    return self:_chrome()
  end
  self:write(self.header_float.buf, d)
  local h = math.max(1, #d.lines)
  float.set_text(self.header_float.win, { title = title, footer = footer or "" })
  if h ~= self.header_h then
    self.header_h = h
    self.group:relayout()
  end
end

--- Write the sidebar (a no-op while it is hidden).
---@param d gg.ui.Doc
function Host:set_sidebar(d)
  if self.sidebar_float then
    -- the same empty first line as the tabs, so both start level
    local padded = doc.new()
    padded:blank()
    padded:append(d)
    self:write(self.sidebar_float.buf, padded)
  end
end

--- Inner width of the header window.
---@return integer
function Host:header_width()
  if self.window then
    return self:content_width()
  end
  local win = self.header_float.win
  return vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_width(win) or layout.editor().columns - 2
end

--- Inner width of the content window.
---@return integer
function Host:content_width()
  local win = self.content_float.win
  if not vim.api.nvim_win_is_valid(win) then
    return 80
  end
  -- a user may give an ordinary window a number or sign column
  local off = self.window and vim.fn.getwininfo(win)[1].textoff or 0
  return vim.api.nvim_win_get_width(win) - off
end

--- Inner height of the content window.
---@return integer
function Host:content_height()
  local win = self.content_float.win
  return vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_height(win) or 20
end

--- Inner width of the sidebar, or nil without one.
---@return integer|nil
function Host:sidebar_width()
  local f = self.sidebar_float
  return f and vim.api.nvim_win_is_valid(f.win) and vim.api.nvim_win_get_width(f.win) or nil
end

--- The window of a pane: "header", "content" or "sidebar" (nil when the
--- sidebar is hidden).
---@param pane "header"|"content"|"sidebar"
---@return integer|nil
function Host:pane_win(pane)
  local f = self.group.members[pane]
  return f and vim.api.nvim_win_is_valid(f.win) and f.win or nil
end

--- Where region `id` of a pane is on the screen: 0-based editor row and
--- column of its first cell, its width and height. Nil when the pane or the
--- region is not shown (scrolled away, sidebar hidden).
---@param pane "header"|"content"|"sidebar"
---@param id string
---@return { row: integer, col: integer, width: integer, height: integer }|nil
function Host:region_pos(pane, id)
  local win = self:pane_win(pane)
  if not win then
    return nil
  end
  local d = self.docs[vim.api.nvim_win_get_buf(win)]
  local r = d and d.regions and d.regions[id]
  if not r then
    return nil
  end
  local pos = vim.fn.screenpos(win, r.row + 1, r.col + 1)
  if pos.row == 0 then
    return nil
  end
  -- the pane's text area ends here (it does not scroll sideways)
  local left = vim.fn.screenpos(win, r.row + 1, 1).col - 1
  local limit = left >= 0 and (left + vim.api.nvim_win_get_width(win)) or nil
  return { row = pos.row - 1, col = pos.col - 1, width = r.width, height = r.height, limit = limit }
end

--- The metadata of the line under the cursor in the active tab (see
--- `gg.ui.Doc.rows`), and the line number.
---@return table|nil info
---@return integer|nil lnum
function Host:current()
  local win = self.content_float.win
  if not vim.api.nvim_win_is_valid(win) then
    return nil
  end
  local lnum = vim.api.nvim_win_get_cursor(win)[1]
  local d = self.docs[vim.api.nvim_win_get_buf(win)]
  return d and d.rows[lnum] or nil, lnum
end

--- Put the cursor on line `lnum` of the active tab (clamped).
---@param lnum integer
function Host:set_cursor(lnum)
  local win = self.content_float.win
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  pcall(vim.api.nvim_win_set_cursor, win, { math.max(1, math.min(count, lnum)), 0 })
end

--- True while the host's windows are open and on top.
---@return boolean
function Host:visible()
  return not self.closed and not self.group:is_hidden()
end

--- Redraw everything (the view's `on_render`).
function Host:render()
  if self.closed then
    return
  end
  self:_chrome()
  if self._on_render then
    self._on_render()
  end
end

--- Close this view (back to the screen below).
function Host:close()
  if not self.closed then
    self.stack:pop()
  end
end

---@private
function Host:_teardown()
  if self.closed then
    return
  end
  self.closed = true
  self.scope:close()
  pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
  for _, buf in pairs(self.bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

return M
