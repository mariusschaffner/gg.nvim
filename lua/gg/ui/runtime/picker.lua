--- The picker shell: a filter prompt above a table, shared by the views
--- (issues, merge requests, pipelines, artifacts). `<Tab>` swaps the active view in the same
--- windows; every view keeps its own data, tab, filter text and selection.
---
--- The shell owns the windows, the prompt, the list buffer (cursor rules),
--- the hidden cursor, the cursor-mark / row-highlight overlay, the shared
--- keymaps and re-rendering on resize or a colourscheme change. The views
--- are `gg.ui.runtime.list_view`s; they draw through `surface`.
---
--- The picker is the bottom screen of a `gg.ui.runtime.stack`; detail
--- views are pushed on top of it with `push` and `q` comes back to it.
local float = require("gg.ui.components.float")
local float_group = require("gg.ui.components.float_group")
local hint = require("gg.ui.lib.hint")
local keymap = require("gg.ui.lib.keymap")
local keys_of = require("gg.ui.runtime.keys")
local layout = require("gg.ui.components.layout")
local list_buffer = require("gg.ui.components.list_buffer")
local project = require("gg.ui.project")
local prompt = require("gg.ui.components.prompt")
local scope = require("gg.ui.runtime.scope")
local screens = require("gg.ui.runtime.stack")

local M = {}

-- the filter box's border title: `[/] <label>` (no key: just the label)
local function filter_title(keys, label)
  local fkey = keymap.first(keys.focus_filter)
  return fkey and hint.chunks({ { key = fkey, desc = label } }, { desc_hl = "GitlabPickerTitle" }) or (" %s "):format(label)
end

--- The views `<Tab>` cycles through, in order, and their modules.
M.VIEWS = { "issues", "merge_requests", "pipelines", "artifacts" }
M.MODULES = {
  issues = "gg.ui.issues.view",
  merge_requests = "gg.ui.merge_requests.view",
  pipelines = "gg.ui.pipelines.view",
  artifacts = "gg.ui.artifacts.view",
}

M.CURSOR_MARK = "▌"

local TABLE_WIN_OPTS = {
  cursorline = false, -- the row highlight is an overlay
  wrap = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  spell = false,
  list = false,
}

---@class gg.ui.Picker
---@field cfg gg.ui.Config
---@field keys gg.ui.Keymaps
---@field host string|nil the resolved target, shared by the views
---@field project string|nil
---@field root string|false|nil the project's local repository; false: not cloned here (see `gg.ui.project`)
---@field pushed boolean the picker is on top of another screen (the dashboard)
---@field screen gg.ui.Screen the picker as a screen of its stack
---@field target_opts { arg?: string, cwd?: string }|nil how to resolve the target
---@field group gg.ui.FloatGroup
---@field filter_float gg.ui.Float
---@field table_float gg.ui.Float
---@field prompt gg.ui.Prompt
---@field list gg.ui.ListBuffer
---@field ns integer overlay namespace
---@field views table<string, table>
---@field active table|nil
---@field closed boolean
---@field scope gg.ui.Scope
---@field stack gg.ui.Stack the picker at the bottom (or on the dashboard), detail views above it
local Picker = {}
Picker.__index = Picker

-- the filter above the table, in `area`
local function rects(area)
  local r = layout.stack({ { height = 1 }, { fill = true } }, { gap = 0, area = area })
  return layout.offset({ filter = r[1], table = r[2] }, area.row, area.col)
end

