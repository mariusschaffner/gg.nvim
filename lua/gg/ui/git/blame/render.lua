--- The git blame screen: one row per line of the file. Pure.
---
---   1a2b3c4 Test User     2h │ local M = {}
---                             │ (the same commit again: blank)
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local header = require("gg.ui.detail.header")
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")
local user_hl = require("gg.ui.lib.user_hl")

local M = {}

M.AUTHOR_WIDTH = 14
M.AGE_WIDTH = 4

---@class gg.ui.git.BlameData
---@field root string
---@field path string
---@field rev string|nil
---@field blame gg.git.Blame|nil
---@field status "loading"|"ready"|"error"
---@field err string|nil
---@field now integer

--- The gutter of a line: the commit (only where it changes), author, age.
---@param b gg.git.BlameLine
---@param c gg.git.BlameCommit|nil
---@param first boolean the first line of a run of the same commit
---@param now integer
---@return gg.ui.Line
function M.gutter(b, c, first, now)
  local l = line.new():add(" ")
  local w = 7 + 1 + M.AUTHOR_WIDTH + 1 + M.AGE_WIDTH
  if not first then
    return l:add(string.rep(" ", w))
  end
  if c and c.uncommitted then
    return l:cell("Not committed yet", w, "GitlabDetailMuted")
  end
  local hl = user_hl.group(b.sha)
  l:add(b.sha:sub(1, 7), c and c.boundary and "GitlabDetailMuted" or hl):add(" ")
  l:cell(c and c.author.name or "", M.AUTHOR_WIDTH, "GitlabGitAuthor"):add(" ")
  local age = format.age(c and c.committed_at, now)
  l:add(string.rep(" ", math.max(0, M.AGE_WIDTH - text.width(age))))
  return l:add(age, "GitlabDetailMuted")
end

--- The header: the file, and the commit of the line under the cursor.
---@param data gg.ui.git.BlameData
---@param width integer
---@param current? gg.git.BlameCommit the commit of the cursor line
---@return gg.ui.Doc
---@return gg.ui.Chunk[] title
function M.header(data, width, current)
  local d = doc.new()
  local l = line.new():add(" "):add(text.truncate(data.path, math.max(1, width - 2)), "GitlabDetailTitle")
  d:line(l)
  if current and not current.uncommitted then
    local m = line.new():add(" "):add(current.sha:sub(1, 7), "GitlabSha"):add("  ")
    local ago = format.ago(current.committed_at, data.now)
    local tail = "  " .. current.author.name .. (ago ~= "" and (" · " .. ago) or "")
    m:add(text.truncate(current.summary or "", math.max(1, width - m.cells - text.width(tail) - 1)))
    m:add(tail, "GitlabDetailMuted")
    d:line(m)
  elseif current then
    d:text(" Not committed yet", "GitlabDetailMuted")
  else
    d:text(" ", nil)
  end
  local name = data.root:match("([^/]+)/*$") or data.root
  return d, header.border_title(width, "git › " .. name .. " › ", "blame", data.rev and { { data.rev } } or nil)
end

--- One row per line: `{ kind = "line", line = BlameLine, commit }`.
---@param data gg.ui.git.BlameData
---@param width integer
---@return gg.ui.Doc
function M.content(data, width)
  local d = doc.new()
  if data.status == "error" then
    d:text(" " .. (data.err or "error"), "GitlabDetailError")
    return d
  end
  if not data.blame then
    d:text(" Loading…", "GitlabDetailMuted")
    return d
  end
  if #data.blame.lines == 0 then
    d:text(" The file is empty", "GitlabDetailMuted")
    return d
  end
  local prev
  for _, b in ipairs(data.blame.lines) do
    local c = data.blame.commits[b.sha]
    local l = M.gutter(b, c, b.sha ~= prev, data.now)
    l:add(" │ ", "GitlabDetailBorder")
    l:add((b.text:gsub("[%z\1-\8\11-\31]", " ")))
    d:line(l, { kind = "line", line = b, commit = c })
    prev = b.sha
  end
  return d
end

return M
