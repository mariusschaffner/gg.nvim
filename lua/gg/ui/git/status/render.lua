--- The git status view's header and content. Pure.
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local graph = require("gg.ui.git.graph")
local header = require("gg.ui.detail.header")
local intraline = require("gg.ui.diff.intraline")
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

local SIGN = { add = "+", delete = "-", context = " " }
local SIGN_HL = { add = "GitlabDiffAdd", delete = "GitlabDiffDelete" }
local LINE_HL = { add = "GitlabDiffAddLine", delete = "GitlabDiffDeleteLine" }
local TEXT_HL = { add = "GitlabDiffAddText", delete = "GitlabDiffDeleteText" }

--- Columns of an inline diff: it starts under the file's status letter.
M.DIFF_INDENT = 4
--- The fewest digits of the line numbers in an inline diff.
M.MIN_DIGITS = 2

--- Lines added and removed in `hunks`.
---@param hunks gg.DiffHunk[]
---@return integer added
---@return integer removed
function M.stats(hunks)
  local add, del = 0, 0
  for _, h in ipairs(hunks or {}) do
    for _, l in ipairs(h.lines) do
      if l.kind == "add" then
        add = add + 1
      elseif l.kind == "delete" then
        del = del + 1
      end
    end
  end
  return add, del
end

local function digits(hunks)
  local most = 0
  for _, h in ipairs(hunks) do
    most = math.max(most, h.old_start + h.old_count, h.new_start + h.new_count)
  end
  return math.max(M.MIN_DIGITS, #tostring(most))
end

local function rjust(n, w)
  local s = n and tostring(n) or ""
  return string.rep(" ", w - #s) .. s
end

-- the characters that changed inside a replaced line, per line index
local function changed(lines)
  local out = {}
  local i, n = 1, #lines
  while i <= n do
    if lines[i].kind == "delete" then
      local dels = i
      while i <= n and lines[i].kind == "delete" do
        i = i + 1
      end
      local adds = i
      while i <= n and lines[i].kind == "add" do
        i = i + 1
      end
      for k = 0, math.min(adds - dels, i - adds) - 1 do
        local a, b = intraline.ranges(text.clean(lines[dels + k].text), text.clean(lines[adds + k].text))
        if a then
          out[dels + k], out[adds + k] = a, b
        end
      end
    else
      i = i + 1
    end
  end
  return out
end

-- a hunk's header: its range, the function it is in, a rule to the edge
local function hunk_line(h, width)
  local l = line.new():add(string.rep(" ", M.DIFF_INDENT))
  local range = ("@@ -%d,%d +%d,%d @@"):format(h.old_start, h.old_count, h.new_start, h.new_count)
  l:add(range, "GitlabDiffHunk")
  local section = vim.trim(text.clean(h.section or ""))
  if section ~= "" then
    l:add(" "):add(text.truncate(section, math.max(1, width - l.cells - 4)), "GitlabGitHunkSection")
  end
  if width - l.cells > 2 then
    l:add(" " .. string.rep("─", width - l.cells - 1), "GitlabGitHunkRule")
  end
  return l
end

local function inline(d, item, exp, width)
  local lead = string.rep(" ", M.DIFF_INDENT)
  if exp.status == "loading" then
    d:text(lead .. "Loading…", "GitlabDetailMuted", { kind = "diff_note", item = item })
    return
  end
  if exp.status == "error" then
    d:text(lead .. (exp.err or "error"), "GitlabDetailError", { kind = "diff_note", item = item })
    return
  end
  if not exp.hunks or #exp.hunks == 0 then
    local why = exp.section and exp.section.binary and "binary file" or "no text changes"
    d:text(lead .. why, "GitlabDetailMuted", { kind = "diff_note", item = item })
    return
  end
  local w = digits(exp.hunks)
  for hi, h in ipairs(exp.hunks) do
    d:line(hunk_line(h, width), { kind = "hunk", item = item, hunk = hi })
    local marks = changed(h.lines)
    for li, dl in ipairs(h.lines) do
      local l = line.new():add(lead)
      l:add(rjust(dl.kind ~= "add" and dl.old_line or nil, w), "GitlabDiffLineNr"):add(" ")
      l:add(rjust(dl.kind ~= "delete" and dl.new_line or nil, w), "GitlabDiffLineNr"):add(" ")
      l:add(SIGN[dl.kind], SIGN_HL[dl.kind]):add(" ")
      local col = l.bytes
      l:add(text.clean(dl.text))
      local lnum = d:line(l, { kind = "diff", item = item, hunk = hi, line = li })
      if LINE_HL[dl.kind] then
        d:line_tint(lnum, LINE_HL[dl.kind])
      end
      for _, r in ipairs(marks[li] or {}) do
        table.insert(d.marks, { row = lnum - 1, col = col + r[1], end_col = col + r[2], hl = TEXT_HL[dl.kind], priority = 110 })
      end
    end
  end
end

local function item_line(item, width, now, exp, graph_row, graph_cells)
  local l = line.new():add("  ")
  if item.path then
    local open = exp ~= nil
    l:add(open and "▾ " or "▸ ", "GitlabDetailMuted")
    l:add(text.pad(item.letter, 4), format.letter_hl(item.letter))
    -- the stats of a shown diff, on the right
    local stats = {}
    if exp and exp.status == "ready" and exp.hunks and #exp.hunks > 0 then
      local add, del = M.stats(exp.hunks)
      stats = { { "+" .. add, "GitlabDiffAdd" }, { " " }, { "−" .. del, "GitlabDiffDelete" } }
    end
    local room = math.max(1, width - l.cells - (#stats > 0 and format.width(stats) + 2 or 0))
    local name = {}
    if item.orig_path then
      name = { { item.orig_path }, { " → ", "GitlabDetailMuted" } }
    end
    table.insert(name, { item.path, item.section == "untracked" and "GitlabGitUntracked" or nil })
    if #stats > 0 then
      l:segments(name, room)
      l:add("  ")
      for _, sg in ipairs(stats) do
        l:add(sg[1], sg[2])
      end
    else
      for _, sg in ipairs(name) do
        l:add(sg[1], sg[2])
      end
    end
  elseif item.stash then
    l:add("  "):add(text.pad(item.stash.ref, 11), "GitlabSha"):add(" ")
    l:add(text.truncate(item.stash.message, math.max(1, width - l.cells - 1)))
  elseif item.commit then
    local c = item.commit
    local age = format.age(c.committed_at, now)
    l:add("  ")
    if graph_row then
      for _, sg in ipairs(graph_row.segs) do
        l:add(sg[1], sg[2])
      end
      -- the shas line up
      l:add(string.rep(" ", (graph_cells or graph_row.width) - graph_row.width + 1))
    end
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
      local g
      if s.key == "commits" then
        g = graph.layout(vim.tbl_map(function(it)
          return it.commit
        end, s.items))
      end
      for i, item in ipairs(s.items) do
        local exp = data.expanded[item.key]
        d:line(item_line(item, width, data.now, exp, g and g.rows[i], g and g.cells), { kind = "item", item = item })
        if exp then
          inline(d, item, exp, width)
        end
      end
    end
  end
  return d
end

return M
