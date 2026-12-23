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

--- `s` cut in the middle to at most `width` cells: "feat/ch…-tax".
---@param s string
---@param width integer
---@return string
function M.middle(s, width)
  if text.width(s) <= width then
    return s
  end
  if width < 3 then
    return text.truncate(s, width)
  end
  local n = vim.fn.strchars(s)
  local out = s
  for keep = math.min(n - 1, width - 1), 1, -1 do
    local head = math.floor(keep / 2)
    out = vim.fn.strcharpart(s, 0, head) .. text.ELLIPSIS .. vim.fn.strcharpart(s, n - (keep - head))
    if text.width(out) <= width then
      break
    end
  end
  return out
end

-- a commit's labels, the most telling first: what is checked out, local
-- branches, remote branches (their HEAD last), a merged branch (`merged`),
-- tags
local function ordered(refs, merged)
  local groups = { {}, {}, {}, {}, {} }
  if merged then
    table.insert(groups[3], { kind = "merged", name = merged })
  end
  local current = false
  for _, r in ipairs(refs or {}) do
    current = current or r.current == true
  end
  for _, r in ipairs(refs or {}) do
    if r.kind == "head" then
      if not current then
        table.insert(groups[1], r)
      end
    elseif r.kind == "branch" then
      table.insert(groups[r.current and 1 or 2], r)
    elseif r.kind == "remote" then
      table.insert(groups[r.name:find("/HEAD$") and 5 or 3], r)
    elseif r.kind == "tag" then
      table.insert(groups[4], r)
    end
  end
  local out = {}
  for _, g in ipairs(groups) do
    vim.list_extend(out, g)
  end
  return out
end

--- Segments of a commit's labels in at most `max` cells: branches in their
--- lane's colour, the one checked out filled, with the commits not pushed
--- (`↑2`); the name of a merged branch that is gone is plain text. A name
--- too long is cut in the middle; labels that do not fit are left out.
---@param refs gg.git.Decoration[]
---@param lane string the highlight group of the commit's lane
---@param max integer
---@param branch? gg.git.StatusBranch the branch checked out
---@param merged? string the merged branch the commit is the newest of (`gg.ui.git.GraphRow`)
---@return { [1]: string, [2]: string|nil }[]
function M.labels(refs, lane, max, branch, merged)
  local suffix = lane:match("^GitlabGitGraph(.+)$") or "Line"
  local segs, used = {}, 0
  for i, r in ipairs(ordered(refs, merged)) do
    local group, tail = "GitlabGitLabel" .. suffix, ""
    if r.kind == "head" or r.current then
      group = "GitlabGitLabelHead" .. suffix
      if r.current and branch and branch.head == r.name and (branch.ahead or 0) > 0 then
        tail = (" ↑%d"):format(branch.ahead)
      end
    elseif r.kind == "remote" then
      group = "GitlabGitLabelRemote"
    elseif r.kind == "tag" then
      group = "GitlabGitLabelTag"
    elseif r.kind == "merged" then
      group = lane
    end
    local gap = i > 1 and 1 or 0
    local w = text.width(r.name) + text.width(tail) + 2
    if i > 1 and used + gap + w > max then
      return segs
    end
    if gap > 0 then
      table.insert(segs, { " " })
    end
    local name = M.middle(r.name, math.max(1, max - text.width(tail) - 2))
    table.insert(segs, { " " .. name .. tail .. " ", group })
    used = M.width(segs)
  end
  return segs
end

--- The day of unix time `t`, seen from `now` (local time): "Today",
--- "Yesterday", "Last 7 days", "Last 30 days", then the month ("Nov 2025").
---@param t integer
---@param now integer
---@return string label
---@return integer age larger for an older day group
function M.day(t, now)
  local d, today = os.date("*t", t), os.date("*t", now)
  local days = date.days_between(d, today)
  if days <= 0 then
    return "Today", 0
  elseif days == 1 then
    return "Yesterday", 1
  elseif days <= 7 then
    return "Last 7 days", 2
  elseif days <= 30 then
    return "Last 30 days", 3
  end
  return date.month(d), 4 + (today.year - d.year) * 12 + today.month - d.month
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
