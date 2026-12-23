--- What the user can do in a view, as data: a list of actions, each with its
--- key, its hint and the function it runs. The keymaps and the hints in the
--- footer come from the same list, so they cannot disagree. Pure.
---
--- Keys are always named by their option (`keymaps.<key>`), never written
--- out, so what the user configured applies everywhere.
local keymap = require("gg.ui.lib.keymap")

local M = {}

---@class gg.ui.Action
---@field key string|string[] keymap option, e.g. "inspect_mr" (a list: the hint shows them as "h/l"); with `lhs`, only its name
---@field lhs? string a fixed key without an option (e.g. "V"); never mapped, only hinted
---@field desc string what the key does (the keymap's description)
---@field hint? string|fun(view: any, where: any): string|nil the label in the footer; nil: no hint
---@field when? fun(view: any, where: any): boolean may it run now? Else its key does nothing and there is no hint
---@field run? fun(view: any) nil: only a hint
---@field visual? fun(view: any, first: integer, last: integer) in visual mode, on the selected lines
---@field visual_desc? string the keymap's description in visual mode (default `desc`)
---@field tab? string only in this tab of a detail view

local function names(a)
  return type(a.key) == "table" and a.key or { a.key }
end

local function allowed(a, view, where)
  return not a.when or (a.when(view, where) and true or false)
end

--- The keymaps of `list` for `view`: every key with what it runs. An action
--- with several keys passes the key's number to `run`.
---@param list gg.ui.Action[]
---@param view any
---@param keys gg.ui.Keymaps
---@return { lhs: string, fn: fun(), desc: string, visual: boolean, tab: string|nil, name: string }[]
function M.maps(list, view, keys)
  local out = {}
  for _, a in ipairs(list) do
    if not a.lhs then
      for i, name in ipairs(names(a)) do
        for _, lhs in ipairs(keymap.list(keys[name])) do
          if a.run then
            table.insert(out, { lhs = lhs, name = name, desc = a.desc, visual = false, tab = a.tab, fn = function()
              if allowed(a, view) then
                a.run(view, i)
              end
            end })
          end
          if a.visual then
            table.insert(out, { lhs = lhs, name = name, desc = a.visual_desc or a.desc, visual = true, tab = a.tab, fn = function(first, last)
              if allowed(a, view) then
                a.visual(view, first, last)
              end
            end })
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

--- The hints of the actions that apply now, in the list's order; those whose
--- key is switched off are left out.
---@param list gg.ui.Action[]
---@param view any
---@param keys gg.ui.Keymaps
---@param where? any passed to `when` and `hint`: e.g. the kind of row under the cursor
---@param tab? string only the actions of this tab (and those of every tab)
---@return gg.ui.Hint[]
function M.hints(list, view, keys, where, tab)
  local out = {}
  for _, a in ipairs(list) do
    if a.hint and (tab == nil or a.tab == nil or a.tab == tab) and allowed(a, view, where) then
      local desc = a.hint
      if type(desc) == "function" then
        desc = desc(view, where)
      end
      local key = desc and M.key(a, keys)
      if key then
        table.insert(out, { key = key, desc = desc })
      end
    end
  end
  return out
end

--- Hints for a footer whose keys and order depend on what the cursor is on:
--- `wanted` lists { key option or fixed key, label }, looked up in `list`,
--- so no hint can name a key that does nothing. Raises for one that is not
--- there: that is a mistake in the view, not something the user did.
---@param list gg.ui.Action[]
---@param keys gg.ui.Keymaps
---@param wanted { [1]: string, [2]: string }[]
---@return gg.ui.Hint[]
function M.pick(list, keys, wanted)
  local by = {}
  for _, a in ipairs(list) do
    if a.lhs then
      by[a.lhs] = a
    else
      for _, name in ipairs(names(a)) do
        by[name] = a
      end
    end
  end
  local out = {}
  for _, w in ipairs(wanted) do
    local a = by[w[1]] or error(("no action for the hint %q (%s)"):format(w[2], w[1]))
    local key = a.lhs or keymap.first(keys[w[1]])
    if key then
      table.insert(out, { key = key, desc = w[2] })
    end
  end
  return out
end

return M
