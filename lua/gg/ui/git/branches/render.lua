--- The git branches screen: local branches, remote branches, tags. Pure.
---
---   Local 3
---   ● main      → origin/main ↑1   Subject of the last commit      2h
---     feature   → origin/feature gone   …
---   Remote 2
---     origin/main                  …
---   Tags 1
---     v1.0                         …
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local header = require("gg.ui.detail.header")
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")

local M = {}

M.ORDER = { "local", "remote", "tags" }
M.TITLES = { ["local"] = "Local", remote = "Remote", tags = "Tags" }
M.KINDS = { branch = "local", remote = "remote", tag = "tags" }
M.NAME_MAX = 40

---@class gg.ui.git.RefSection
---@field key "local"|"remote"|"tags"
---@field title string
---@field refs gg.git.Ref[]

--- The non-empty sections; the current branch first, the others by name
--- (tags newest first).
---@param refs gg.git.Ref[]
---@return gg.ui.git.RefSection[]
function M.sections(refs)
  local by = { ["local"] = {}, remote = {}, tags = {} }
  for _, r in ipairs(refs or {}) do
    local k = M.KINDS[r.kind]
    if k then
      table.insert(by[k], r)
    end
  end
  table.sort(by["local"], function(a, b)
    if a.current ~= b.current then
      return a.current
    end
    return a.name < b.name
  end)
  table.sort(by.remote, function(a, b)
    return a.name < b.name
  end)
  table.sort(by.tags, function(a, b)
    if (a.date or 0) ~= (b.date or 0) then
      return (a.date or 0) > (b.date or 0)
    end
    return a.name > b.name
  end)
  local out = {}
  for _, k in ipairs(M.ORDER) do
    if #by[k] > 0 then
      table.insert(out, { key = k, title = M.TITLES[k], refs = by[k] })
    end
  end
  return out
end

-- the upstream part of a local branch: "→ origin/main ↑1 ↓2", "gone"
local function upstream(r)
  if not r.upstream then
    return {}
  end
  local segs = { { "→ ", "GitlabDetailMuted" }, { r.upstream, "GitlabGitRemote" } }
  if r.gone then
    table.insert(segs, { " gone", "GitlabDetailError" })
  else
    if (r.ahead or 0) > 0 then
      table.insert(segs, { (" ↑%d"):format(r.ahead), "GitlabGitAhead" })
    end
    if (r.behind or 0) > 0 then
      table.insert(segs, { (" ↓%d"):format(r.behind), "GitlabGitBehind" })
    end
  end
  return segs
end

--- One ref's row, `width` cells; `name_w` and `up_w` are the widths of
--- the name and upstream columns.
---@param r gg.git.Ref
---@param width integer
---@param now integer
---@param name_w integer
---@param up_w integer
---@return gg.ui.Line
function M.row(r, width, now, name_w, up_w)
  local l = line.new():add(" ")
  l:add(r.current and "● " or "  ", "GitlabGitHead")
  local hl = r.kind == "tag" and "GitlabRefTag" or (r.kind == "remote" and "GitlabGitRemote" or (r.current and "GitlabGitHead" or "GitlabBranchSource"))
  l:cell(r.name, name_w, hl):add("  ")
  if up_w > 0 then
    l:segments(upstream(r), up_w):add("  ")
  end
  local age = format.age(r.date, now)
  local room = math.max(1, width - l.cells - text.width(age) - 2)
  l:cell(r.subject or "", room, "GitlabDetailMuted")
  if age ~= "" then
    l:add(" "):add(age, "GitlabDetailMuted")
  end
  return l
end

---@class gg.ui.git.BranchesData
---@field root string
---@field branch gg.git.StatusBranch|nil
---@field sections gg.ui.git.RefSection[]
---@field folded table<string, boolean>
---@field status "loading"|"ready"|"error"
---@field err string|nil
---@field now integer

--- The header: the branch line.
---@param data gg.ui.git.BranchesData
---@param width integer
---@return gg.ui.Doc
---@return gg.ui.Chunk[] title
function M.header(data, width)
  local d = doc.new()
  if data.branch then
    d:segments(vim.list_extend({ { " " } }, format.branch(data.branch)))
  else
    d:text(" ", nil)
  end
  local name = data.root:match("([^/]+)/*$") or data.root
  return d, header.border_title(width, "git › " .. name .. " › ", "branches")
end

--- The sections: `{ kind = "section", section }` and `{ kind = "ref", ref,
--- section }` rows.
---@param data gg.ui.git.BranchesData
---@param width integer
---@return gg.ui.Doc
function M.content(data, width)
  local d = doc.new()
  if data.status == "error" then
    d:text(" " .. (data.err or "error"), "GitlabDetailError")
    return d
  end
  if data.status == "loading" and #data.sections == 0 then
    d:text(" Loading…", "GitlabDetailMuted")
    return d
  end
  if #data.sections == 0 then
    d:text(" No branches yet", "GitlabDetailMuted")
    return d
  end
  local name_w, up_w = 0, 0
  for _, s in ipairs(data.sections) do
    for _, r in ipairs(s.refs) do
      name_w = math.max(name_w, text.width(r.name))
      up_w = math.max(up_w, format.width(upstream(r)))
    end
  end
  name_w = math.min(name_w, M.NAME_MAX)
  up_w = math.min(up_w, math.max(0, math.floor(width / 3)))
  for si, s in ipairs(data.sections) do
    if si > 1 then
      d:blank()
    end
    local folded = data.folded[s.key]
    local l = line.new():add(" "):add(folded and "▸ " or "▾ ", "GitlabDetailMuted")
    l:add(s.title, "GitlabGitSection"):add(" "):add(tostring(#s.refs), "GitlabDetailMuted")
    d:line(l, { kind = "section", section = s.key })
    if not folded then
      for _, r in ipairs(s.refs) do
        d:line(M.row(r, width, data.now, name_w, s.key == "local" and up_w or 0), { kind = "ref", ref = r, section = s.key })
      end
    end
  end
  return d
end

return M
