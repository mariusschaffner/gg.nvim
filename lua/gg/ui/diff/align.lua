--- The rows of the merge layout: each side (ours, theirs, the base) laid
--- out level with the result. Pure (`vim.diff` is a function of its input).
---
--- A side's lines are matched to the result's lines: lines outside the
--- conflicts to the same lines, a conflict's lines to that side's part
--- between the markers, and a changed line to the line it replaces. Every
--- side gets the same rows: one per result line, plus filler rows where a
--- side has lines the result does not; the result shows those as virtual
--- lines (`above`), so every box scrolls row for row.
---
---   result line   ours row      theirs row
---   1             1  a          1  a
---   (virtual)     2  x          ┄  filler
---   2             3  b          2  b
local conflict = require("gg.ui.diff.conflict")

local M = {}

local diff = (vim.text and vim.text.diff) or vim.diff

---@class gg.ui.diff.AlignRow
---@field line integer|nil the side's line; nil: a filler
---@field result integer|nil the result line it is level with; nil: facing a virtual line
---@field region integer|nil the conflict it belongs to

---@class gg.ui.diff.Layout
---@field rows table<string, gg.ui.diff.AlignRow[]> by side name; every side has the same number of rows
---@field above table<integer, integer> result line -> virtual lines above it (`#result + 1`: below the last)
---@field row_of integer[] result line -> its row
---@field result_of table<integer, integer> row -> result line (absent for rows facing virtual lines)

local function text(lines)
  if #lines == 0 then
    return ""
  end
  return table.concat(lines, "\n") .. "\n"
end

--- The hunks between two lists of lines: `{ a, ca, b, cb }` like
--- `vim.diff`'s indices (a zero count: the hunk is after line `a` / `b`).
---@param a string[]
---@param b string[]
---@return integer[][]
function M.hunks(a, b)
  if #a == 0 and #b == 0 then
    return {}
  end
  return diff(text(a), text(b), { result_type = "indices", algorithm = "histogram" }) --[[@as integer[][] ]]
end

--- The lines of `side` that differ from `base` (a set of line numbers).
--- Without a base every line differs.
---@param base string[]|nil
---@param side string[]
---@return table<integer, true>
function M.changed(base, side)
  local out = {}
  if not base then
    for i = 1, #side do
      out[i] = true
    end
    return out
  end
  for _, h in ipairs(M.hunks(base, side)) do
    for i = h[3], h[3] + h[4] - 1 do
      out[i] = true
    end
  end
  return out
end

-- one side matched to the result: `match[r]` = the side's line on result
-- line r; `extra[r]` = the side's unmatched lines placed above result line r
-- (r = #result + 1: below the last)
local function match(result, regions, side, lines)
  local view, from = conflict.view(result, regions, side)
  local m, extra = {}, {}
  local function add_extra(view_line, side_line)
    local r = from[view_line] or (#result + 1)
    extra[r] = extra[r] or {}
    table.insert(extra[r], side_line)
  end
  local i, j = 1, 1 -- next side line, next view line
  local function equal_until(si)
    while i < si do
      m[from[j]] = i
      i, j = i + 1, j + 1
    end
  end
  for _, h in ipairs(M.hunks(lines, view)) do
    local a, ca, b, cb = h[1], h[2], h[3], h[4]
    local sa = ca == 0 and a + 1 or a
    local sb = cb == 0 and b + 1 or b
    equal_until(sa)
    j = sb
    -- changed lines face each other; the rest of the side's lines are
    -- placed above the next view line
    local pair = math.min(ca, cb)
    for k = 0, pair - 1 do
      m[from[sb + k]] = sa + k
    end
    for k = pair, ca - 1 do
      add_extra(sb + cb, sa + k)
    end
    i, j = sa + ca, sb + cb
  end
  equal_until(#lines + 1)
  return m, extra
end

--- Lay out the sides level with the result.
---@param result string[] the result's lines (with its markers)
---@param regions gg.ui.diff.Region[] the result's conflicts (`conflict.regions(result)`)
---@param sides table<string, string[]> the sides' lines by name ("ours", "theirs", "base")
---@return gg.ui.diff.Layout
function M.layout(result, regions, sides)
  local names = vim.tbl_keys(sides)
  table.sort(names)
  local matched, extras = {}, {}
  for _, name in ipairs(names) do
    matched[name], extras[name] = match(result, regions, name, sides[name])
  end
  local out = { rows = {}, above = {}, row_of = {}, result_of = {} }
  for _, name in ipairs(names) do
    out.rows[name] = {}
  end
  local row = 0
  for r = 1, #result + 1 do
    local region = conflict.at(regions, r) or (r > 1 and conflict.at(regions, r - 1)) or nil
    local height = 0
    for _, name in ipairs(names) do
      height = math.max(height, #(extras[name][r] or {}))
    end
    if height > 0 then
      out.above[r] = height
      for _, name in ipairs(names) do
        local ex = extras[name][r] or {}
        for k = 1, height do
          table.insert(out.rows[name], { line = ex[k], region = region })
        end
      end
      row = row + height
    end
    if r <= #result then
      row = row + 1
      out.row_of[r] = row
      out.result_of[row] = r
      local own = conflict.at(regions, r)
      for _, name in ipairs(names) do
        table.insert(out.rows[name], { line = matched[name][r], result = r, region = own })
      end
    end
  end
  return out
end

return M
