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

--- The keys of an lhs one by one: "rw" -> { "r", "w" }, "<C-w>j" ->
--- { "<C-w>", "j" }.
---@param lhs string
---@return string[]
function M.tokens(lhs)
  local out, i = {}, 1
  while i <= #lhs do
    local special = lhs:match("^<[%w%-_@|\\]+>", i) or lhs:match("^<[%a]%-.>", i)
    local token = special or lhs:match("^[%z\1-\127\194-\244][\128-\191]*", i) or lhs:sub(i, i)
    table.insert(out, token)
    i = i + #token
  end
  return out
end

--- An lhs as the key of a menu and the key in it: "rw" -> "r", "w"; nil for
--- a single key.
---@param lhs string
---@return string|nil prefix
---@return string|nil rest
function M.split(lhs)
  local t = M.tokens(lhs)
  if #t < 2 then
    return nil, nil
  end
  return t[1], table.concat(t, "", 2)
end

return M
