--- What the user can do in a view, as data: a list of actions, each with its
--- key, its hint and the function it runs. The keymaps, the hints in the
--- footer, the menus and the help come from the same list, so they cannot
--- disagree. Pure.
---
--- Keys are always named by their option (`keymaps.<key>`), never written
--- out, so what the user configured applies everywhere.
---
--- Actions that belong together have a `menu` ("Rebase"). When the key of
--- such an action has two steps ("rw"), its first key opens the menu and the
--- second one picks from it; the footer shows the menu once ("[r]
--- Rebase…"). Configured to a single key ("w") the action is direct again.
local keymap = require("gg.ui.lib.keymap")

local M = {}

---@class gg.ui.Action
---@field key string|string[] keymap option, e.g. "inspect_mr" (a list: the hint shows them as "h/l"); with `lhs`, only its name
---@field lhs? string a fixed key without an option (e.g. "V"); without `run` it is only hinted
---@field desc string what the key does (the keymap's description, the help)
---@field menu? string the menu it belongs to when its key has two steps
---@field section? string where the help lists it (default: its menu, or "Keys")
---@field hint? string|fun(view: any, where: any): string|nil the label in the footer and the menu; nil: no hint
---@field when? fun(view: any, where: any): boolean may it run now? Else its key does nothing and there is no hint
---@field run? fun(view: any) nil: only a hint
---@field visual? fun(view: any, first: integer, last: integer) in visual mode, on the selected lines
---@field visual_desc? string the keymap's description in visual mode (default `desc`)
---@field tab? string only in this tab of a detail view
---@field quiet? boolean not in the footer, whatever its `hint` (which the menu shows)
---@field hide? boolean where it does not apply its menu leaves it out, instead of showing it dimmed (its key still says why)

---@class gg.ui.ActionSet a list with the view its actions work on
---@field list gg.ui.Action[]
---@field view any
---@field where? fun(): any what the cursor is on, for `when` and `hint`

---@class gg.ui.MenuEntry
---@field key string as shown: "w", "h/l"
---@field desc string
---@field enabled boolean it does something where the cursor is
---@field hidden? boolean not drawn: it does not apply (its key still works)
---@field keys { [1]: string, [2]: fun() }[] what to press in the menu, and what it runs

---@class gg.ui.MenuSection
---@field title string|nil
---@field entries gg.ui.MenuEntry[]

local function names(a)
  return type(a.key) == "table" and a.key or { a.key }
end

-- every key of `a` with the number of its option
local function bound(a, keys)
  if a.lhs then
    return { { 1, a.lhs } }
  end
  local out = {}
  for i, name in ipairs(names(a)) do
    for _, lhs in ipairs(keymap.list(keys[name])) do
      table.insert(out, { i, lhs, name })
    end
  end
  return out
end

local function allowed(a, view, where)
  return not a.when or (a.when(view, where) and true or false)
end

-- keys that Vim starts its own commands with: never a menu's ("gc" set by
-- the user is that key, and `gg` still works)
local VIM_PREFIX = { g = true, z = true, ["["] = true, ["]"] = true }

-- the menu key and the key in the menu of `lhs`, when `a` is in one
local function grouped(a, lhs)
  if not a.menu then
    return nil, nil
  end
  local prefix, key = keymap.split(lhs)
  if prefix and VIM_PREFIX[prefix] then
    return nil, nil
  end
  return prefix, key
end

local function hint_of(a, view, where)
  if type(a.hint) == "function" then
    return a.hint(view, where)
  end
  return a.hint --[[@as string|nil]]
end

-- `a` as a function for key number `i`; in visual mode it takes the lines
local function runner(a, view, i, visual)
  return function(first, last)
    if allowed(a, view) then
      if visual then
        return a.visual(view, first, last)
      end
      a.run(view, i)
    end
  end
end

---@class gg.ui.ActionMap
---@field lhs string
---@field fn fun(first?: integer, last?: integer)
---@field desc string
---@field visual boolean
---@field tab string|nil
---@field name string|nil the keymap option (nil: a menu's key)

--- The keymaps of `list` for `view`: every key with what it runs. An action
--- with several keys passes the key's number to `run`. A menu is one key,
--- which calls `open(prefix, first, last)`.
---@param list gg.ui.Action[]
---@param view any
---@param keys gg.ui.Keymaps
---@param open? fun(prefix: string, first?: integer, last?: integer)
---@return gg.ui.ActionMap[]
function M.maps(list, view, keys, open)
  local out, menus = {}, {}
  local function menu(prefix, a, visual)
    local id = ("%s|%s|%s"):format(prefix, visual and "x" or "n", a.tab or "")
    if not menus[id] and open then
      menus[id] = true
      table.insert(out, {
        lhs = prefix,
        desc = a.menu .. "…",
        visual = visual,
        tab = a.tab,
        fn = function(first, last)
          open(prefix, first, last)
        end,
      })
    end
  end
  for _, a in ipairs(list) do
    for _, b in ipairs(bound(a, keys)) do
      local i, lhs, name = unpack(b)
      local prefix = grouped(a, lhs)
      for _, visual in ipairs({ false, true }) do
        if visual and a.visual or not visual and a.run then
          if prefix then
            menu(prefix, a, visual)
          else
            table.insert(out, {
              lhs = lhs,
              name = name,
              desc = visual and a.visual_desc or a.desc,
              visual = visual,
              tab = a.tab,
              fn = runner(a, view, i, visual),
            })
          end
        end
      end
    end
  end
  return out
end

--- The key an action is shown with: "i", or "h/l" for one with two keys.
---@param a gg.ui.Action
---@param keys gg.ui.Keymaps
---@return string|nil
function M.key(a, keys)
  if a.lhs then
    return a.lhs
  end
  local shown = {}
  for _, name in ipairs(names(a)) do
    table.insert(shown, keymap.first(keys[name]))
  end
  return #shown > 0 and table.concat(shown, "/") or nil
end

-- the hint of `a` with `label`: its key, or its menu's
local function as_hint(a, keys, label)
  local key = M.key(a, keys)
  if not key then
    return nil
  end
  local prefix = not a.lhs and grouped(a, key) or nil
  if prefix then
    return { key = prefix, desc = a.menu .. "…", menu = true }
  end
  return { key = key, desc = label }
end

-- add `h` unless its menu is there already
local function add(out, h)
  if not h then
    return
  end
  for _, x in ipairs(out) do
    if h.menu and x.menu and x.key == h.key then
      return
    end
  end
  table.insert(out, h)
end

local function plain(hints)
  return vim.tbl_map(function(h)
    return { key = h.key, desc = h.desc }
  end, hints)
end

--- The hints of the actions that apply now, in the list's order; those whose
--- key is switched off are left out. A menu is one hint, where its first
--- action that applies is.
---@param list gg.ui.Action[]
---@param view any
---@param keys gg.ui.Keymaps
---@param where? any passed to `when` and `hint`: e.g. the kind of row under the cursor
---@param tab? string only the actions of this tab (and those of every tab)
---@return gg.ui.Hint[]
function M.hints(list, view, keys, where, tab)
  local out = {}
  local function take(own)
    for _, a in ipairs(list) do
      if a.hint and not a.quiet and (a.tab ~= nil) == own and (tab == nil or not own or a.tab == tab) and allowed(a, view, where) then
        local label = hint_of(a, view, where)
        if label then
          add(out, as_hint(a, keys, label))
        end
      end
    end
  end
  take(true) -- what this tab is about comes first
  take(false)
  return plain(out)
end

--- Hints for a footer whose keys and order depend on what the cursor is on:
--- `wanted` lists { key option or fixed key, label }, looked up in `list`,
--- so no hint can name a key that does nothing. Raises for one that is not
--- there: that is a mistake in the view, not something the user did.
---@param list gg.ui.Action[]
---@param keys gg.ui.Keymaps
---@param wanted { [1]: string, [2]: string, full?: boolean }[] `full`: a menu's action by itself ("[cc] Continue"), not its menu
---@return gg.ui.Hint[]
function M.pick(list, keys, wanted)
  local by = {}
  for _, a in ipairs(list) do
    for _, name in ipairs(a.lhs and { a.lhs } or names(a)) do
      by[name] = by[name] or a
    end
  end
  local out = {}
  for _, w in ipairs(wanted) do
    local a = by[w[1]] or error(("no action for the hint %q (%s)"):format(w[2], w[1]))
    local one = a.lhs and a or { key = w[1], menu = not w.full and a.menu or nil }
    add(out, as_hint(one, keys, w[2]))
  end
  return plain(out)
end

-- Menus and help ------------------------------------------------------------------

-- the actions of `sets` in tab `tab`, with where the cursor is
local function each(sets, tab, fn)
  for _, set in ipairs(sets) do
    local where = set.where and set.where() or nil
    for _, a in ipairs(set.list) do
      if not a.tab or not tab or a.tab == tab then
        fn(a, set.view, where)
      end
    end
  end
end

--- The menu behind key `prefix`: its title and what is in it. With `first`
--- and `last` the menu of visual mode: what works on the selected lines.
---@param sets gg.ui.ActionSet[]
---@param keys gg.ui.Keymaps
---@param prefix string
---@param opts? { tab?: string, first?: integer, last?: integer }
---@return string title
---@return gg.ui.MenuEntry[]
function M.menu(sets, keys, prefix, opts)
  opts = opts or {}
  local titles, out = {}, {}
  local visual = opts.first ~= nil
  each(sets, opts.tab, function(a, view, where)
    if not (visual and a.visual or not visual and a.run) then
      return
    end
    for _, b in ipairs(bound(a, keys)) do
      local p, key = grouped(a, b[2])
      if p == prefix then
        local label = hint_of(a, view, where)
        local run = runner(a, view, b[1], visual)
        local enabled = visual or (allowed(a, view, where) and (a.hint == nil or label ~= nil))
        local hidden = a.hide and not enabled or nil
        if not hidden and not vim.tbl_contains(titles, a.menu) then
          table.insert(titles, a.menu)
        end
        table.insert(out, {
          key = key,
          desc = label or a.desc,
          enabled = enabled,
          hidden = hidden,
          keys = { { key, function()
            run(opts.first, opts.last)
          end } },
        })
      end
    end
  end)
  return #titles > 0 and table.concat(titles, " · ") or prefix, out
end

--- Is `prefix` the key of a menu?
---@param sets gg.ui.ActionSet[]
---@param keys gg.ui.Keymaps
---@param prefix string
---@return boolean
function M.is_menu(sets, keys, prefix)
  local _, entries = M.menu(sets, keys, prefix)
  return #entries > 0
end

--- Every key of a screen, for the help: the direct ones, then each menu,
--- then those every screen has (`section`). `sets` are in the order they were
--- mapped: a key two actions want belongs to the later one, and the earlier
--- is listed with its next key.
---@param sets gg.ui.ActionSet[]
---@param keys gg.ui.Keymaps
---@param opts? { tab?: string }
---@return gg.ui.MenuSection[]
function M.help(sets, keys, opts)
  local order, by = {}, {}
  local function section(name)
    if not by[name] then
      by[name] = { title = name, entries = {} }
      table.insert(order, by[name])
    end
    return by[name].entries
  end
  section("Keys")
  local last, owner = {}, {}
  each(sets, opts and opts.tab, function(a)
    for _, b in ipairs(a.run and bound(a, keys) or {}) do
      owner[b[2]] = a
    end
  end)
  each(sets, opts and opts.tab, function(a, view, where)
    if not a.run and not a.visual and not a.lhs then
      return -- only a hint: the action itself is listed
    end
    local press, menu, shown = {}, nil, {}
    for _, b in ipairs(bound(a, keys)) do
      local i, lhs = b[1], b[2]
      if not a.run or owner[lhs] == a then
        menu = menu or (grouped(a, lhs) and a.menu or nil)
        shown[i] = shown[i] or lhs
        if a.run then
          table.insert(press, { lhs, runner(a, view, i, false) })
        end
      end
    end
    -- the first key of each option: "i", "h/l"
    local first = {}
    for i = 1, #names(a) do
      table.insert(first, shown[i])
    end
    if a.lhs then
      first = { a.lhs }
    end
    if #first == 0 then
      return
    end
    local entry = {
      key = table.concat(first, "/"),
      desc = a.desc .. (a.visual and not a.run and " (visual mode)" or ""),
      enabled = allowed(a, view, where),
      keys = press,
    }
    if a.section then
      table.insert(last, { a.section, entry })
    else
      table.insert(section(menu or "Keys"), entry)
    end
  end)
  for _, x in ipairs(last) do
    table.insert(section(x[1]), x[2])
  end
  return vim.tbl_filter(function(s)
    return #s.entries > 0
  end, order)
end

return M
