--- The commit graph of a list of commits, one row per commit. Pure.
---
--- Commits come newest first, children before their parents (`git log
--- --topo-order` or `--date-order`). Each commit sits in a lane; a lane is
--- a column that waits for a commit (the parent of the commit above it).
--- Lanes keep their column, so a branch is a straight line:
---
---   ●       a commit                 ○─╮   a merge: its second parent
---   │       a lane passing by        │ │   gets a lane of its own
---   ●─╯     two children join their  ●─┤   ...or joins the lane that
---           parent (a fork point)          already waits for it
---   ○─┬─╯   a line that goes on past a joining or branching lane: a tee
---   ○─│─╮   a lane crossing a line passes over it
---
--- A lane has one colour, its commits and its lines, and lanes side by side
--- have different ones as long as there are enough. A lane that a merge opens
--- has its name from the branch on it (`refs`), or, when that was deleted,
--- from the message of the merge (`M.merged`); parts of one branch have the
--- same colour. Without either it is muted (`GitlabGitGraphLine`).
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
---     ●┄╯     HEAD, not pushed (`GitlabGitGraphAhead`)
---     ●
---   ●─╯       the merge base: on both sides
---
--- The working tree (`opts.worktree`) is a row of its own above the first
--- commit, in HEAD's lane, dashed down to HEAD. A label beside the graph is
--- tied to its commit by `M.leader`: `●─│───`.
local M = {}

--- Lanes drawn at most; a wider graph ends with "…".
M.MAX_LANES = 12
--- Lane colours of the commits (`GitlabGitGraph1` … `GitlabGitGraph<n>`).
M.COLORS = 6

M.COMMIT = "●"
M.MERGE = "○"
--- A commit not pulled yet.
M.INCOMING = "◌"
--- The working tree.
M.WORKTREE = "◌"

M.AHEAD_HL = "GitlabGitGraphAhead"
M.BEHIND_HL = "GitlabGitGraphBehind"
--- The lanes no branch names.
M.LINE_HL = "GitlabGitGraphLine"

-- the lane colours left when a side is coloured: by default the 2nd and
-- often the 6th look like `AHEAD_HL` and `BEHIND_HL`
local BESIDE_SIDES = { 1, 3, 4, 5 }
local EVERY = { 1, 2, 3, 4, 5, 6 }

-- the lane kept for the history both sides share when no commit of it is listed
local TRUNK = "\0trunk"

---@alias gg.ui.git.GraphSide "ahead"|"behind"

---@class gg.ui.git.GraphOpts
---@field side? table<string, gg.ui.git.GraphSide> commits not pushed ("ahead") or not pulled ("behind"), by sha
---@field marks_only? boolean `side` only changes the glyph of the commits not pulled: every lane keeps a colour of its own
---@field worktree? string the commit the working tree is on (HEAD): the graph has a `worktree` row above the first commit
---@field reserve? string[] shas whose lanes are taken from the first row on (lane 1, 2, ...), blank until their commit
---@field into? string the commit where the lanes of the "behind" commits end; with it they never meet the other lanes before

---@class gg.ui.git.GraphRow
---@field segs { [1]: string, [2]: string|nil }[] the row's cells (2 per lane: glyph and connector)
---@field at integer the commit's index in `segs`
---@field hl string the highlight group of the commit's lane
---@field above? { [1]: string, [2]: string|nil }[] the lanes that come into the row, to draw a line between it and the one above
---@field width integer display cells
---@field col integer the commit's lane (1-based)
---@field side? gg.ui.git.GraphSide the commit is not pushed or not pulled
---@field merged? string the newest commit of a merged branch that no ref names: the branch, from the merge's message

---@class gg.ui.git.Graph
---@field rows gg.ui.git.GraphRow[] one per commit, in order
---@field worktree? gg.ui.git.GraphRow the working tree's row
---@field lanes integer the most lanes of any row
---@field cells integer the display cells of the widest row

-- a lane's colour: a number (cycling through the lane colours) or a group
local function hl(color)
  if type(color) == "string" then
    return color
  end
  return "GitlabGitGraph" .. ((color - 1) % M.COLORS + 1)
end

local function is_side(color)
  return color == M.AHEAD_HL or color == M.BEHIND_HL
end

-- whether a branch (local or remote) points at `c`
local function named(c)
  for _, r in ipairs(c and c.refs or {}) do
    if r.kind == "branch" or r.kind == "remote" then
      return true
    end
  end
  return false
end

-- the branch at `c`, without its remote: what names a lane
local function branch_name(c)
  local remote
  for _, r in ipairs(c and c.refs or {}) do
    if r.kind == "branch" then
      return r.name
    elseif r.kind == "remote" then
      remote = remote or r.name:gsub("^[^/]+/", "")
    end
  end
  return remote
end

