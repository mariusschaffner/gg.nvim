--- The git status view's header and content. Pure.
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local graph = require("gg.ui.git.graph")
local header = require("gg.ui.detail.header")
local hunks = require("gg.ui.git.hunks")
local line = require("gg.ui.lib.line")
local model = require("gg.ui.git.status.model")
local pipeline_status = require("gg.ui.lib.pipeline_status")
local progress = require("gg.ui.git.operation.progress")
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
---@field ahead? table<string, boolean> the shas of the commits not pushed yet
---@field rows? integer the rows the content has on screen: the recent commits fill what the other sections leave (at least `MIN_COMMITS`)

-- the header's label column: " Upstream  "
M.LABEL = 10

--- One labelled row of the header: what it is on the left (cut to fit),
--- its state right-aligned.
---
---   Head      main  1a2b3c4 Fix the parser                  2h ago
---@param label string
---@param left { [1]: string, [2]: string|nil }[]
---@param right { [1]: string, [2]: string|nil }[]
---@param width integer
---@return gg.ui.Line
function M.header_row(label, left, right, width)
  local l = line.new():add(" "):add(label, "GitlabDetailMuted"):pad_to(1 + M.LABEL)
  local rw = format.width(right)
  local room = width - l.cells - 1 - (rw > 0 and rw + 2 or 0)
  if room < 8 then
    -- too narrow for both: the state goes
    right, room = {}, width - l.cells - 1
  end
  l:segments(left, math.max(1, math.min(room, format.width(left))))
  if #right > 0 then
    l:pad_to(width - 1 - format.width(right))
    for _, c in ipairs(right) do
      l:add(c[1], c[2])
    end
  end
  return l
end

-- the branch's upstream state: "✓ up to date", "↑2 ↓1", "gone"
local function upstream_state(b)
  if b.ahead == nil then
    return { { "gone", "GitlabDetailError" } }
  end
  if b.ahead == 0 and (b.behind or 0) == 0 then
    return { { "✓ up to date", "GitlabDetailPositive" } }
  end
  local out = {}
  if b.ahead > 0 then
    table.insert(out, { ("↑%d"):format(b.ahead), "GitlabGitAhead" })
  end
  if (b.behind or 0) > 0 then
    if #out > 0 then
      table.insert(out, { " " })
    end
    table.insert(out, { ("↓%d"):format(b.behind), "GitlabGitBehind" })
  end
  return out
end

--- The header body and its border title: labelled rows, each with its
--- state right-aligned.
---
---   Head      main  1234567 first commit                    2h ago
---   Upstream  origin/main                                   ↑2 ↓1
---   GitLab    !12 Rotate the credentials           pipeline ✓ passed
---@param data gg.ui.git.StatusData
---@param width integer
---@return gg.ui.Doc body
---@return gg.ui.Chunk[] title
function M.header(data, width)
  local d = doc.new()
  local name = data.root:match("([^/]+)/*$") or data.root
  local b = data.status and data.status.branch
  if not b then
    d:text(" Loading…", "GitlabDetailMuted")
  else
    local left = {}
    if b.detached then
      table.insert(left, { "detached", "GitlabDetailMuted" })
    else
      table.insert(left, { b.head or "?", "GitlabGitHead" })
    end
    local right = {}
    if data.head then
      table.insert(left, { "  " })
      table.insert(left, { data.head.short_sha, "GitlabSha" })
      table.insert(left, { " " .. data.head.subject })
      local ago = format.ago(data.head.committed_at, data.now)
      if ago ~= "" then
        table.insert(right, { ago, "GitlabDetailMuted" })
      end
    elseif not b.oid then
      table.insert(right, { "no commits yet", "GitlabDetailMuted" })
    end
    if data.operation then
      if #right > 0 then
        table.insert(right, 1, { " · ", "GitlabDetailMuted" })
      end
      table.insert(right, 1, { data.operation, "GitlabDetailError" })
    end
    d:line(M.header_row("Head", left, right, width))
    if not b.detached and b.oid then
      if b.upstream then
        d:line(M.header_row("Upstream", { { b.upstream, "GitlabGitRemote" } }, upstream_state(b), width))
      else
        d:line(M.header_row("Upstream", { { "none", "GitlabDetailMuted" } }, {}, width))
      end
    end
  end
  if data.gitlab then
    d:line(M.gitlab_line(data.gitlab, b and b.oid or nil, width))
  end
  local title = header.border_title(width, "git › ", name, { { format.home(data.root) } })
  return d, title
