-- Driving a menu of keys (`gg.ui.components.menu`) in tests.
local menu = require("gg.ui.components.menu")

local M = {}

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function entries()
  local open = assert(menu.current(), "no menu is open")
  local out = {}
  for _, s in ipairs(open.sections) do
    vim.list_extend(out, s.entries)
  end
  return out
end

--- What the open menu offers, as "<key> <label>"; `enabled`: only what
--- works where the cursor is.
---@param enabled? boolean
---@return string[]
function M.offered(enabled)
  local out = {}
  for _, e in ipairs(entries()) do
    if not e.hidden and (not enabled or e.enabled) then
      table.insert(out, e.key .. " " .. e.desc)
    end
  end
  return out
end

--- Press the key of the entry `label`.
---@param label string
function M.choose(label)
  for _, e in ipairs(entries()) do
    if e.desc == label then
      return keys(e.keys[1][1])
    end
  end
  error(("not offered: %s (%s)"):format(label, table.concat(M.offered(), " | ")))
end

return M
