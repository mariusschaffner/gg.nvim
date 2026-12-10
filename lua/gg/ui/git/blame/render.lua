--- The git blame column, beside the file like gitsigns: one row per line
--- of the file, each run of lines from the same commit bracketed in that
--- commit's colour. Pure.
---
---   ┌ 1a2b3c4d Test User      2026-11-05
---   │ fix(parser): keep the last line
---   │
---   └
---   ╶ 9f8e7d6c Other Person   2026-10-21
---
--- The first line of a run names the commit, the second its subject;
--- a run of one line has only the first.
local doc = require("gg.ui.lib.doc")
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")
local user_hl = require("gg.ui.lib.user_hl")

local M = {}

M.SHA = 8
M.DATE = 10 -- 2026-11-05
M.AUTHOR_MAX = 20
M.MIN_WIDTH = 30

---@class gg.ui.git.BlameData
---@field root string
---@field path string
---@field blame gg.git.Blame|nil
---@field status "loading"|"ready"|"error"
---@field err string|nil

---@class gg.ui.git.BlameRun the lines of one commit in a row
---@field first integer
---@field last integer
---@field sha string

--- The runs of lines from the same commit.
---@param blame gg.git.Blame
---@return gg.ui.git.BlameRun[]
function M.runs(blame)
  local out = {}
  for i, b in ipairs(blame.lines) do
    local r = out[#out]
    if r and r.sha == b.sha then
      r.last = i
    else
      table.insert(out, { first = i, last = i, sha = b.sha })
    end
  end
  return out
end

-- the widest author, capped
local function author_width(blame)
  local w = 0
  for _, c in pairs(blame.commits) do
    if not c.uncommitted then
      w = math.max(w, text.width(c.author and c.author.name or ""))
    end
  end
  return math.min(math.max(w, 6), M.AUTHOR_MAX)
end

--- The column's width: bracket, sha, author, date.
---@param blame gg.git.Blame
---@return integer
function M.width(blame)
  return math.max(M.MIN_WIDTH, 2 + M.SHA + 1 + author_width(blame) + 2 + M.DATE)
end

-- the commit's colour: one of the user groups, by sha
local function colour(c)
  if c.uncommitted or c.boundary then
    return "GitlabDetailMuted"
  end
  return user_hl.group(c.sha)
end

--- One row per line of the file: `{ kind = "line", line, commit, run }`.
---@param data gg.ui.git.BlameData
---@param width integer
---@return gg.ui.Doc
function M.content(data, width)
  local d = doc.new()
  if data.status == "error" then
    d:text(" " .. (data.err or "error"), "GitlabDetailError")
    return d
  end
  local blame = data.blame
  if not blame then
    d:text(" Loading…", "GitlabDetailMuted")
    return d
  end
  local aw = author_width(blame)
  for _, r in ipairs(M.runs(blame)) do
    local c = blame.commits[r.sha] or { sha = r.sha, author = { name = "" }, summary = "" }
    local hl = colour(c)
    for i = r.first, r.last do
      local l = line.new()
      local single = r.first == r.last
      if i == r.first then
        l:add(single and "╶" or "┌", hl):add(" ")
        if c.uncommitted then
          l:add("Not committed yet", "GitlabDetailMuted")
        else
          l:add(c.sha:sub(1, M.SHA), hl):add(" ")
          l:cell(c.author and c.author.name or "", aw, "GitlabBlameAuthor"):add("  ")
          l:add(c.committed_at and os.date("%Y-%m-%d", c.committed_at) or "", "GitlabBlameDate")
        end
      else
        l:add(i == r.last and "└" or "│", hl):add(" ")
        if i == r.first + 1 and not c.uncommitted then
          l:add(text.truncate(c.summary or "", math.max(1, width - 2)), "GitlabBlameSummary")
        end
      end
      d:line(l, { kind = "line", line = blame.lines[i], commit = c, run = r })
    end
  end
  return d
end

return M
