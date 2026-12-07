--- The git status view's header and content. Pure.
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local header = require("gg.ui.detail.header")
local line = require("gg.ui.lib.line")
local model = require("gg.ui.git.status.model")
local pipeline_status = require("gg.ui.lib.pipeline_status")
local text = require("gg.ui.lib.text")

local M = {}

---@class gg.ui.git.Expanded an inline diff under a file row
---@field status "loading"|"ready"|"error"
---@field hunks? gg.DiffHunk[]
---@field section? gg.DiffSection
---@field err? string

---@class gg.ui.git.GitlabState the current branch on GitLab
---@field status "loading"|"ready"|"error"
---@field branch string
---@field mr gg.MergeRequest|nil its open merge request
---@field pipeline gg.Pipeline|nil the merge request's head pipeline, else the branch's latest
---@field err string|nil

---@class gg.ui.git.StatusData
---@field root string
---@field status gg.git.Status|nil nil while loading
---@field head gg.git.Commit|nil
---@field operation string|nil "merging", ...
---@field sections gg.ui.git.Section[]
---@field folded table<string, boolean> section key -> folded
---@field expanded table<string, gg.ui.git.Expanded> item key -> its inline diff
---@field err string|nil
---@field now integer
---@field gitlab gg.ui.git.GitlabState|nil nil: no GitLab project for the repository

--- The header body and its border title.
---@param data gg.ui.git.StatusData
---@param width integer
---@return gg.ui.Doc body
---@return gg.ui.Chunk[] title
function M.header(data, width)
  local d = doc.new()
  local name = data.root:match("([^/]+)/*$") or data.root
  if data.status then
    d:segments(vim.list_extend({ { " " } }, format.branch(data.status.branch)))
  else
    d:text(" Loading…", "GitlabDetailMuted")
  end
  if data.head then
    local l = line.new():add(" ")
    l:add(data.head.short_sha, "GitlabSha"):add(" ")
    local ago = format.ago(data.head.committed_at, data.now)
    local tail = (ago ~= "" and (" · " .. ago) or "") .. (data.operation and (" · " .. data.operation) or "")
    local room = math.max(10, width - l.cells - text.width(tail) - 1)
    l:add(text.truncate(data.head.subject, room))
    l:add(tail, data.operation and "GitlabDetailError" or "GitlabDetailMuted")
    d:line(l)
  elseif data.operation then
    d:text(" " .. data.operation, "GitlabDetailError")
  end
  if data.gitlab then
    d:line(M.gitlab_line(data.gitlab, data.status and data.status.branch.oid or nil, width))
  end
  local title = header.border_title(width, "git › ", name, { { format.home(data.root) } })
  return d, title
end

--- The header's GitLab line: the branch's merge request and pipeline.
---
---   !12 Rotate the credentials · ✓ passed
---   No merge request · ◐ running (1a2b3c4d)
---
--- The pipeline's short sha shows when it ran for another commit than HEAD.
---@param gl gg.ui.git.GitlabState
---@param head string|nil the sha of HEAD
---@param width integer
---@return gg.ui.Line
function M.gitlab_line(gl, head, width)
  local l = line.new():add(" ")
  if gl.status == "loading" and not gl.mr and not gl.pipeline then
    return l:add("GitLab: loading…", "GitlabDetailMuted")
  end
  if gl.status == "error" and not gl.mr and not gl.pipeline then
    return l:add(text.truncate("GitLab: " .. (gl.err or "error"), math.max(1, width - 2)), "GitlabDetailMuted")
  end
  local tail = {}
  local p = gl.pipeline
  if p then
    local icon, hl = pipeline_status.icon(p.status)
    table.insert(tail, { " · ", "GitlabDetailMuted" })
    table.insert(tail, { icon .. " " .. pipeline_status.word(p.status), hl })
    if p.sha and head and p.sha ~= head then
      table.insert(tail, { " (" .. (p.short_sha or p.sha:sub(1, 8)) .. ")", "GitlabDetailMuted" })
    end
  end
  local mr = gl.mr
  if mr then
    l:add("!" .. mr.iid, "GitlabDetailRef"):add(" ")
    if mr.draft then
      l:add("Draft: ", "GitlabDraft")
    end
    l:add(text.truncate(mr.title or "", math.max(1, width - l.cells - format.width(tail) - 1)))
  else
    l:add("No merge request", "GitlabDetailMuted")
  end
  for _, c in ipairs(tail) do
    l:add(c[1], c[2])
  end
  return l
