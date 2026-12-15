--- The commit graph of a list of commits, one row per commit. Pure.
---
--- Commits come newest first, children before their parents (`git log
--- --topo-order`). Each commit sits in a lane; a lane is a column that
--- waits for a commit (the parent of the commit above it). Lanes keep their
--- column, so a branch is a straight line:
---
---   •       a commit                 ◦─╮   a merge: its second parent
---   │       a lane passing by        │ │   gets a lane of its own
---   •─╯     two children join their  •─┤   ...or joins the lane that
---           parent (a fork point)          already waits for it
---   ◦─┬─╯   a line that goes on past a joining or branching lane: a tee
---   ◦─│─╮   a lane crossing a line passes over it
---
--- The commits have their lane's colour; the lines are muted
--- (`GitlabGitGraphLine`), but for the commits not pushed or not pulled.
---
--- A lane whose commit is not in the list (an older page, a filtered log)
--- simply goes on to the last row.
---
--- Against its upstream (`M.upstream`), a branch's history keeps lane 1;
--- the commits not pushed yet branch away to the right of it, and the
--- commits not pulled yet come down from the top in a dashed lane of their
--- own that ends in HEAD, where a pull brings them in:
---
---       ◌     not pulled (dashed lane, `GitlabGitGraphBehind`)
---     •┄╯     HEAD, not pushed (`GitlabGitGraphAhead`)
---     •
---   •─╯       the merge base: on both sides
local M = {}

--- Lanes drawn at most; a wider graph ends with "…".
M.MAX_LANES = 12
--- Lane colours of the commits (`GitlabGitGraph1` … `GitlabGitGraph<n>`).
M.COLORS = 6

M.COMMIT = "•"
M.MERGE = "◦"
--- A commit not pulled yet.
M.INCOMING = "◌"

