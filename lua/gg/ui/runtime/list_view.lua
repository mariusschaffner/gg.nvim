--- The table every picker view is: loading, tabs, filter, pages, selection,
--- keys and redraws, once. A view (issues, merge requests, pipelines,
--- artifacts) is a definition for it: what it is called, how a row is told
--- apart, its actions, `load` and `output`, plus whatever only it has.
---
---   local View = list_view.define({ name = "issues", …, actions = { … } })
---   function View:load() … end
---   function View:output() return render.render({ … }) end
---
--- Drawing: `output` renders the whole table from the state (pure); this
--- module compares it with what is on the screen and rewrites only the
--- lines that differ, so the cursor never moves while data arrives. When
--- the rows themselves change the table is drawn anew and the selection
--- follows its item. Data that arrived is drawn with `scope:invalidate()`
--- (once per tick), what the user did with `render()` (now).
---
--- A view draws on a surface (`gg.ui.Surface`): the picker's table
--- (`Picker:surface`) or one inside a detail view (`mount`).
local actions = require("gg.ui.runtime.actions")
local frame = require("gg.ui.components.frame")
local highlights = require("gg.ui.highlights")
local hint = require("gg.ui.lib.hint")
local keymap = require("gg.ui.lib.keymap")
local store = require("gg.ui.runtime.store")
local streams = require("gg.ui.components.streams")

local M = {}

---@class gg.ui.Surface where a view draws
---@field list gg.ui.ListBuffer the table buffer
---@field scope gg.ui.Scope the screen's
---@field store gg.ui.Store the stack's
---@field active fun(): boolean the table is visible (else nothing is drawn)
---@field width fun(): integer
---@field chrome fun(title: string|gg.ui.Chunk[], footer: string|gg.ui.Chunk[])
---@field overlay fun(lnum: integer|nil, extra?: fun(set: fun(row: integer, col: integer, o: table))) cursor mark and row highlight
---@field counter fun(s: string|nil) the filter's match counter
---@field ctx fun(): gg.ui.DetailCtx what screens opened from here get
---@field close fun()

---@class gg.ui.ListDef
---@field name string "issues"
---@field noun string "Issues": the filter's label
---@field kind? gg.ui.StoreKind what the rows are, for the stack's store
---@field reload_on? string[] kinds of change that make the view load again
---@field row string the field of a row that holds its item ("issue")
---@field id? string the item's identity (default "iid")
---@field states? string[] loaded as parallel streams (`gg.ui.components.streams`)
---@field tabs? string[] the state tabs; the first is shown first
---@field actions gg.ui.Action[]
---@field match_counter? boolean show how many rows match the filter

---@class gg.ui.ListView
---@field def gg.ui.ListDef
---@field name string
---@field shell gg.ui.Picker|nil the picker it lives in
---@field surface gg.ui.Surface
---@field scope gg.ui.Scope
---@field store gg.ui.Store
---@field cfg gg.ui.Config
---@field keys gg.ui.Keymaps
---@field host string|nil
---@field project string|nil
---@field status "idle"|"loading"|"ready"|"error"
---@field err_msg string|nil
---@field items table[]|nil what is loaded (views with a `kind`)
---@field tab string|nil
---@field query string
---@field page integer
---@field pages table[]|nil client-side pages, for views that have them
---@field rendered gg.ui.Rendered|nil what the table shows
---@field selected_id any the selected item's identity
---@field touched boolean the user moved the selection (else it stays on the first row)
---@field closed boolean
local List = {}
List.__index = List

--- A view class for `def`; the caller adds `load`, `output` and its own
--- methods.
---@param def gg.ui.ListDef
---@return table View
function M.define(def)
  local View = setmetatable({ def = def }, List)
  View.__index = View
  return View
end

--- A view of class `View` on `surface`.
---@param View table
---@param surface gg.ui.Surface
---@param fields table cfg, and what the view starts with
---@return gg.ui.ListView
function M.new(View, surface, fields)
  local def = View.def
  local self = setmetatable(vim.tbl_extend("force", {
    name = def.name,
    filetype = "gg_ui_" .. def.name,
    placeholder = "Filter " .. def.noun,
    keys = fields.cfg.keymaps,
    surface = surface,
    store = surface.store,
    list = surface.list,
    status = "idle",
    tab = def.tabs and def.tabs[1] or nil,
    query = "",
    page = 1,
    touched = false,
    closed = false,
    refreshing = false,
  }, fields), View)
  self.scope = surface.scope:child(function()
    self:_draw()
  end)
  if def.states then
    streams.init(self, def.states)
  end
  self.store:subscribe(self.scope, {
    kinds = vim.list_extend({ def.kind }, def.reload_on or {}),
    on_put = def.kind and function(kind, item, key)
      if kind == def.kind then
        self:_take(item, key)
      end
    end or nil,
    on_change = function(kinds)
      for _, kind in ipairs(def.reload_on or {}) do
        if kinds[kind] and self.status ~= "idle" then
          return self:load()
        end
      end
    end,
  })
  return self
