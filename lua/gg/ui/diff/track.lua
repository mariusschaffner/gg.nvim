--- Line numbers of one text carried over to another version of it (pure):
--- the diff's new side (the file at the merge request's head) and the
--- file's buffer being edited. A line inside a change goes to the start of
--- what replaced it; a line after a change moves by what it added or took.
local M = {}

---@class gg.ui.diff.Track
---@field hunks integer[][] `{ start_a, count_a, start_b, count_b }` (vim.diff "indices")

local function joined(lines)
  return #lines > 0 and (table.concat(lines, "\n") .. "\n") or ""
end

--- The changes from lines `a` to lines `b`.
---@param a string[]
---@param b string[]
---@return gg.ui.diff.Track
function M.new(a, b)
  local hunks = vim.diff(joined(a), joined(b), { result_type = "indices" })
  ---@cast hunks integer[][]
  return { hunks = hunks or {} }
end

--- No changes: every line keeps its number.
---@return gg.ui.diff.Track
function M.same()
  return { hunks = {} }
end

-- `n` through the hunks: `from` / `to` are the indices of the side it is a
-- line of and of the other side (1, 3: a to b; 3, 1: b to a). vim.diff
-- gives an empty side's start as the line before the change.
local function carry(t, n, from, to)
  local shift = 0
  for _, h in ipairs(t.hunks) do
    local s, c = h[from], h[from + 1]
    local os, oc = h[to], h[to + 1]
    local last = c > 0 and s + c - 1 or s -- the last line the change ends on
    local olast = oc > 0 and os + oc - 1 or os
    if c > 0 and n >= s and n <= last then
      -- inside a change: where its replacement starts (the line after when
      -- the change only took lines away)
      return math.max(1, oc > 0 and os or os + 1)
    end
    if n <= last then
      break
    end
    shift = olast - last
  end
  return math.max(1, n + shift)
end

--- Line `n` of `a` in `b`.
---@param t gg.ui.diff.Track
---@param n integer
---@return integer
function M.forward(t, n)
  return carry(t, n, 1, 3)
end

--- Line `n` of `b` in `a`.
---@param t gg.ui.diff.Track
---@param n integer
---@return integer
function M.back(t, n)
  return carry(t, n, 3, 1)
end

return M