--- The branches a merge commit brought in, from its subject as git, GitLab,
--- GitHub and Bitbucket write it; one per parent after the first. Empty for
--- another message, and for a branch merged into itself (a pull).
---@param subject string|nil
---@return string[]
function M.merged(subject)
  subject = subject or ""
  local name = subject:match("^Merge pull request #%d+ from [^/%s]+/(%S+)") or subject:match("^Merged in (%S+) %(pull request #%d+%)")
  if name then
    return { name }
  end
  local what, rest = subject:match("^Merge (%l[%l%-]* ?%l*) ('.+)$")
  if not what then
    return {}
  end
  local remote = what:find("^remote%-tracking branch") ~= nil
  if not remote and what ~= "branch" and what ~= "branches" then
    return {}
  end
  local list, target = rest:match("^(.*) into (%S+)$")
  target = target and target:gsub("^'(.*)'$", "%1")
  local out = {}
  for quoted in (list or rest):gmatch("'([^']+)'") do
    if remote then
      quoted = quoted:gsub("^[^/]+/", "")
    end
    -- git leaves "into" out for the default branch
    if quoted == target or (not target and (quoted == "main" or quoted == "master")) then
      return {}
    end
    table.insert(out, quoted)
  end
  return out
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

--- The graph of `commits` (each with `sha` and `parents`, and `refs` for
--- the branches that name their lanes, `subject` for those merged).
---@param commits { sha: string, parents: string[], refs?: gg.git.Decoration[], subject?: string }[]
---@param opts? gg.ui.git.GraphOpts
---@return gg.ui.git.Graph
function M.layout(commits, opts)
  opts = opts or {}
  local side, into = opts.side or {}, opts.into
  local lanes, colors = {}, {}
  local pending = {} -- reserved lanes whose commit is still to come
  local n = 0 -- columns in use (lanes may have holes)
  local before = {} -- the lanes that come into the current row
  local names = {} -- the branch of each lane, when known
  local opened = {} -- lanes a merge opened: the name in its message, until their first commit
  local by_name = {} -- branch -> its colour
  local palette = (next(side) and not opts.marks_only) and BESIDE_SIDES or EVERY
  local next_color = 0
  -- whether a lane of another branch beside this row has colour `cl`
  local function taken(cl, name)
    for i = 1, n do
      if colors[i] == cl and (lanes[i] ~= nil or before[i] ~= nil) and not (name and names[i] == name) then
        return true
      end
    end
    return false
  end
  -- a colour for a new lane, of branch `name`: the one it had before, else
  -- the next that no lane beside it has
  local function color(name)
    local cl = name and by_name[name]
    if cl and not taken(cl, name) then
      return cl
    end
    local pick = next_color % #palette + 1
    for k = 0, #palette - 1 do
      local i = (next_color + k) % #palette + 1
      if not taken(palette[i]) then
        pick = i
        break
      end
    end
    next_color = pick
    if name then
      by_name[name] = palette[pick]
    end
    return palette[pick]
  end
  local function side_color(kind)
    if opts.marks_only then
      return nil
    end
    return kind == "ahead" and M.AHEAD_HL or kind == "behind" and M.BEHIND_HL or nil
  end
  local by_sha = {}
  for _, c in ipairs(commits) do
    by_sha[c.sha] = c
  end
  for i, sha in ipairs(opts.reserve or {}) do
    names[i] = branch_name(by_sha[sha])
    lanes[i], colors[i], pending[i] = sha, side_color(side[sha]) or color(names[i]), true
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
  -- a reserved lane is blank until its commit, HEAD's comes down from the
  -- working tree
  local function from_worktree(i)
    return pending[i] and opts.worktree ~= nil and lanes[i] == opts.worktree
  end
  local worktree
  if opts.worktree then
    local col
    for i = 1, n do
      col = col or (from_worktree(i) and i or nil)
    end
    if not col then
      n = n + 1
      col = n
      names[n] = branch_name(by_sha[opts.worktree])
      lanes[n], colors[n], pending[n] = opts.worktree, side_color(side[opts.worktree]) or color(names[n]), true
    end
    local segs = {}
    for _ = 1, 2 * (col - 1) do
      table.insert(segs, { " " })
    end
    table.insert(segs, { M.WORKTREE, hl(colors[col]) })
    worktree = { segs = segs, at = #segs, hl = hl(colors[col]), width = #segs, col = col }
  end
  local rows = {}
  local most, cells_most = worktree and worktree.col or 0, worktree and worktree.width or 0
  for _, c in ipairs(commits) do
    local above = {}
    for i = 1, math.min(n, M.MAX_LANES) do
      if lanes[i] == nil or (pending[i] and not from_worktree(i)) then
        table.insert(above, { " " })
      else
        local dashed = pending[i] or colors[i] == M.BEHIND_HL
        table.insert(above, { dashed and "┆" or "│", hl(colors[i]) })
      end
      table.insert(above, { " " })
    end
    local kind = side[c.sha]
    local behind = kind == "behind"
    local col = find_lane(c.sha, behind)
    if not col then
      -- a branch head: no child above it
      col = free(lanes, lanes, n)
      names[col], opened[col] = branch_name(c), nil
      lanes[col], colors[col] = c.sha, side_color(kind) or color(names[col])
      n = math.max(n, col)
    end
    pending[col] = nil
    before = {}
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
    -- the commit's lane takes its side (but for a side branch with a name of
    -- its own, not pushed either); a shared commit on a side's lane,
    -- or a branch on a lane without a name, gets a colour of its own
    if side_color(kind) then
      if behind or type(colors[col]) ~= "number" then
        colors[col] = side_color(kind)
      end
    elseif is_side(colors[col]) or (colors[col] == M.LINE_HL and named(c)) then
      names[col] = branch_name(c)
      colors[col] = color(names[col])
    end
    -- the first commit of a merged branch, unless it is on a line that goes
    -- on above it (that branch was merged before its newest commit)
    local merged = not next(joining) and not named(c) and opened[col] or nil
    opened[col] = nil
    local parents = c.parents or {}
    lanes[col] = parents[1]
    -- the other parents: a lane that already waits for one, or a new lane
    local branching, connecting = {}, {}
    local from = #parents > 1 and M.merged(c.subject) or {}
    if #from ~= #parents - 1 then
      from = {}
    end
    for p = 2, #parents do
      local j = find_lane(parents[p], behind)
      if j and not pending[j] then
        connecting[j] = true
      else
        j = free(lanes, before, n)
        -- a side branch without a name is muted
        names[j] = branch_name(by_sha[parents[p]]) or from[p - 1]
        opened[j] = from[p - 1]
        local own = names[j] and not (into and behind)
        lanes[j], colors[j] = parents[p], own and color(names[j]) or side_color(kind) or M.LINE_HL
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
        glyph, g_hl = inner and "┴" or (i > col and "╯" or "╰"), hl(before_colors[i])
      elseif branching[i] then
        glyph, g_hl = inner and "┬" or (i > col and "╮" or "╭"), hl(colors[i])
      elseif connecting[i] then
        glyph, g_hl = inner and "┼" or (i > col and "┤" or "├"), hl(colors[i])
      elseif from_worktree(i) then
        glyph, g_hl = "┆", hl(colors[i])
      elseif pending[i] or (before[i] == nil and lanes[i] == nil) then
        -- a reserved lane is blank until its commit
        if inner then
          local cl = span_color[i] or span_color[i - 1] or colors[col]
          glyph, g_hl = dash(cl), hl(cl)
        else
          glyph = " "
        end
      else
        -- a lane passing by, also over a horizontal line
        local cl = before_colors[i] or colors[i]
        glyph = cl == M.BEHIND_HL and "┆" or "│"
        g_hl = hl(cl)
      end
      table.insert(segs, { glyph, g_hl })
      if i < shown then
        if i >= lo and i < hi then
          local cl = span_color[i] or colors[col]
          table.insert(segs, { dash(cl), hl(cl) })
        else
          table.insert(segs, { " " })
        end
      end
    end
    if width > shown then
      table.insert(segs, { "…", "GitlabDetailMuted" })
    end
    local at = 2 * col - 1
    local cells = shown * 2 - 1 + (width > shown and 1 or 0)
    -- a commit beyond the drawn lanes still shows, after the ellipsis
    if col > shown then
      table.insert(segs, { glyph_of_commit, hl(colors[col] or before_colors[col] or 1) })
      cells = cells + 1
      at = #segs
    end
    table.insert(rows, { segs = segs, at = at, hl = segs[at][2], above = above, width = cells, col = col, side = kind, merged = merged })
    most = math.max(most, width)
    cells_most = math.max(cells_most, cells)
    n = last(lanes, n)
  end
  return { rows = rows, worktree = worktree, lanes = most, cells = cells_most }
end

-- where a line goes on past the end of another
local LEAD = { [" "] = "─", ["╮"] = "┬", ["╯"] = "┴", ["┤"] = "┼" }

--- The cells of `row` with a line from its commit to the right edge of the
--- graph (`cells` wide) and `extra` cells on, in the colour of its lane. The
--- lanes in between pass over it.
---@param row gg.ui.git.GraphRow
---@param cells integer
---@param extra integer
---@return { [1]: string, [2]: string|nil }[]
function M.leader(row, cells, extra)
  local out = {}
  for i, s in ipairs(row.segs) do
    local to = i > row.at and LEAD[s[1]] or nil
    out[i] = to and { to, s[2] or row.hl } or s
  end
  table.insert(out, { string.rep("─", cells - row.width + extra), row.hl })
  return out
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
