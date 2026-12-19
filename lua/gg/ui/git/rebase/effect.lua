--- What a rebase plan does to the code, from the files each commit
--- changes (`gg.git.log.files`). Pure.
---
--- - The commit a row ends up in: a kept row and everything folded into
---   it, with their files summed.
--- - The net effect: the changes that leave the branch (dropped commits),
---   and where git may stop on a conflict: a file changed by two commits
---   whose order the plan swaps, a file a dropped commit changed that a
---   later commit changes too, a file the target branch changed as well
---   (`upstream`: the files changed between the merge base and onto).
---
--- These are hints from the files touched, not a trial rebase: two
--- commits can change one file without a conflict.
local model = require("gg.ui.git.rebase.model")

local M = {}

local KEEP = { pick = true, reword = true }
local FOLD = { squash = true, fixup = true }

---@alias gg.ui.git.RebaseStats table<string, gg.git.FileStat[]> sha -> the files the commit changes

---@class gg.ui.git.RebaseFile: gg.git.FileStat
---@field rows integer[] the plan rows that change it

---@class gg.ui.git.RebaseResult the commit a row ends up in
---@field target integer|nil the kept row (nil: the row is dropped, or folds into nothing)
---@field rows integer[] the target, then the rows folded into it in the order git applies them; a dropped row alone
---@field dropped boolean
---@field files gg.ui.git.RebaseFile[]|nil nil while the stats are not read
---@field added integer
---@field removed integer

---@class gg.ui.git.RebaseRisk a file where git may stop
---@field path string
---@field kind "moved"|"dropped"|"upstream"
---@field row integer|nil "moved": the row now applied after `other` (it was before); "dropped": the dropped row
---@field other integer|nil "moved": the row it now follows; "dropped": a later row that changes the file too

---@class gg.ui.git.RebaseNet
---@field dropped { row: integer, files: gg.git.FileStat[] }[] dropped rows with their files, newest first
---@field lost integer files whose changes leave the branch
---@field risks gg.ui.git.RebaseRisk[] one per file and kind, by path

local function files_of(stats, row)
  return stats and stats[row.commit.sha] or nil
end

-- every path a list of files names (renames: both)
local function path_set(files)
  local set = {}
  for _, f in ipairs(files or {}) do
    set[f.path] = true
    if f.old_path then
      set[f.old_path] = true
    end
  end
  return set
end

--- The rows of the commit row `j` ends up in.
---@param plan gg.ui.git.RebasePlan
---@param j integer
---@return integer|nil target
---@return integer[] rows
function M.members(plan, j)
  local r = plan.rows[j]
  local t
  if KEEP[r.action] then
    t = j
  elseif FOLD[r.action] then
    t = model.target(plan, j)
  end
  if not t then
    return nil, { j }
  end
  local rows = { t }
  vim.list_extend(rows, model.folded(plan, t))
  return t, rows
end

--- The files of `rows` merged, in the order given: one entry per path
--- (a rename carries the earlier changes over), the line counts summed,
--- sorted by path.
---@param plan gg.ui.git.RebasePlan
---@param rows integer[]
---@param stats gg.ui.git.RebaseStats
---@return gg.ui.git.RebaseFile[]
function M.merge(plan, rows, stats)
  local by = {}
  for _, j in ipairs(rows) do
    for _, f in ipairs(files_of(stats, plan.rows[j]) or {}) do
      local e = by[f.path]
      if not e and f.old_path and by[f.old_path] then
        e = by[f.old_path]
        by[f.old_path] = nil
        e.path = f.path
        e.old_path = e.old_path or (e.status ~= "A" and f.old_path or nil)
        if e.status ~= "A" then
          e.status = f.status
        end
        by[f.path] = e
      end
      if not e then
        e = { status = f.status, path = f.path, old_path = f.old_path, added = 0, removed = 0, binary = false, rows = {} }
        by[f.path] = e
      elseif f.status == "D" then
        e.status = e.status == "A" and "A" or "D"
      end
      e.added = e.added + f.added
      e.removed = e.removed + f.removed
      e.binary = e.binary or f.binary
      if e.rows[#e.rows] ~= j then
        table.insert(e.rows, j)
      end
    end
  end
  local out = vim.tbl_values(by)
  table.sort(out, function(a, b)
    return a.path < b.path
  end)
  return out
end

--- The commit row `j` ends up in.
---@param plan gg.ui.git.RebasePlan
---@param j integer
---@param stats gg.ui.git.RebaseStats|nil
---@return gg.ui.git.RebaseResult
function M.result(plan, j, stats)
  local target, rows = M.members(plan, j)
  local res = { target = target, rows = rows, dropped = plan.rows[j].action == "drop", added = 0, removed = 0 }
  if stats then
    res.files = M.merge(plan, rows, stats)
    for _, f in ipairs(res.files) do
      res.added, res.removed = res.added + f.added, res.removed + f.removed
    end
  end
  return res
end

--- What the plan does to the code. Without `stats` nothing is known yet:
--- no dropped files and no risks.
---@param plan gg.ui.git.RebasePlan
---@param stats gg.ui.git.RebaseStats|nil
---@param upstream gg.git.FileStat[]|nil the files the target branch changed since the merge base
---@return gg.ui.git.RebaseNet
function M.net(plan, stats, upstream)
  local out = { dropped = {}, lost = 0, risks = {} }
  if not stats then
    return out
  end
  local rows = plan.rows
  local sets = {}
  for j, r in ipairs(rows) do
    sets[j] = path_set(files_of(stats, r))
  end
  local seen = {}
  local function risk(path, kind, row, other)
    local k = kind .. "\0" .. path
    if not seen[k] then
      seen[k] = true
      table.insert(out.risks, { path = path, kind = kind, row = row, other = other })
    end
  end
  local lost = {}
  for d, r in ipairs(rows) do
    if r.action == "drop" then
      local files = files_of(stats, r) or {}
      table.insert(out.dropped, { row = d, files = files })
      for _, f in ipairs(files) do
        lost[f.path] = true
      end
      -- kept commits that came after it may build on its changes
      for k, o in ipairs(rows) do
        if o.action ~= "drop" and o.orig < r.orig then
          for p in pairs(sets[d]) do
            if sets[k][p] then
              risk(p, "dropped", d, k)
            end
          end
        end
      end
    end
  end
  for _ in pairs(lost) do
    out.lost = out.lost + 1
  end
  -- two replayed commits in the other order than before: `a` (above)
  -- was applied before `b` and now comes after it
  for a = 1, #rows do
    for b = a + 1, #rows do
      if rows[a].action ~= "drop" and rows[b].action ~= "drop" and rows[a].orig > rows[b].orig then
        for p in pairs(sets[a]) do
          if sets[b][p] then
            risk(p, "moved", a, b)
          end
        end
      end
    end
  end
  if upstream and #upstream > 0 then
    local up = path_set(upstream)
    for j = #rows, 1, -1 do
      if rows[j].action ~= "drop" then
        for p in pairs(sets[j]) do
          if up[p] then
            risk(p, "upstream", j, nil)
          end
        end
      end
    end
  end
  local order = { moved = 1, dropped = 2, upstream = 3 }
  table.sort(out.risks, function(x, y)
    if x.path ~= y.path then
      return x.path < y.path
    end
    return order[x.kind] < order[y.kind]
  end)
  return out
end

--- The number of files where git may stop.
---@param net gg.ui.git.RebaseNet
---@return integer
function M.risky_files(net)
  local set, n = {}, 0
  for _, r in ipairs(net.risks) do
    if not set[r.path] then
      set[r.path], n = true, n + 1
    end
  end
  return n
end

return M
