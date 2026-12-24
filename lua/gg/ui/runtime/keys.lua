--- The keys of a screen, from its actions (`gg.ui.runtime.actions`): maps
--- them in a buffer, opens the menu of a two-step key and the help.
local actions = require("gg.ui.runtime.actions")
local keymap = require("gg.ui.lib.keymap")
local menu = require("gg.ui.components.menu")

local M = {}

---@class gg.ui.KeyContext what the keys of a buffer need
---@field keys gg.ui.Keymaps
---@field sets fun(): gg.ui.ActionSet[] every list that has keys here (for the menus and the help)
---@field title string|fun(): string the screen's name, for the help
---@field tab? fun(): string|nil
---@field area? fun(): gg.ui.Area where the screen is

local function tab_of(ctx)
  return ctx.tab and ctx.tab() or nil
end

--- Open the menu behind `prefix`; with `first` and `last` for those lines.
---@param ctx gg.ui.KeyContext
---@param prefix string
---@param first? integer
---@param last? integer
function M.menu(ctx, prefix, first, last)
  local title, entries = actions.menu(ctx.sets(), ctx.keys, prefix, { tab = tab_of(ctx), first = first, last = last })
  menu.open({ title = title, sections = { { entries = entries } }, area = ctx.area and ctx.area() or nil })
end

--- Open the help: every key of the screen; pressing one runs it, a menu's
--- key opens the menu.
---@param ctx gg.ui.KeyContext
function M.help(ctx)
  local sections = actions.help(ctx.sets(), ctx.keys, { tab = tab_of(ctx) })
  -- in the help a menu's key opens the menu, as it does outside
  for _, s in ipairs(sections) do
    for _, e in ipairs(s.entries) do
      for i, k in ipairs(e.keys) do
        local prefix = keymap.split(k[1])
        if prefix and actions.is_menu(ctx.sets(), ctx.keys, prefix) then
          e.keys[i] = { prefix, function()
            M.menu(ctx, prefix)
          end }
        end
      end
    end
  end
  local title = type(ctx.title) == "function" and ctx.title() or ctx.title
  menu.open({ title = "Help · " .. title, sections = sections, area = ctx.area and ctx.area() or nil, centered = true })
end

--- Map `fn(first, last)` on visual mode's `lhs`: back to Normal mode, then
--- run on the selected lines.
---@param buf integer
---@param lhs string
---@param fn fun(first: integer, last: integer)
---@param desc string
function M.visual(buf, lhs, fn, desc)
  vim.keymap.set("x", lhs, function()
    local first, last = vim.fn.line("v"), vim.fn.line(".")
    -- (not with feedkeys: that would run, and lose, what is typed already)
    vim.cmd("normal! \27")
    fn(math.min(first, last), math.max(first, last))
  end, { buffer = buf, nowait = true, silent = true, desc = desc })
end

--- The keymaps of a list, the menus' keys included.
---@param ctx gg.ui.KeyContext
---@param list gg.ui.Action[]
---@param view any
---@return gg.ui.ActionMap[]
function M.maps(ctx, list, view)
  return actions.maps(list, view, ctx.keys, function(prefix, first, last)
    M.menu(ctx, prefix, first, last)
  end)
end

--- Map the keys of `list` in `buf`; returns what was mapped in Normal mode.
---@param ctx gg.ui.KeyContext
---@param buf integer
---@param list gg.ui.Action[]
---@param view any
---@return string[] lhs
function M.bind(ctx, buf, list, view)
  local out = {}
  for _, m in ipairs(M.maps(ctx, list, view)) do
    if m.visual then
      M.visual(buf, m.lhs, m.fn, m.desc)
    else
      vim.keymap.set("n", m.lhs, function()
        m.fn()
      end, { buffer = buf, nowait = true, silent = true, desc = m.desc })
      table.insert(out, m.lhs)
    end
  end
  return out
end

--- Map the keys of `sets` in a buffer the user edits (a file shown in a
--- screen), through `map(lhs, fn, desc)`: Normal mode only, and the help only
--- under a longer key ("g?"), for "?" searches there.
---@param ctx gg.ui.KeyContext
---@param map fun(lhs: string, fn: fun(), desc: string)
function M.bind_file(ctx, map)
  for _, set in ipairs(ctx.sets()) do
    for _, m in ipairs(M.maps(ctx, set.list, set.view)) do
      if not m.visual and not (m.name == "help" and #m.lhs == 1) then
        map(m.lhs, function()
          m.fn()
        end, m.desc)
      end
    end
  end
end

--- The action that opens the help, for the lists every screen has.
---@param ctx fun(view: any): gg.ui.KeyContext
---@return gg.ui.Action
function M.help_action(ctx)
  return {
    key = "help",
    desc = "This help",
    section = "Screen",
    run = function(v)
      M.help(ctx(v))
    end,
  }
end

return M
