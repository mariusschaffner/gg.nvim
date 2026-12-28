--- A menu of keys: a box over the bottom of the screen that lists what the
--- next key does. The second step of a two-step key ("r", then "w"), the
--- help and the actions of an item are such menus.
---
--- Nothing waits for the key: the menu is a window with its own keymaps, so
--- the screen under it goes on, and two keys typed quickly work like one.
--- `<Esc>`, `q` or leaving it closes it. One menu is open at a time.
local float = require("gg.ui.components.float")
local float_group = require("gg.ui.components.float_group")
local layout = require("gg.ui.components.layout")
local menu_lib = require("gg.ui.lib.menu")

local M = {}

M.ZINDEX = 120
M.MIN_WIDTH = 30

---@class gg.ui.MenuOpts
---@field title string
---@field sections gg.ui.MenuSection[]
---@field area? gg.ui.Area where the screen is (default: the editor)
---@field centered? boolean in the middle instead of at the bottom

-- the menu that is open
local current

--- The open menu: its window, title and sections; nil without one.
---@return { win: integer, buf: integer, title: string, sections: gg.ui.MenuSection[] }|nil
function M.current()
  return current
end

-- close `menu` and go back to the window it was opened from
local function close(menu)
  if menu.closed then
    return
  end
  menu.closed = true
  if current == menu then
    current = nil
  end
  float.close(menu.float)
  if vim.api.nvim_win_is_valid(menu.from) and not menu.left then
    vim.api.nvim_set_current_win(menu.from)
  end
  menu.release()
end

--- Close the open menu, if there is one.
function M.close()
  if current then
    close(current)
  end
end

--- Open a menu. Does nothing when there is nothing in it.
---@param opts gg.ui.MenuOpts
function M.open(opts)
  M.close()
  local count, drawn = 0, {}
  for _, s in ipairs(opts.sections) do
    local shown = vim.tbl_filter(function(entry)
      return not entry.hidden
    end, s.entries)
    count = count + #shown
    table.insert(drawn, { title = s.title, entries = shown })
  end
  if count == 0 then
    vim.notify("gg.ui: no actions available", vim.log.levels.INFO)
    return
  end
  local e = layout.editor()
  local area = opts.area or { row = 0, col = 0, columns = e.columns, lines = e.lines }
  local d, used
  if opts.centered then
    d, used = menu_lib.render_help(drawn, area.columns - 4, area.lines - 2)
  else
    d, used = menu_lib.render(drawn, area.columns - 4)
  end
  local width = math.min(math.max(used, M.MIN_WIDTH, vim.fn.strdisplaywidth(opts.title) + 4), area.columns - 2)
  local height = math.max(1, math.min(#d.lines, area.lines - 2))
  local row = area.row + area.lines - height - 2
  if opts.centered then
    row = area.row + math.floor((area.lines - height - 2) / 2)
  end
  local menu = { title = opts.title, sections = opts.sections, from = vim.api.nvim_get_current_win(), release = float_group.hold() }
  local f = float.open({
    rect = { row = math.max(0, row), col = area.col + math.max(0, math.floor((area.columns - width - 2) / 2)), width = width, height = height },
    title = { { (" %s "):format(opts.title), "GitlabPickerTitle" } },
    enter = true,
    filetype = "gg_ui_menu",
    zindex = M.ZINDEX,
    win_opts = { wrap = false, winhighlight = "FloatBorder:GitlabPickerBorderActive,FloatTitle:GitlabPickerTitle" },
  })
  menu.float, menu.win, menu.buf = f, f.win, f.buf
  current = menu
  float.write(f.buf, d)
  local function map(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = f.buf, nowait = true, silent = true })
  end
  local function dismiss()
    close(menu)
  end
  map("<Esc>", dismiss)
  map("<C-c>", dismiss)
  map("q", dismiss)
  -- what the entries say wins over the ways out; the first of a key counts
  local taken = {}
  for _, s in ipairs(opts.sections) do
    for _, entry in ipairs(s.entries) do
      for _, k in ipairs(entry.keys) do
        if not taken[k[1]] then
          taken[k[1]] = true
          map(k[1], function()
            close(menu)
            k[2]()
          end)
        end
      end
    end
  end
  vim.api.nvim_create_autocmd("WinLeave", {
    buffer = f.buf,
    once = true,
    callback = function()
      if not menu.closed then
        -- the user went elsewhere: stay there
        menu.left = true
        vim.schedule(function()
          close(menu)
        end)
      end
    end,
  })
end

return M
