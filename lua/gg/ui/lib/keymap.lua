--- Keymap options: a key, a list of keys, or false (off). Pure.
local M = {}

--- Every lhs of a keymap option.
---@param k gg.ui.Keymap|nil
---@return string[]
function M.list(k)
  if not k then
    return {}
  end
  if type(k) == "table" then
    return k
  end
  return { k }
end

--- The key shown in hints for a keymap option (its first lhs).
---@param k gg.ui.Keymap|nil
---@return string|nil
function M.first(k)
  return M.list(k)[1]
end

return M
