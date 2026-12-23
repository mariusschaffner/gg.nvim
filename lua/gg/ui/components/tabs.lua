--- A tabs line: " Open 9 " (active) followed by the other tabs, and the tab
--- bar in a window's title. Pure.
local M = {}

M.TAB_SEP = "·" -- between the tab titles

---@class gg.ui.TabItem
---@field key string
---@field label string
---@field count? integer|string nil shows "…" (loading)

--- Segments `{ text, hl }` for a tabs line. Every tab has `pad` spaces of
--- padding on each side (default 1), and tabs are one space apart.
---@param tabs gg.ui.TabItem[]
---@param active string key of the active tab
---@param opts? { hl?: string, active_hl?: string, pad?: integer }
---@return { [1]: string, [2]: string|nil }[]
function M.segments(tabs, active, opts)
  opts = opts or {}
  local out = {}
  local pad = string.rep(" ", opts.pad or 1)
  for i, t in ipairs(tabs) do
    if i > 1 then
      table.insert(out, { " ", nil })
    end
    local count = t.count == nil and "…" or tostring(t.count)
    local hl = t.key == active and (opts.active_hl or "GitlabTabActive") or (opts.hl or "GitlabTab")
    table.insert(out, { pad .. t.label .. " " .. count .. pad, hl })
  end
  return out
end

---@class gg.ui.TabSpec
---@field key string
---@field label string
---@field count? integer|string

--- Tab bar chunks for a window title: " Description · Activity 12 ",
--- starting right after the border's corner like " Table " in the picker.
--- The active tab in the picker's title colour, the others gray (no
--- background), a gray `TAB_SEP` between them.
---@param tabs gg.ui.TabSpec[]
---@param active string
---@return gg.ui.Chunk[]
function M.title(tabs, active)
  local out = {}
  for i, t in ipairs(tabs) do
    if i > 1 then
      table.insert(out, { M.TAB_SEP, "GitlabDetailTab" })
    end
    local label = t.count ~= nil and ("%s %s"):format(t.label, tostring(t.count)) or t.label
    table.insert(out, { " " .. label .. " ", t.key == active and "GitlabDetailTabActive" or "GitlabDetailTab" })
  end
  return out
end

return M
