--- Hiding the cursor in a box that draws its own mark (a table, the
--- dashboard's tiles): 'guicursor' with a group that is fully see-through.
local M = {}

---@class gg.ui.Cursor
---@field private _saved string|nil the user's 'guicursor' while the cursor is hidden
local Cursor = {}
Cursor.__index = Cursor

--- The cursor of one box; shown until it is hidden.
---@return gg.ui.Cursor
function M.new()
  return setmetatable({}, Cursor)
end

--- Hide the cursor in Normal and Visual mode, or give back the user's.
---@param hide boolean
function Cursor:hide(hide)
  if hide and not self._saved then
    self._saved = vim.o.guicursor
    local base = self._saved ~= "" and (self._saved .. ",") or ""
    vim.o.guicursor = base .. "n-v-ve:GitlabHiddenCursor"
  elseif not hide and self._saved then
    vim.o.guicursor = self._saved
    self._saved = nil
  end
end

return M
