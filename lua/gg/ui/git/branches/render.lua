--- The git branches screen: local branches, remote branches, tags. Pure.
---
---   Local 3
---   ● main      → origin/main ↑1         default   Subject …   2h
---     feature   → origin/feature gone    !12 merged …
---     done                               merged    …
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

--- The local name of the default branch ("origin/main" -> "main").
---@param default string|nil
---@param refs? gg.git.Ref[] the refs, to tell a remote branch from a local one with a slash
---@return string|nil
function M.default_local(default, refs)
  if not default then
    return nil
  end
  for _, r in ipairs(refs or {}) do
    if r.kind == "branch" and r.name == default then
      return default
    end
  end
  return default:match("^[^/]+/(.+)$") or default
end

--- The local branches whose merged merge request ends at their tip: a
--- branch that got commits after its merge request was merged is not one.
---@param refs gg.git.Ref[]
---@param merged table<string, { iid: integer, sha: string|nil }>
---@return table<string, integer> branch -> the merge request's iid
function M.mr_merged(refs, merged)
  local out = {}
  for _, r in ipairs(refs or {}) do
    local mr = r.kind == "branch" and merged[r.name]
    if mr and mr.sha and mr.sha == r.sha then
      out[r.name] = mr.iid
    end
  end
  return out
end

---@class gg.ui.git.Stale a local branch the clean-up deletes
---@field ref gg.git.Ref
---@field why string "merged", "upstream gone", "!12 merged"
---@field force boolean not merged into the default branch: deleted with `-D`

--- The local branches the clean-up (`X`) deletes: merged into the default
--- branch, whose upstream is gone, or whose merge request is merged; never
--- the current branch or the default one.
---@param refs gg.git.Ref[]
---@param default? string the default branch ("origin/main" or "main")
---@param mrs? table<string, integer> branch -> the iid of its merged merge request
---@return gg.ui.git.Stale[]
function M.stale(refs, default, mrs)
  local keep = M.default_local(default, refs)
  local out = {}
  for _, r in ipairs(refs or {}) do
    if r.kind == "branch" and not r.current and r.name ~= keep then
      local mr = mrs and mrs[r.name]
      if r.merged then
        table.insert(out, { ref = r, why = "merged", force = false })
      elseif mr then
        table.insert(out, { ref = r, why = ("!%d merged"):format(mr), force = true })
      elseif r.gone then
        table.insert(out, { ref = r, why = "upstream gone", force = true })
      end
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

-- a local branch's marks: the default branch, merged, its merge request
-- merged
local function marks(r, data)
  if r.kind ~= "branch" then
    return {}
  end
  local out = {}
  local function add(s, hl)
    table.insert(out, { (#out > 0 and " " or "") .. s, hl })
  end
  if data.default_local and r.name == data.default_local then
    add("default", "GitlabDetailMuted")
  elseif r.merged and not r.current then
    add("merged", "GitlabDetailPositive")
  end
  local mr = data.mrs and data.mrs[r.name]
  if mr and not r.current then
    add(("!%d merged"):format(mr), "GitlabDetailPositive")
  end
  return out
end

--- One ref's row, `width` cells; `name_w`, `up_w` and `mark_w` are the
--- widths of the name, upstream and marks columns.
---@param r gg.git.Ref
---@param width integer
---@param now integer
---@param name_w integer
---@param up_w integer
---@param mark_w? integer
---@param data? gg.ui.git.BranchesData
---@return gg.ui.Line
function M.row(r, width, now, name_w, up_w, mark_w, data)
  local l = line.new():add(" ")
  l:add(r.current and "● " or "  ", "GitlabGitHead")
  local hl = r.kind == "tag" and "GitlabRefTag" or (r.kind == "remote" and "GitlabGitRemote" or (r.current and "GitlabGitHead" or "GitlabBranchSource"))
  l:cell(r.name, name_w, hl):add("  ")
  if up_w > 0 then
    l:segments(upstream(r), up_w):add("  ")
  end
  if (mark_w or 0) > 0 then
    l:segments(marks(r, data or {}), mark_w):add("  ")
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
---@field default? string the default branch ("origin/main")
---@field default_local? string its local name ("main")
---@field mrs? table<string, integer> local branch -> the iid of its merged merge request (GitLab)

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
  local name_w, up_w, mark_w = 0, 0, 0
  for _, s in ipairs(data.sections) do
    for _, r in ipairs(s.refs) do
      name_w = math.max(name_w, text.width(r.name))
      up_w = math.max(up_w, format.width(upstream(r)))
      mark_w = math.max(mark_w, format.width(marks(r, data)))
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
        local is_local = s.key == "local"
        d:line(M.row(r, width, data.now, name_w, is_local and up_w or 0, is_local and mark_w or 0, data), { kind = "ref", ref = r, section = s.key })
      end
    end
  end
  return d
end

return M
