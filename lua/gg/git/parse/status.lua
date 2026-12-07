--- Parse `git status --porcelain=v2 -z --branch` (pure).
local M = {}

---@class gg.git.StatusBranch
---@field oid string|nil the commit HEAD points to; nil before the first commit
---@field head string|nil the branch name; nil when HEAD is detached
---@field detached boolean
---@field upstream string|nil e.g. "origin/main"
---@field ahead integer|nil commits not on the upstream (nil without one)
---@field behind integer|nil commits only on the upstream

---@alias gg.git.StatusKind "changed"|"renamed"|"copied"|"unmerged"|"untracked"|"ignored"

---@class gg.git.StatusEntry
---@field path string relative to the repository root
---@field orig_path string|nil the path before a rename or copy
---@field kind gg.git.StatusKind
---@field index string X: the change in the index ("." none, M, T, A, D, R, C, U)
---@field worktree string Y: the change in the working tree ("." none, M, T, A, D, U)
---@field staged boolean the index differs from HEAD (not for unmerged entries)
---@field unstaged boolean the working tree differs from the index (not for unmerged entries)
---@field conflicted boolean an unmerged path (X and Y describe both sides, e.g. "UU", "AA")
---@field submodule boolean
---@field score integer|nil similarity of a rename or copy, in percent

---@class gg.git.Status
---@field branch gg.git.StatusBranch
---@field entries gg.git.StatusEntry[] in git's order (sorted by path)

local function entry(xy, path, kind, sub)
  local x, y = xy:sub(1, 1), xy:sub(2, 2)
  local unmerged = kind == "unmerged"
  return {
    path = path,
    kind = kind,
    index = x,
    worktree = y,
    staged = not unmerged and x ~= "." and x ~= "?" and x ~= "!",
    unstaged = not unmerged and y ~= "." and y ~= "?" and y ~= "!",
    conflicted = unmerged,
    submodule = sub ~= nil and sub:sub(1, 1) == "S",
  }
end

--- Parse the NUL-separated output.
---@param text string
---@return gg.git.Status
function M.parse(text)
  local branch = { detached = false }
  local entries = {}
  local fields = vim.split(text or "", "\0", { plain = true })
  local i = 1
  while i <= #fields do
    local f = fields[i]
    i = i + 1
    local c = f:sub(1, 1)
    if c == "#" then
      local key, value = f:match("^# (%S+) (.*)$")
      if key == "branch.oid" then
        branch.oid = value ~= "(initial)" and value or nil
      elseif key == "branch.head" then
        if value == "(detached)" then
          branch.detached = true
        else
          branch.head = value
        end
      elseif key == "branch.upstream" then
        branch.upstream = value
      elseif key == "branch.ab" then
        local a, b = value:match("^%+(%d+) %-(%d+)$")
        branch.ahead, branch.behind = tonumber(a), tonumber(b)
      end
    elseif c == "1" then
      local xy, sub, path = f:match("^1 (%S%S) (%S+) %S+ %S+ %S+ %S+ %S+ (.*)$")
      if xy then
        table.insert(entries, entry(xy, path, "changed", sub))
      end
    elseif c == "2" then
      local xy, sub, how, score, path = f:match("^2 (%S%S) (%S+) %S+ %S+ %S+ %S+ %S+ (%a)(%d+) (.*)$")
      if xy then
        local e = entry(xy, path, how == "C" and "copied" or "renamed", sub)
        e.score = tonumber(score)
        e.orig_path = fields[i]
        table.insert(entries, e)
      end
      i = i + 1
    elseif c == "u" then
      local xy, sub, path = f:match("^u (%S%S) (%S+) %S+ %S+ %S+ %S+ %S+ %S+ %S+ (.*)$")
      if xy then
        table.insert(entries, entry(xy, path, "unmerged", sub))
      end
    elseif c == "?" then
      table.insert(entries, entry("??", f:sub(3), "untracked"))
    elseif c == "!" then
      table.insert(entries, entry("!!", f:sub(3), "ignored"))
    end
  end
  return { branch = branch, entries = entries }
end

return M