M.AHEAD_HL = "GitlabGitGraphAhead"
M.BEHIND_HL = "GitlabGitGraphBehind"
--- The lines (a lane's commits keep its colour).
M.LINE_HL = "GitlabGitGraphLine"

-- the lane kept for the history both sides share when no commit of it is listed
local TRUNK = "\0trunk"

---@alias gg.ui.git.GraphSide "ahead"|"behind"

---@class gg.ui.git.GraphOpts
---@field side? table<string, gg.ui.git.GraphSide> commits not pushed ("ahead") or not pulled ("behind"), by sha
---@field reserve? string[] shas whose lanes are taken from the first row on (lane 1, 2, ...), blank until their commit
---@field into? string the commit where the lanes of the "behind" commits end; with it they never meet the other lanes before

---@class gg.ui.git.GraphRow
---@field segs { [1]: string, [2]: string|nil }[] the row's cells (2 per lane: glyph and connector)
---@field width integer display cells
---@field col integer the commit's lane (1-based)
---@field side? gg.ui.git.GraphSide the commit is not pushed or not pulled

---@class gg.ui.git.Graph
---@field rows gg.ui.git.GraphRow[] one per commit, in order
---@field lanes integer the most lanes of any row
---@field cells integer the display cells of the widest row

-- a lane's colour: a number (cycling through the lane colours) or a group
local function hl(color)
  if type(color) == "string" then
    return color
  end
  return "GitlabGitGraph" .. ((color - 1) % M.COLORS + 1)
end

-- a line's colour: muted, but for the lanes of a side (ahead, behind)
local function line_hl(color)
  if type(color) == "string" then
    return color
  end
  return M.LINE_HL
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

local function side_color(kind)
  return kind == "ahead" and M.AHEAD_HL or kind == "behind" and M.BEHIND_HL or nil
end

--- The graph of `commits` (each with `sha` and `parents`).
---@param commits { sha: string, parents: string[] }[]
---@param opts? gg.ui.git.GraphOpts
---@return gg.ui.git.Graph
function M.layout(commits, opts)
  opts = opts or {}
  local side, into = opts.side or {}, opts.into
  local lanes, colors = {}, {}
  local pending = {} -- reserved lanes whose commit is still to come
  local n = 0 -- columns in use (lanes may have holes)
  local next_color = 0
  local function color()
    next_color = next_color + 1
    return next_color
  end
  for i, sha in ipairs(opts.reserve or {}) do
    lanes[i], colors[i], pending[i] = sha, side_color(side[sha]) or color(), true
    n = i
  end
  local function incoming(i)
    return colors[i] == M.BEHIND_HL
  end
  -- the lane waiting for `sha`; with `into`, incoming commits only use
  -- incoming lanes and the others never do
  local function find_lane(sha, behind)
    for i = 1, n do
      if lanes[i] == sha and (not into or incoming(i) == behind) then
        return i
      end
    end
    return nil
  end
  local rows, most, cells_most = {}, 0, 0
  for _, c in ipairs(commits) do
    local kind = side[c.sha]
    local behind = kind == "behind"
    local col = find_lane(c.sha, behind)
    if not col then
      -- a branch head: no child above it
      col = free(lanes, lanes, n)
      lanes[col], colors[col] = c.sha, side_color(kind) or color()
      n = math.max(n, col)
    end
    pending[col] = nil
    local before = {}
    for i = 1, n do
      before[i] = lanes[i]
    end
    local before_colors = {}
    for i = 1, n do
      before_colors[i] = colors[i]
    end
    -- other children's lanes end here, joining this commit; at `into` every
    -- incoming lane ends
    local joining = {}
    local is_into = into ~= nil and c.sha == into
    for i = 1, n do
      if i ~= col and lanes[i] ~= nil and (lanes[i] == c.sha or (is_into and incoming(i))) and not pending[i] then
        joining[i] = true
        lanes[i] = nil
      end
    end
    -- the commit's lane takes its side; a shared commit on a side's lane
    -- gets a colour of its own
    if kind then
      colors[col] = side_color(kind)
    elseif type(colors[col]) == "string" then
      colors[col] = color()
    end
    local parents = c.parents or {}
    lanes[col] = parents[1]
    -- the other parents: a lane that already waits for one, or a new lane
    local branching, connecting = {}, {}
    for p = 2, #parents do
      local j = find_lane(parents[p], behind)
      if j and not pending[j] then
        connecting[j] = true
      else
        j = free(lanes, before, n)
        lanes[j], colors[j] = parents[p], side_color(kind) or color()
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
    -- a horizontal line: dashed when it leads to an incoming lane
    local function dash(color_of)
      return color_of == M.BEHIND_HL and "┄" or "─"
    end
    local glyph_of_commit = behind and M.INCOMING or (#parents > 1 and M.MERGE or M.COMMIT)
    local segs = {}
    local shown = math.min(width, M.MAX_LANES)
    for i = 1, shown do
      local glyph, g_hl
      local inner = i > lo and i < hi
      if i == col then
        glyph, g_hl = glyph_of_commit, hl(colors[col] or before_colors[col])
      -- at the end of the horizontal line a corner; where it goes on
      -- (another lane joins or branches further out) a tee
      elseif joining[i] then
        glyph, g_hl = inner and "┴" or (i > col and "╯" or "╰"), line_hl(before_colors[i])
      elseif branching[i] then
        glyph, g_hl = inner and "┬" or (i > col and "╮" or "╭"), line_hl(colors[i])
      elseif connecting[i] then
        glyph, g_hl = inner and "┼" or (i > col and "┤" or "├"), line_hl(colors[i])
      elseif pending[i] or (before[i] == nil and lanes[i] == nil) then
        -- a reserved lane is blank until its commit
        if inner then
          local cl = span_color[i] or span_color[i - 1] or colors[col]
          glyph, g_hl = dash(cl), line_hl(cl)
        else
          glyph = " "
        end
      else
        -- a lane passing by, also over a horizontal line
        local cl = before_colors[i] or colors[i]
        glyph = cl == M.BEHIND_HL and "┆" or "│"
        g_hl = line_hl(cl)
      end
      table.insert(segs, { glyph, g_hl })
      if i < shown then
        if i >= lo and i < hi then
          local cl = span_color[i] or colors[col]
          table.insert(segs, { dash(cl), line_hl(cl) })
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
      table.insert(segs, { glyph_of_commit, hl(colors[col] or before_colors[col] or 1) })
      cells = cells + 1
    end
    table.insert(rows, { segs = segs, width = cells, col = col, side = kind })
    most = math.max(most, width)
    cells_most = math.max(cells_most, cells)
    n = last(lanes, n)
  end
  return { rows = rows, lanes = most, cells = cells_most }
end

--- A branch against its upstream: the commits to lay out and the options.
--- `incoming` (only on the upstream, newest first) come first, then
--- `commits` (HEAD's history, HEAD first). The shared history keeps lane 1,
--- the commits in `ahead` branch away from it, and the incoming lane ends
--- in HEAD. Without anything ahead or behind it is `commits` as they are.
---@generic C: { sha: string, parents: string[] }
---@param commits C[]
---@param incoming C[]|nil
---@param ahead table<string, boolean>|nil shas not on the upstream
---@return C[] commits
---@return gg.ui.git.GraphOpts|nil opts
function M.upstream(commits, incoming, ahead)
  incoming, ahead = incoming or {}, ahead or {}
  local head = commits[1]
  local any_ahead = false
  local side = {}
  for _, c in ipairs(commits) do
    if ahead[c.sha] then
      side[c.sha], any_ahead = "ahead", true
    end
  end
  if #incoming == 0 and not any_ahead then
    return commits, nil
  end
  local base
  for _, c in ipairs(commits) do
    if not ahead[c.sha] then
      base = c.sha
      break
    end
  end
  local reserve = { base or TRUNK }
  if head and ahead[head.sha] then
    table.insert(reserve, head.sha)
  end
  local all = {}
  for _, c in ipairs(incoming) do
    side[c.sha] = "behind"
    table.insert(all, c)
  end
  for _, c in ipairs(commits) do
    table.insert(all, c)
  end
  return all, { side = side, reserve = reserve, into = (#incoming > 0 and head) and head.sha or nil }
end

return M
