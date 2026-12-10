--- Parse `git ls-files -u -z` (pure): the unmerged paths of the index and
--- the stages each has (1 base, 2 ours, 3 theirs).
local M = {}

---@alias gg.git.ConflictKind "both_modified"|"both_added"|"both_deleted"|"added_by_us"|"added_by_them"|"deleted_by_us"|"deleted_by_them"

---@class gg.git.ConflictStage
---@field mode string e.g. "100644", "120000" (symlink), "160000" (submodule)
---@field sha string the blob

---@class gg.git.Conflict an unmerged path
---@field path string
---@field stages table<integer, gg.git.ConflictStage> by stage number (1, 2, 3); missing stages are absent
---@field kind gg.git.ConflictKind

-- which stages exist -> the kind (as `git status` names them)
local KINDS = {
  ["123"] = "both_modified",
  ["23"] = "both_added",
  ["1"] = "both_deleted",
  ["2"] = "added_by_us",
  ["3"] = "added_by_them",
  ["13"] = "deleted_by_us",
  ["12"] = "deleted_by_them",
}

--- The kind of a conflict from the stages it has.
---@param stages table<integer, any>
---@return gg.git.ConflictKind
function M.kind(stages)
  local key = (stages[1] and "1" or "") .. (stages[2] and "2" or "") .. (stages[3] and "3" or "")
  return KINDS[key] or "both_modified"
end

--- Parse the NUL-separated output, in the order git lists the paths.
---@param text string
---@return gg.git.Conflict[]
function M.parse(text)
  local out, by_path = {}, {}
  for _, rec in ipairs(vim.split(text or "", "\0", { plain = true })) do
    local mode, sha, stage, path = rec:match("^(%d+) (%x+) ([123])\t(.+)$")
    if mode then
      local c = by_path[path]
      if not c then
        c = { path = path, stages = {} }
        by_path[path] = c
        table.insert(out, c)
      end
      c.stages[tonumber(stage)] = { mode = mode, sha = sha }
    end
  end
  for _, c in ipairs(out) do
    c.kind = M.kind(c.stages)
  end
  return out
end

return M
