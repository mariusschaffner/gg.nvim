--- Cell contents of the merge requests table: the diff numbers and the state
--- badge. Pure; every function returns segments `{ text, hl }` the renderer
--- appends. The pipeline stage icons are `gg.ui.lib.pipeline_status`.
local text = require("gg.ui.lib.text")

local M = {}

M.PLACEHOLDER = "·"
M.MINUS = "−" -- U+2212
M.NUMBER_CELLS = 5

--- A count in at most 4 characters: 9999, then 12k, 123k, 1M.
---@param n integer
---@return string
function M.compact(n)
  n = math.max(0, math.floor(n or 0))
  if n <= 9999 then
    return tostring(n)
  end
  if n < 1000000 then
    return math.floor(n / 1000) .. "k"
  end
  return math.min(999, math.floor(n / 1000000)) .. "M"
end

--- True for GitLab's "no stats" value: when it has no line counts for a
--- merge request (no diff refs, nothing from Gitaly) `diffStatsSummary` is
--- 0 / 0 with 0 files, the same as an empty diff.
---@param stats gg.DiffStatsSummary|nil
---@return boolean
function M.is_nil_stats(stats)
  return stats ~= nil and stats.additions == 0 and stats.deletions == 0 and (stats.file_count or 0) == 0
end

--- Line counts from per-file stats (`gg.mr_changes.diffstat`); files whose
--- counts GitLab withheld (too large, collapsed) are left out.
---@param files gg.DiffStat[]
---@return { additions: integer, deletions: integer }
function M.sum_stats(files)
  local add, del = 0, 0
  for _, f in ipairs(files) do
    add = add + (f.additions or 0)
    del = del + (f.deletions or 0)
  end
  return { additions = add, deletions = del }
end

local function right(s, width)
  local w = text.width(s)
  return w < width and string.rep(" ", width - w) .. s or s
end

--- The diff cell: "+add" and "−del" right-aligned in fixed slots; `·`
--- placeholders while loading and on an error.
---@param stats gg.DiffStatsSummary|nil
---@param st? gg.ui.CellState
---@return gg.ui.Segment[]
function M.diff(stats, st)
  local n = M.NUMBER_CELLS
  if not stats or (st and (st.loading or st.failed)) then
    return { { right(M.PLACEHOLDER, n), "Comment" }, { " ", nil }, { right(M.PLACEHOLDER, n), "Comment" } }
  end
  return {
    { right("+" .. M.compact(stats.additions or 0), n), "GitlabDiffAdd" },
    { " ", nil },
    { right(M.MINUS .. M.compact(stats.deletions or 0), n), "GitlabDiffDelete" },
  }
end

--- The state badge; `·` while the state is not known.
---@param state gg.ui.MrState|nil
---@return gg.ui.Segment[]
function M.state(state)
  if not state then
    return { { M.PLACEHOLDER, "Comment" } }
  end
  return { { " " .. state.label .. " ", state.hl } }
end

return M