end

--- Create a view inside an open picker (not activated).
---@param View table
---@param shell gg.ui.Picker
---@param fields? table
---@return gg.ui.ListView
function M.attach(View, shell, fields)
  local self
  local surface = shell:surface(function()
    return self
  end)
  self = M.new(View, surface, vim.tbl_extend("force", {
    shell = shell,
    cfg = shell.cfg,
    -- the shell's windows and parts
    group = shell.group,
    prompt = shell.prompt,
    filter_float = shell.filter_float,
    table_float = shell.table_float,
    ns = shell.ns,
  }, fields or {}))
  shell:add(self)
  return self
end

---@class gg.ui.OpenOpts
---@field arg? string `[host/]group/project` or a remote URL; default: the git remote
---@field host? string with `project`: open this target directly
---@field project? string
---@field root? string|false with `host` and `project`: the project's local repository; false: not cloned here
---@field stack? gg.ui.Stack open on top of this stack's screens (the dashboard); needs `host` and `project`
---@field cwd? string where to look for the git remote
---@field config? gg.ui.Config for tests; default: the configured UI options
---@field place? gg.ui.Place|"float" default: the option `window`

-- the picker of this project that is open in a window already, on `View`
local function reopen(View, name)
  local at = frame.find(name)
  local shell = at and at.owner
  if not shell or shell.closed then
    return nil
  end
  at:go()
  local view = shell.views[View.def.name]
  if view ~= shell.active then
    view = view or require(require("gg.ui.runtime.picker").MODULES[View.def.name]).attach(shell)
    shell:activate(view)
  end
  return view
end

--- Open a picker on a view. Returns at once; it loads in the background.
--- One that is open in a window already is shown again.
---@param View table
---@param opts? gg.ui.OpenOpts
---@param fields? table
---@return gg.ui.ListView
function M.open(View, opts, fields)
  opts = opts or {}
  highlights.setup()
  local direct = opts.host and opts.project
  local cfg = opts.config or require("gg.ui.config").get()
  if opts.stack then
    local self
    opts.stack:push(function(stack)
      local shell = require("gg.ui.runtime.picker").new({
        cfg = cfg,
        stack = stack,
        filetype = "gg_ui_" .. View.def.name,
        host = opts.host,
        project = opts.project,
        root = opts.root,
      })
      self = M.attach(View, shell, fields)
      return shell.screen
    end)
    if self then
      self.shell:activate(self)
    end
    return self
  end
  local place = opts.place or cfg.window
  local name = "gg://gitlab/" .. (direct and (opts.host .. "/" .. opts.project) or opts.arg or opts.project or opts.cwd or vim.uv.cwd())
  local known = place ~= "float" and reopen(View, name)
  if known then
    return known
  end
  local shell = require("gg.ui.runtime.picker").new({
    cfg = cfg,
    name = name,
    place = place,
    filetype = "gg_ui_" .. View.def.name,
    host = direct and opts.host or nil,
    project = direct and opts.project or nil,
    root = opts.root,
    target_opts = not direct and { arg = opts.arg or opts.project, cwd = opts.cwd } or nil,
  })
  if shell.stack.frame then
    shell.stack.frame.owner = shell
  end
  local self = M.attach(View, shell, fields)
  shell:activate(self)
  return self
end

-- Loading -----------------------------------------------------------------------

--- The view is shown: the first time it starts loading, later it redraws.
function List:activate()
  highlights.setup()
  if self.status ~= "idle" then
    return self:render()
  end
  local shell = self.shell
  if not self.host and shell and shell.host then
    self.host, self.project = shell.host, shell.project
  end
  if self.host then
    self:load()
  else
    self:resolve()
  end
end