end

--- The header's GitLab row: the branch's merge request, its pipeline
--- right-aligned.
---
---   GitLab    !12 Rotate the credentials           pipeline ✓ passed
---   GitLab    no merge request            pipeline ◐ running (1a2b3c4d)
---
--- The pipeline's short sha shows when it ran for another commit than HEAD.
---@param gl gg.ui.git.GitlabState
---@param head string|nil the sha of HEAD
---@param width integer
---@return gg.ui.Line
function M.gitlab_line(gl, head, width)
  if gl.status == "loading" and not gl.mr and not gl.pipeline then
    return M.header_row("GitLab", { { "loading…", "GitlabDetailMuted" } }, {}, width)
  end
  if gl.status == "error" and not gl.mr and not gl.pipeline then
    return M.header_row("GitLab", { { gl.err or "error", "GitlabDetailError" } }, {}, width)
  end
  local right = {}
  local p = gl.pipeline
  if p then
    local icon, hl = pipeline_status.icon(p.status)
    table.insert(right, { "pipeline ", "GitlabDetailMuted" })
    table.insert(right, { icon .. " " .. pipeline_status.word(p.status), hl })
    if p.sha and head and p.sha ~= head then
      table.insert(right, { " (" .. (p.short_sha or p.sha:sub(1, 8)) .. ")", "GitlabDetailMuted" })
    end
  end
  local left = {}
  local mr = gl.mr
  if mr then
    table.insert(left, { "!" .. mr.iid, "GitlabDetailRef" })
    table.insert(left, { " " })
    if mr.draft then
      table.insert(left, { "Draft: ", "GitlabDraft" })
    end
    table.insert(left, { mr.title or "" })
  else
    table.insert(left, { "no merge request", "GitlabDetailMuted" })
  end
  return M.header_row("GitLab", left, right, width)
end

--- Columns of an inline diff: it starts under the file's status letter.
M.DIFF_INDENT = 4
--- The fewest recent commits shown; more when the window has room.
M.MIN_COMMITS = 10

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
  hunks.render(d, exp.hunks, {
    indent = M.DIFF_INDENT,
    width = width,
    info = function(hi, li)
      if li then
        return { kind = "diff", item = item, hunk = hi, line = li }
      end
      return { kind = "hunk", item = item, hunk = hi }
    end,
  })
end

local function item_line(item, width, now, exp, graph_row, graph_cells)
  if item.progress then
    return progress.line(item.progress, width)
  end
  local l = line.new():add("  ")
  if item.path then
    local open = exp ~= nil
    l:add(open and "▾ " or "▸ ", "GitlabDetailMuted")
    l:add(text.pad(item.letter, 4), format.letter_hl(item.letter))
    -- the stats of a shown diff, on the right
    local stats = {}
    if exp and exp.status == "ready" and exp.hunks and #exp.hunks > 0 then
      stats = hunks.stat_segments(hunks.stats(exp.hunks))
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
    format.subject(l, c, math.max(1, width - l.cells - text.width(age) - 2), item.incoming)
    if age ~= "" then
      l:add(" "):add(age, "GitlabDetailMuted")
    end
  end
  return l
end

--- How many of `count` recent commits to show when `used` lines come
--- before their rows and the content has `rows` rows on screen: as many as
--- fit, at least `MIN_COMMITS` (all of them without `rows`).
---@param count integer
---@param used integer
---@param rows integer|nil
---@return integer
function M.commits_shown(count, used, rows)
  if not rows then
    return count
  end
  return math.min(count, math.max(M.MIN_COMMITS, rows - used))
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
    local items = s.items
    local g
    if s.key == "commits" then
      -- the rows left below the section's title
      items = vim.list_slice(items, 1, M.commits_shown(#items, #d.lines + 1, data.rows))
      -- against the upstream: the incoming commits (first) come down into
      -- HEAD, the commits not pushed branch away
      local head, incoming = {}, {}
      for _, it in ipairs(items) do
        table.insert(it.incoming and incoming or head, it.commit)
      end
      g = graph.layout(graph.upstream(head, incoming, data.ahead))
    end
    local l = line.new():add(" "):add(folded and "▸ " or "▾ ", "GitlabDetailMuted")
    l:add(s.title, "GitlabGitSection"):add(" "):add(s.count or tostring(#items), "GitlabDetailMuted")
    d:line(l, { kind = "section", section = s.key })
    if not folded then
      for i, item in ipairs(items) do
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
