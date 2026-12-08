--- The commit graph of a list of commits, one row per commit. Pure.
---
--- Commits come newest first, children before their parents (`git log
--- --topo-order`). Each commit sits in a lane; a lane is a column that
--- waits for a commit (the parent of the commit above it). Lanes keep their
--- column, so a branch is a straight line:
---
---   ●       a commit                 ●─╮   a merge: its second parent
---   │       a lane passing by        │ │   gets a lane of its own
---   ●─╯     two children join their  ●─┤   ...or joins the lane that
---           parent (a fork point)          already waits for it
---   ○─┬─╯   a line that goes on past a joining or branching lane: a tee
---
--- A lane whose commit is not in the list (an older page, a filtered log)
--- simply goes on to the last row.
local M = {}

--- Lanes drawn at most; a wider graph ends with "…".
M.MAX_LANES = 12
--- Lane colours (`GitlabGitGraph1` … `GitlabGitGraph<n>`).
M.COLORS = 6

M.COMMIT = "●"
M.MERGE = "○"

---@class gg.ui.git.GraphRow
---@field segs { [1]: string, [2]: string|nil }[] the row's cells (2 per lane: glyph and connector)
---@field width integer display cells
---@field col integer the commit's lane (1-based)

---@class gg.ui.git.Graph
---@field rows gg.ui.git.GraphRow[] one per commit, in order
---@field lanes integer the most lanes of any row
---@field cells integer the display cells of the widest row

local function hl(color)
  return "GitlabGitGraph" .. ((color - 1) % M.COLORS + 1)
end

local function find(lanes, n, sha)
  for i = 1, n do
    if lanes[i] == sha then
      return i
    end
  end
  return nil
end

-- the first column free in both `a` and `b` (a lane that ends on this row
-- is not reused on the same row)
local function free(a, b, n)
  for i = 1, n + 1 do
    if a[i] == nil and b[i] == nil then
      return i
    end
  end
  return n + 1
end

local function last(lanes, n)
  while n > 0 and lanes[n] == nil do
    n = n - 1
  end
  return n
end

--- The graph of `commits` (each with `sha` and `parents`).
---@param commits { sha: string, parents: string[] }[]
---@return gg.ui.git.Graph
function M.layout(commits)
  local lanes, colors = {}, {}
  local n = 0 -- columns in use (lanes may have holes)
  local next_color = 0
  local function color()
    next_color = next_color + 1
    return next_color
  end
  local rows, most, cells_most = {}, 0, 0
  for _, c in ipairs(commits) do
    local col = find(lanes, n, c.sha)
    if not col then
      -- a branch head: no child above it
      col = free(lanes, lanes, n)
      lanes[col], colors[col] = c.sha, color()
      n = math.max(n, col)
    end
    local before = {}
    for i = 1, n do
      before[i] = lanes[i]
    end
    local before_colors = {}
    for i = 1, n do
      before_colors[i] = colors[i]
    end
    -- other children's lanes end here, joining this commit
    local joining = {}
    for i = 1, n do
      if i ~= col and lanes[i] == c.sha then
        joining[i] = true
        lanes[i] = nil
      end
    end
    local parents = c.parents or {}
    lanes[col] = parents[1]
    -- the other parents: a lane that already waits for one, or a new lane
    local branching, connecting = {}, {}
    for p = 2, #parents do
      local j = find(lanes, n, parents[p])
      if j then
        connecting[j] = true
      else
        j = free(lanes, before, n)
        lanes[j], colors[j] = parents[p], color()
        n = math.max(n, j)
        branching[j] = true
      end
    end
    -- draw
    local width = math.max(last(before, n), last(lanes, n), col)
    local lo, hi = col, col
    for i = 1, width do
      if joining[i] or branching[i] or connecting[i] then
        lo, hi = math.min(lo, i), math.max(hi, i)
      end
    end
    -- the colour of the line between two columns: the lane it leads to
    local span_color = {}
    for i = 1, width do
      if joining[i] or branching[i] or connecting[i] then
        local cl = joining[i] and before_colors[i] or colors[i]
        if i > col then
          for k = col, i - 1 do
            span_color[k] = span_color[k] or cl
          end
        else
          for k = i, col - 1 do
            span_color[k] = cl
          end
        end
      end
    end
    local segs = {}
    local shown = math.min(width, M.MAX_LANES)
    for i = 1, shown do
      local glyph, g_hl
      local passing = before[i] ~= nil and lanes[i] ~= nil
      if i == col then
        glyph, g_hl = #parents > 1 and M.MERGE or M.COMMIT, hl(colors[col] or before_colors[col])
      -- at the end of the horizontal line a corner; where it goes on
      -- (another lane joins or branches further out) a tee
      elseif joining[i] then
        local inner = i > lo and i < hi
        glyph, g_hl = inner and "┴" or (i > col and "╯" or "╰"), hl(before_colors[i])
      elseif branching[i] then
        local inner = i > lo and i < hi
        glyph, g_hl = inner and "┬" or (i > col and "╮" or "╭"), hl(colors[i])
      elseif connecting[i] then
        local inner = i > lo and i < hi
        glyph, g_hl = inner and "┼" or (i > col and "┤" or "├"), hl(colors[i])
      elseif passing or before[i] ~= nil then
        glyph = (i > lo and i < hi) and "┼" or "│"
        g_hl = hl(before_colors[i] or colors[i])
      elseif i > lo and i < hi then
        glyph, g_hl = "─", hl(span_color[i] or span_color[i - 1] or colors[col])
      else
        glyph = " "
      end
      table.insert(segs, { glyph, g_hl })
      if i < shown then
        if i >= lo and i < hi then
          table.insert(segs, { "─", hl(span_color[i] or colors[col]) })
        else
          table.insert(segs, { " " })
        end
      end
    end
    if width > shown then
      table.insert(segs, { "…", "GitlabDetailMuted" })
    end
    local cells = shown * 2 - 1 + (width > shown and 1 or 0)
    -- a commit beyond the drawn lanes still shows, after the ellipsis
    if col > shown then
      table.insert(segs, { #parents > 1 and M.MERGE or M.COMMIT, hl(colors[col] or before_colors[col] or 1) })
      cells = cells + 1
    end
    table.insert(rows, { segs = segs, width = cells, col = col })
    most = math.max(most, width)
    cells_most = math.max(cells_most, cells)
    n = last(lanes, n)
  end
  return { rows = rows, lanes = most, cells = cells_most }
end

return M