--- Find the project the picker is for (the git remote, or the argument it
--- was opened with), then load.
function List:resolve()
  self.status = "loading"
  self:render()
  local shell = self.shell
  self.scope:run("resolve", shell:resolve_target(), function(target, err)
    if err then
      return self:fail(err)
    end
    shell.host, shell.project, shell.root = target.host, target.project, target.root
    self.host, self.project = target.host, target.project
    self:load()
  end)
end

--- Loading failed: the table shows why.
---@param err gg.Error|{ message: string }
function List:fail(err)
  self.status, self.err_msg = "error", err.message or tostring(err)
  self.scope:invalidate()
end

--- (Re)load the view's states in parallel (`def.states`), up to `limit`
--- each. `fetch(state)` gives the arguments of the list call.
---@param fetch fun(state: string, page: { per_page: integer, cursor: string|nil }): gg.Task
function List:load_streams(fetch)
  local kind = self.def.kind
  streams.start(self, {
    limit = self.cfg.limit,
    has_items = self.status == "ready" and self.items ~= nil,
    fetch = function(state, cursor, per_page)
      return fetch(state, { per_page = per_page, cursor = cursor })
    end,
    take = function(items)
      return self.store:put_rows(kind, self.host, items)
    end,
    on_start = function()
      if not self.refreshing then
        self.status, self.items = "loading", nil
      end
      self:render()
    end,
    on_update = function(all)
      self.items, self.status = self:_current_items(all), "ready"
      self.scope:invalidate()
    end,
    on_error = function(err)
      self:fail(err)
    end,
  })
end

-- the newest version of each item, once: an item that changed its state is
-- in two streams until both have been read again
---@private
function List:_current_items(items)
  local out, seen = {}, {}
  for _, item in ipairs(items) do
    local key = store.key(self.def.kind, self.host, item)
    if not key then
      table.insert(out, item)
    elseif not seen[key] then
      seen[key] = true
      table.insert(out, (self.store:get(self.def.kind, self.host, item)) or item)
    end
  end
  return out
end

-- another screen got a newer version of an item
---@private
function List:_take(item, key)
  for i, have in ipairs(self.items or {}) do
    if store.key(self.def.kind, self.host, have) == key then
      self.items[i] = item
      return self.scope:invalidate()
    end
  end
end

-- Drawing -----------------------------------------------------------------------

-- per row: its marks as one comparable string
local function mark_keys(r)
  local out = {}
  for _, m in ipairs(r.marks) do
    out[m.row] = (out[m.row] or "") .. ("%d:%d:%s;"):format(m.col, m.end_col, m.hl)
  end
  return out
end

--- Lines that differ between two renders of the same rows (text or
--- highlights), as 1-based line numbers.
---@param old gg.ui.Rendered
---@param new gg.ui.Rendered
---@param id_of fun(row: table): any a row's identity, nil when it has none
---@return integer[]|nil nil when the rows differ (a full redraw is needed)
function M.changed_lines(old, new, id_of)
  if #old.lines ~= #new.lines or #old.selectable ~= #new.selectable then
    return nil
  end
  if not vim.deep_equal(old.virt_lines or {}, new.virt_lines or {}) then
    return nil
  end
  for i, lnum in ipairs(new.selectable) do
    if old.selectable[i] ~= lnum then
      return nil
    end
    local a, b = id_of(old.rows[lnum]), id_of(new.rows[lnum])
    if a == nil or a ~= b then
      return nil
    end
  end
  local om, nm = mark_keys(old), mark_keys(new)
  local out = {}
  for lnum = 1, #new.lines do
    if old.lines[lnum] ~= new.lines[lnum] or om[lnum - 1] ~= nm[lnum - 1] then
      table.insert(out, lnum)
    end
  end
  return out
end

--- The item of a row, or nil (a message, a border).
---@param row table|nil
---@return table|nil
function List:item_of(row)
  return row and row[self.def.row] or nil
end

---@private
function List:_id_of(row)
  local item = self:item_of(row)
  return item and item[self.def.id or "iid"]
end

--- Draw the whole table now; the selection follows its item. Nothing
--- happens while the table is not visible.
function List:render()
  self._full = true
  self.scope:redraw()
end

---@private
function List:_draw()
  if self.closed or not self.surface.active() then
    return
  end
  local full = self._full or not self.rendered
  self._full = false
  -- nothing chosen yet: stay on the first row while pages arrive
  local id, row = self.selected_id, self.sel_row
  if not self.touched then
    self.selected_id, self.sel_row = nil, nil
  end
  local old, new = self.rendered, self:output()
  self.rendered = new
  local lnums = not full and M.changed_lines(old, new, function(r)
    return self:_id_of(r)
  end) or nil
  if lnums then
    self.selected_id, self.sel_row = id, row
    if #lnums > 0 then
      self.list:patch(new, lnums)
      self:overlay(self.list:current())
    end
  else
    self.list:set(new)
    self:_reselect(new)
  end
  self.surface.counter(self:counter())
  self:chrome()
  self:drawn()
