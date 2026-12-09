--- Small formatting helpers shared by the git screens. Pure.
local date = require("gg.ui.lib.date")
local text = require("gg.ui.lib.text")

local M = {}

--- Short age of unix time `t` at `now`: "now", "5m", "3h", "2d", "3w", ...
---@param t integer|nil
---@param now integer
---@return string
function M.age(t, now)
  if not t or t <= 0 then
    return ""
  end
  return date.age(os.date("!%Y-%m-%dT%H:%M:%SZ", t), now)
end

--- "3h ago", "just now", or "" without a time.
---@param t integer|nil
---@param now integer
---@return string
function M.ago(t, now)
  local a = M.age(t, now)
  if a == "" then
    return ""
  end
  return a == "now" and "just now" or (a .. " ago")
end

local LETTER_HL = {
  A = "GitlabGitAdded",
  D = "GitlabGitDeleted",
  M = "GitlabGitModified",
  T = "GitlabGitModified",
  R = "GitlabGitRenamed",
  C = "GitlabGitRenamed",
  U = "GitlabGitConflict",
  ["?"] = "GitlabGitUntracked",
}

--- The highlight group of a status letter (or letters: a conflict).
---@param letter string
---@return string
function M.letter_hl(letter)
  if #letter > 1 then
    return "GitlabGitConflict"
  end
  return LETTER_HL[letter] or "GitlabDetailMuted"
end

--- `path` with the home directory shortened to "~".
---@param path string
---@param home? string default $HOME
---@return string
function M.home(path, home)
  home = home or os.getenv("HOME")
  if home and home ~= "" and path:sub(1, #home) == home then
    return "~" .. path:sub(#home + 1)
  end
  return path
end

--- Segments of the branch line: "⎇ main → origin/main  ↑2 ↓1".
---@param b gg.git.StatusBranch
---@return { [1]: string, [2]: string|nil }[]
function M.branch(b)
  local segs = { { "⎇ ", "GitlabDetailMuted" } }
  if b.detached then
    table.insert(segs, { "detached at ", "GitlabDetailMuted" })
    table.insert(segs, { (b.oid or ""):sub(1, 7), "GitlabSha" })
    return segs
  end
  table.insert(segs, { b.head or "?", "GitlabGitHead" })
  if not b.oid then
    table.insert(segs, { "  no commits yet", "GitlabDetailMuted" })
    return segs
  end
  if not b.upstream then
    table.insert(segs, { "  no upstream", "GitlabDetailMuted" })
    return segs
  end
  table.insert(segs, { " → ", "GitlabDetailMuted" })
  table.insert(segs, { b.upstream, "GitlabGitRemote" })
  if b.ahead == nil then
    table.insert(segs, { "  gone", "GitlabDetailError" })
  elseif b.ahead == 0 and b.behind == 0 then
    table.insert(segs, { "  ✓ up to date", "GitlabDetailPositive" })
  else
    if b.ahead > 0 then
      table.insert(segs, { ("  ↑%d"):format(b.ahead), "GitlabGitAhead" })
    end
    if (b.behind or 0) > 0 then
      table.insert(segs, { ("  ↓%d"):format(b.behind), "GitlabGitBehind" })
    end
  end
  return segs
end

--- Segments of a commit's decorations, each followed by a space:
--- "HEAD → main", remote branches, tags.
---@param refs gg.git.Decoration[]
---@return { [1]: string, [2]: string|nil }[]
function M.decorations(refs)
  local segs = {}
  local head = false
  for _, r in ipairs(refs or {}) do
    if r.kind == "head" then
      head = true
    elseif r.kind == "branch" then
      local name = (r.current and head) and ("HEAD → " .. r.name) or r.name
      table.insert(segs, { name, r.current and "GitlabGitHead" or "GitlabBranchSource" })
      table.insert(segs, { " " })
    elseif r.kind == "remote" then
      table.insert(segs, { r.name, "GitlabGitRemote" })
      table.insert(segs, { " " })
    elseif r.kind == "tag" then
      table.insert(segs, { r.name, "GitlabRefTag" })
      table.insert(segs, { " " })
    end
  end
  -- a detached HEAD
  local current = false
  for _, r in ipairs(refs or {}) do
    current = current or r.current == true
  end
  if head and not current then
    table.insert(segs, 1, { " " })
    table.insert(segs, 1, { "HEAD", "GitlabGitHead" })
  end
  return segs
end

--- The display width of segments.
---@param segs { [1]: string }[]
---@return integer
function M.width(segs)
  local w = 0
  for _, s in ipairs(segs) do
    w = w + text.width(s[1])
  end
  return w
end

--- Append a commit's decorations and subject to `l` in exactly `room`
--- cells: the decorations take at most half of it. `muted` dims the
--- subject (a merge always is).
---@param l gg.ui.Line
---@param c gg.git.Commit
---@param room integer
---@param muted? boolean
---@return gg.ui.Line
function M.subject(l, c, room, muted)
  local decorations = M.decorations(c.refs)
  local used = math.min(M.width(decorations), math.floor(room / 2))
  if used > 0 then
    l:segments(decorations, used)
  end
  return l:cell(c.subject, math.max(1, room - used), (muted or #c.parents > 1) and "GitlabDetailMuted" or nil)
end

return M