end

local DIFF_HL = { add = "GitlabDiffAdd", delete = "GitlabDiffDelete", context = nil }
local MARK = { add = "+", delete = "-", context = " " }

local function inline(d, item, exp, width)
  if exp.status == "loading" then
    d:text("      Loading…", "GitlabDetailMuted", { kind = "diff_note", item = item })
    return
  end
  if exp.status == "error" then
    d:text("      " .. (exp.err or "error"), "GitlabDetailError", { kind = "diff_note", item = item })
    return
  end
  if not exp.hunks or #exp.hunks == 0 then
    local why = exp.section and exp.section.binary and "binary file" or "no text changes"
    d:text("      " .. why, "GitlabDetailMuted", { kind = "diff_note", item = item })
    return
  end
  for hi, h in ipairs(exp.hunks) do
    d:line(line.new():add("      "):add(text.truncate(h.header, math.max(1, width - 6)), "GitlabDiffHunk"), { kind = "hunk", item = item, hunk = hi })
    for li, l in ipairs(h.lines) do
      local s = text.clean(MARK[l.kind] .. l.text)
      d:line(line.new():add("      "):add(s, DIFF_HL[l.kind]), { kind = "diff", item = item, hunk = hi, line = li })
    end
  end
end

local function item_line(item, width, now)
  local l = line.new():add("   ")
  if item.path then
    l:add(text.pad(item.letter, 4), format.letter_hl(item.letter))
    if item.orig_path then
      l:add(item.orig_path):add(" → ", "GitlabDetailMuted")
    end
    l:add(item.path, item.section == "untracked" and "GitlabGitUntracked" or nil)
  elseif item.stash then
    l:add(text.pad(item.stash.ref, 11), "GitlabSha"):add(" ")
    l:add(text.truncate(item.stash.message, math.max(1, width - l.cells - 1)))
  elseif item.commit then
    local c = item.commit
    local age = format.age(c.committed_at, now)
    l:add(c.short_sha, "GitlabSha"):add("  ")
    format.subject(l, c, math.max(1, width - l.cells - text.width(age) - 2))
    if age ~= "" then
      l:add(" "):add(age, "GitlabDetailMuted")
    end
  end
  return l
end

--- The content: sections with their items and inline diffs. Every line's
--- metadata says what it is: `{ kind = "section", section }`, `{ kind =
--- "item", item }`, `{ kind = "hunk", item, hunk }`, `{ kind = "diff",
--- item, hunk, line }`.
---@param data gg.ui.git.StatusData
---@param width integer
---@return gg.ui.Doc
function M.content(data, width)
  local d = doc.new()
  if data.err and not data.status then
    d:text(" " .. data.err, "GitlabDetailError")
    return d
  end
  if not data.status then
    d:text(" Loading…", "GitlabDetailMuted")
    return d
  end
  if model.clean(data.sections) then
    d:text(" Nothing to commit, working tree clean", "GitlabDetailMuted")
    d:blank()
  end
  for si, s in ipairs(data.sections) do
    if si > 1 then
      d:blank()
    end
    local folded = data.folded[s.key]
    local l = line.new():add(" "):add(folded and "▸ " or "▾ ", "GitlabDetailMuted")
    l:add(s.title, "GitlabGitSection"):add(" "):add(tostring(#s.items), "GitlabDetailMuted")
    d:line(l, { kind = "section", section = s.key })
    if not folded then
      for _, item in ipairs(s.items) do
        d:line(item_line(item, width, data.now), { kind = "item", item = item })
        local exp = data.expanded[item.key]
        if exp then
          inline(d, item, exp, width)
        end
      end
    end
  end
  return d
end

return M