local function map(buf, modes, k, fn, desc)
  for _, lhs in ipairs(keymap.list(k)) do
    vim.keymap.set(modes, lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end
end

--- Open the windows. No view is active yet; add one with `attach` +
--- `activate`. With `stack` the picker opens inside `stack:push`, which
--- takes its `screen`; without one it is the first screen of its own.
---@param opts { cfg: gg.ui.Config, filetype?: string, host?: string, project?: string, root?: string|false, target_opts?: table, name?: string, place?: gg.ui.Place|"float", stack?: gg.ui.Stack }
---@return gg.ui.Picker
function M.new(opts)
  local cfg = opts.cfg
  local self = setmetatable({
    cfg = cfg,
    keys = cfg.keymaps,
    host = opts.host,
    project = opts.project,
    root = opts.root,
    pushed = opts.stack ~= nil,
    target_opts = opts.target_opts,
    views = {},
    closed = false,
    _view_maps = {},
    ns = vim.api.nvim_create_namespace("gg.ui.picker.overlay"),
  }, Picker)

  self.scope = scope.new()
  self.stack = opts.stack or screens.new({ name = opts.name, place = opts.place })
  self.group = float_group.new({
    frame = self.stack:open_frame(),
    layout = function()
      return rects(self.stack:area())
    end,
  })
  self.filter_float = self.group:add({ name = "filter", title = filter_title(self.keys, "Filter"), filetype = "gg_ui_filter", win_opts = { wrap = false } })
  self.table_float = self.group:add({
    name = "table",
    enter = true,
    title = " Table ",
    footer = " ",
    -- always gray: the cursor mark shows when the table has focus
    border_hl = "GitlabTableBorder",
    border_active_hl = "GitlabTableBorder",
    filetype = opts.filetype,
    win_opts = TABLE_WIN_OPTS,
  })

  float.name(self.table_float.buf, "gg gitlab")

  self.prompt = prompt.new({
    buf = self.filter_float.buf,
    debounce_ms = cfg.filter_debounce_ms,
    on_change = function(s)
      if self.active then
        self.active:set_query(s)
      end
    end,
  })
  self.list = list_buffer.new({
    buf = self.table_float.buf,
    win = self.table_float.win,
    on_select = function(lnum)
      if self.active then
        self.active:on_select(lnum)
      end
    end,
    -- the cursor rests on the cursor-mark column
    cursor_col = function(lnum)
      local r = self.active and self.active.rendered
      local row = r and r.rows[lnum]
      return row and row.mark_col or 0
    end,
  })
  self.list:attach_navigation()
  self:_keymaps()

  local tbuf = self.table_float.buf
  self.augroup = vim.api.nvim_create_augroup(("gg.ui.picker.%d"):format(tbuf), { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = self.augroup,
    callback = function()
      vim.schedule(function()
        self:render()
      end)
    end,
  })
  -- the table draws its own cursor mark, so the real cursor is hidden there
  vim.api.nvim_create_autocmd({ "WinEnter", "WinLeave" }, {
    group = self.augroup,
    buffer = tbuf,
    callback = function(ev)
      -- a window opened from the table is entered while it still shows the
      -- table's buffer: only the table window itself hides the cursor
      self:_hide_cursor(ev.event == "WinEnter" and vim.api.nvim_get_current_win() == self.table_float.win)
    end,
  })
  self.group:on_resize(function()
    self:render()
  end)
  self.group:on_close(function()
    self:_teardown()
  end)
  self.screen = {
    group = self.group,
    scope = self.scope,
    -- covered by a detail view: the cursor shows again there
    suspend = function()
      self:_hide_cursor(false)
    end,
    resume = function()
      self:_hide_cursor(vim.api.nvim_get_current_win() == self.table_float.win)
    end,
  }
  if not self.pushed then
    self.stack:adopt(self.screen)
  end
  self.group:focus("table")
  self:_hide_cursor(vim.api.nvim_get_current_win() == self.table_float.win)
  if self.host and self.root == nil then
    -- opened on a project by name: is the working directory a clone of it?
    self.scope:run("root", project.clone_of({ host = self.host, project = self.project }), function(root)
      self.root = root
    end)
  end
  return self
end

--- The table as the surface of a view (`view()` is that view).
---@param view fun(): gg.ui.ListView
---@return gg.ui.Surface
function Picker:surface(view)
  return {
    list = self.list,
    scope = self.scope,
    store = self.stack.store,
    active = function()
      return self:is_active(view()) and self:valid()
    end,
    width = function()
      return self:width()
    end,
    chrome = function(title, footer)
      self:chrome(title, footer)
    end,
    overlay = function(lnum, extra)
      self:overlay(lnum, extra)
    end,
    counter = function(c)
      self.prompt:set_counter(c)
    end,
    ctx = function()
      return self:detail_ctx(view())
    end,
    close = function()
      self:close()
    end,
  }
end

--- Find the project the picker is for: the argument it was opened with,
--- else the git remote; and its local repository.
---@return gg.Task resolves with gg.ui.LocalTarget
function Picker:resolve_target()
  return project.locate(self.target_opts or {})
end

--- Push a screen (a detail view) over the picker; see `gg.ui.runtime.stack`.
---@param open fun(stack: gg.ui.Stack): gg.ui.Screen
---@return gg.ui.Screen|nil
function Picker:push(open)
  if self.closed then
    return nil
  end
  return self.stack:push(open)
end

--- The context detail views are opened with.
---@param view table the active view (its host and project)
---@return gg.ui.DetailCtx
function Picker:detail_ctx(view)
  return {
    stack = self.stack,
    cfg = self.cfg,
    host = view.host or self.host,
    project = view.project or self.project,
    root = self.root,
  }
end

--- Register a view under its name (it does not become active).
---@param view table
function Picker:add(view)
  self.views[view.name] = view
end

--- True when `view` is the one drawn in the table.
---@param view table
---@return boolean
function Picker:is_active(view)
  return not self.closed and self.active == view
end

--- Make `view` the active one: its keymaps, filter text and placeholder
--- (also the filter box's title, "[/] Filter Issues"), then `view:activate()`.
---@param view table
function Picker:activate(view)
  if self.closed then
    return
  end
  local buf = self.table_float.buf
  for _, lhs in ipairs(self._view_maps) do
    pcall(vim.keymap.del, "n", lhs, { buffer = buf })
  end
  self.active = view
  self:add(view)
  local set = view:key_set()
  self._view_maps = keys_of.bind(self:key_context(), buf, set.list, set.view)
  if view.filetype and vim.bo[buf].filetype ~= view.filetype then
    vim.bo[buf].filetype = view.filetype
  end
  self.prompt:set_placeholder(view.placeholder or "filter")
  float.set_text(self.filter_float.win, { title = filter_title(self.keys, view.placeholder or "Filter") })
  -- the view's own filter text; on_change goes to the view just activated
  self.prompt:set_text(view.query or "")
  view:activate()
end

--- Switch to the next (1) or previous (-1) view, creating it on first use.
---@param dir integer
function Picker:cycle(dir)
  if self.closed or not self.active then
    return
  end
  local idx = 1
  for i, name in ipairs(M.VIEWS) do
    if name == self.active.name then
      idx = i
    end
  end
  local name = M.VIEWS[(idx - 1 + dir) % #M.VIEWS + 1]
  if name == self.active.name then
    return
  end
  local view = self.views[name] or require(M.MODULES[name]).attach(self)
  self:activate(view)
end

--- Redraw the active view.
function Picker:render()
  if self.active and not self.closed then
    self.active:render()
  end
end

--- Draw the cursor mark and the row highlight on line `lnum` (nil clears).
--- `extra(set)` may add view-specific overlays with `set(row0, col, opts)`.
---@param lnum integer|nil
---@param extra? fun(set: fun(row: integer, col: integer, o: table))
function Picker:overlay(lnum, extra)
  local buf = self.table_float.buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, self.ns, 0, -1)
  local r = self.active and self.active.rendered
  local row = r and lnum and r.rows[lnum]
  if not row or not row.mark_col then
    return
  end
  local set = function(l, col, o)
    o.strict = false
    pcall(vim.api.nvim_buf_set_extmark, buf, self.ns, l, col, o)
  end
  set(lnum - 1, row.mark_col, { end_row = lnum, end_col = 0, hl_group = "GitlabCursorLine", hl_eol = true, priority = 100 })
  set(lnum - 1, row.mark_col, { virt_text = { { M.CURSOR_MARK, "GitlabCursorMark" } }, virt_text_pos = "overlay", priority = 200 })
  if extra then
    extra(set)
  end
end

--- Set the table's title and footer.
---@param title string|gg.ui.Chunk[]
---@param footer string|gg.ui.Chunk[]
function Picker:chrome(title, footer)
  float.set_text(self.table_float.win, { title = title, footer = footer })
end

--- The width of the table window.
---@return integer
function Picker:width()
  return vim.api.nvim_win_get_width(self.table_float.win)
end

--- True while the table window is open.
---@return boolean
function Picker:valid()
  return not self.closed and vim.api.nvim_win_is_valid(self.table_float.win)
end

-- Hide the cursor in Normal/Visual mode (guicursor with a blend = 100
-- group), or restore the user's 'guicursor'.
---@private
function Picker:_hide_cursor(hide)
  if hide and not self.saved_guicursor then
    self.saved_guicursor = vim.o.guicursor
    local base = self.saved_guicursor ~= "" and (self.saved_guicursor .. ",") or ""
    vim.o.guicursor = base .. "n-v-ve:GitlabHiddenCursor"
  elseif not hide and self.saved_guicursor then
    vim.o.guicursor = self.saved_guicursor
    self.saved_guicursor = nil
  end
end

--- Focus the filter in insert mode, at the end of the text.
function Picker:focus_filter()
  self.group:focus("filter")
  vim.cmd("startinsert!")
end

--- Back to the table (the filter stays).
function Picker:focus_table()
  vim.cmd("stopinsert")
  self.group:focus("table")
end

-- a key every table has, last in the help
local function shared(key, desc, run, when)
  return { key = key, desc = desc, section = "Screen", run = run, when = when }
end

local function on_active(method, ...)
  local args = { ... }
  return function(p)
    if p.active then
      p.active[method](p.active, unpack(args))
    end
  end
end

local function has_tabs(p)
  return p.active and p.active.def.tabs
end

---@type gg.ui.Action[]
M.SHARED = {
  shared("focus_filter", "Filter", function(p)
    p:focus_filter()
  end),
  shared("next_tab", "Next state", on_active("switch_tab", 1), has_tabs),
  shared("prev_tab", "Previous state", on_active("switch_tab", -1), has_tabs),
  shared("next_view", "Next table", function(p)
    p:cycle(1)
  end),
  shared("prev_view", "Previous table", function(p)
    p:cycle(-1)
  end),
  shared("refresh", "Reload", on_active("load")),
  shared("close", "Close", function(p)
    p.stack:back()
  end),
  shared("close_all", "Close gg", function(p)
    p.stack:quit()
  end, function(p)
    return p.pushed
  end),
  shared("jump_back", "Back to what the window showed before", function(p)
    p.stack:jump_back()
  end),
  keys_of.help_action(function(p)
    return p:key_context()
  end),
}

--- What the menus and the help of the table need.
---@return gg.ui.KeyContext
function Picker:key_context()
  return {
    keys = self.keys,
    title = function()
      return self.active and self.active.def.noun or "table"
    end,
    area = function()
      return self.stack:area()
    end,
    sets = function()
      return { { list = M.SHARED, view = self }, self.active and self.active:key_set() or { list = {} } }
    end,
  }
end

---@private
function Picker:_keymaps()
  local k = self.keys
  local fb = self.filter_float.buf
  keys_of.bind(self:key_context(), self.table_float.buf, M.SHARED, self)
  map(fb, { "i", "n" }, k.filter_submit, function()
    self:focus_table()
  end, "Back to the table")
  map(fb, { "i", "n" }, k.filter_clear, function()
    self.prompt:set_text("")
    self:focus_table()
  end, "Clear the filter")
end

--- Close the picker (both windows); every view cancels its requests. On
--- another screen, that one is shown again.
function Picker:close()
  if self.pushed and self.stack:top() == self.screen then
    return self.stack:pop()
  end
  self.group:close()
end

---@private
function Picker:_teardown()
  if self.closed then
    return
  end
  self.closed = true
  self:_hide_cursor(false)
  for _, view in pairs(self.views) do
    pcall(view.teardown, view)
  end
  self.scope:close()
  pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
  if self.prompt then
    self.prompt:destroy()
  end
end

return M