end

-- the cursor on the selected item, else on the nearest line
---@private
function List:_reselect(r)
  local target
  if self.selected_id ~= nil then
    for _, lnum in ipairs(r.selectable) do
      if self:_id_of(r.rows[lnum]) == self.selected_id then
        target = lnum
        break
      end
    end
  end
  self._rendering = true
  self.list:select(target or self.sel_row)
  self._rendering = false
end

--- What the view does after each draw (e.g. fetch the cells still missing).
function List:drawn() end

--- The filter's match counter, or nil.
---@return string|nil
function List:counter()
  return nil
end

--- Set the table's title and footer.
function List:chrome()
  if self.surface.active() then
    self.surface.chrome(self:title(), self:footer())
  end
end

--- The table's title.
---@return string
function List:title()
  if self.refreshing then
    return " Table · refreshing… "
  end
  if self.loading_more then
    return (" Table · loading… %d "):format(#(self.items or {}))
  end
  if self.status == "ready" then
    for _, s in ipairs(self.def.states or {}) do
      if self.pending[s] then
        return (" Table · loading… %d "):format(self.loaded)
      end
    end
  end
  return " Table "
end

--- The table's footer: the hints of the actions that apply.
---@return string|gg.ui.Chunk[]
function List:footer()
  local hints = actions.hints(self.def.actions, self, self.keys)
  local help = keymap.first(self.keys.help)
  if help and #hints > 0 then
    table.insert(hints, { key = help, desc = "Help" })
  end
  return #hints > 0 and hint.chunks(hint.fit(hints, self.surface.width())) or " "
end

--- Mark line `lnum` as the selected one (nil: none).
---@param lnum integer|nil
function List:overlay(lnum)
  self.surface.overlay(lnum)
end

-- What the user does --------------------------------------------------------------

--- The view's own keys, for the shell to map (it has the shared ones).
---@return gg.ui.ActionSet
function List:key_set()
  return { list = self.def.actions, view = self }
end

--- The row under the cursor and its line.
---@return table|nil row
---@return integer|nil lnum
function List:current()
  local lnum = self.list:current()
  return lnum and self.rendered and self.rendered.rows[lnum] or nil, lnum
end

--- The item under the cursor.
---@return table|nil
function List:selected()
  return self:item_of((self:current()))
end

--- The cursor moved to `lnum` (called by the surface).
---@param lnum integer|nil
function List:on_select(lnum)
  local r = self.rendered
  local id = r and lnum and self:_id_of(r.rows[lnum]) or nil
  if id ~= nil then
    self.selected_id, self.sel_row = id, lnum
    if not self._rendering then
      self.touched = true
    end
  end
  self:overlay(id ~= nil and lnum or nil)
end

--- Set the filter query and redraw.
---@param s string
function List:set_query(s)
  if self.closed or s == self.query then
    return
  end
  self.query = s
  self:render()
end

--- Switch to the next (1) or previous (-1) state tab, wrapping around.
---@param dir integer
function List:switch_tab(dir)
  local tabs = self.def.tabs
  if not tabs then
    return
  end
  local idx = 1
  for i, t in ipairs(tabs) do
    if t == self.tab then
      idx = i
    end
  end
  self.tab = tabs[(idx - 1 + dir) % #tabs + 1]
  self:render()
end

--- Next page, wrapping to the first.
function List:next_page()
  if not self.pages or #self.pages <= 1 then
    return
  end
  self.page = self.page % #self.pages + 1
  self.selected_id, self.sel_row = nil, nil
  self.touched = true
  self:render()
end

--- The hint of `next_page`: "Page 1/3", or nil with a single page.
---@return string|nil
function List:page_hint()
  local n = self.pages and #self.pages or 1
  return n > 1 and ("Page %d/%d"):format(self.page, n) or nil
end

--- Close the picker (or the screen the table is in).
function List:close()
  self.surface.close()
end

--- The picker closed: everything the view started ends.
function List:teardown()
  if self.closed then
    return
  end
  self.closed = true
  self.scope:close()
end

return M
