--- The git log screen: one row per commit, with the commit graph. Pure.
---
---   ◌──── working tree  ·······  2 staged · 1 unstaged
---   ○─┬── main ↑3       5d6e7f8  Merge branch 'topic'    Test User   3h
---   │ ●── topic         9a0b1c2  The topic's commit      Test User   4h
---   ●─╯                 1a2b3c4  Subject of the commit   Test User   2d
---
--- By date (`by_date`), a rule separates today, yesterday, the last days.
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local graph = require("gg.ui.git.graph")
local header = require("gg.ui.detail.header")
local line = require("gg.ui.lib.line")
local pipeline_status = require("gg.ui.lib.pipeline_status")
local text = require("gg.ui.lib.text")

local M = {}

M.AUTHOR_WIDTH = 16
M.AGE_WIDTH = 4
--- The label column is at most this wide, ...
M.LABELS_WIDTH = 24
--- ... and there is none when it would leave the subjects less than this:
--- the labels then come before the subject.
M.MIN_SUBJECT = 30
--- The cells of the line between the graph and a label.
M.LEAD = 2

-- the author and the age, with the blanks around them
local TAIL = 2 + M.AUTHOR_WIDTH + 1 + M.AGE_WIDTH

---@class gg.ui.git.LogWorktree how many files changed
---@field staged integer
---@field unstaged integer
---@field untracked integer
---@field conflicts integer

---@class gg.ui.git.LogData
---@field root string
---@field rev string|nil the revision shown (nil: HEAD)
---@field all boolean|nil every branch (and tag and remote branch), not only `rev`
---@field by_date boolean|nil the commits by date, not a branch's together
---@field worktree gg.ui.git.LogWorktree|nil the changes in the working tree (nil: clean, or HEAD's place is not in this log)
---@field paths string[]|nil only commits that touch these
---@field follow boolean|nil the history of `paths[1]` across renames
---@field branch gg.git.StatusBranch|nil for the header
---@field commits gg.git.Commit[]
---@field status "loading"|"ready"|"error"
---@field more boolean another page can be loaded
---@field loading_more boolean
---@field err string|nil
---@field now integer
---@field more_key? string the key that loads more, for the last row
---@field upstream? gg.ui.git.Upstream what HEAD and its upstream do not share (a log of HEAD, or of every branch)
---@field pipelines? table<string, gg.Pipeline> each commit's latest pipeline, by sha (nil: no pipeline column)
---@field marked? gg.git.Commit the commit marked to compare (`dm`)

-- the graph's cells and the label column (or, without one, the graph and a
-- blank): a commit with labels is tied to them by a line in its lane's colour
local function graph_cells_of(l, row, cells, labels, labels_width)
  local start = l.cells
  local tied = labels_width and #labels > 0
  for _, sg in ipairs(tied and graph.leader(row, cells, M.LEAD) or row.segs) do
    l:add(sg[1], sg[2])
  end
  if not labels_width or labels_width == 0 then
    l:pad_to(start + cells + 1)
    return
  end
  l:pad_to(start + cells + M.LEAD)
  l:segments(labels, labels_width):add(" ")
end

--- One commit's row, exactly `width` cells (author and age on the right).
--- With `pipelines`, the commit's pipeline icon follows the sha (a blank
--- when it has none). With `graph`, its row of the graph comes first,
--- padded to `graph_cells` so the shas line up; a commit not pulled yet
--- has a dimmed subject. The labels (branches, tags) are in a column of
--- their own between the graph and the sha (`opts.labels_width`), or
--- without one before the subject.
---@param c gg.git.Commit
---@param width integer
---@param now integer
---@param pipelines? table<string, gg.Pipeline>
---@param graph_row? gg.ui.git.GraphRow
---@param graph_cells? integer
---@param marked? boolean marked to compare (`dm`): a bar in the first cell
---@param opts? { labels_width?: integer, branch?: gg.git.StatusBranch, indent?: integer } `indent`: blanks before the row (default 1)
---@return gg.ui.Line
function M.row(c, width, now, pipelines, graph_row, graph_cells, marked, opts)
  opts = opts or {}
  local column = graph_row and opts.labels_width or nil
  local lane = graph_row and graph_row.hl or "GitlabGitGraph1"
  local l = line.new()
  if marked then
    l:add("▌", "GitlabGitMarked")
  end
  l:pad_to(opts.indent or 1)
  if graph_row then
    local labels = column and format.labels(c.refs, lane, column, opts.branch, graph_row.merged) or {}
    graph_cells_of(l, graph_row, graph_cells or graph_row.width, labels, column)
  end
  l:add(c.short_sha, "GitlabSha"):add("  ")
  if pipelines then
    local p = pipelines[c.sha]
    if p then
      local icon, hl = pipeline_status.icon(p.status)
      l:add(icon, hl)
    else
      l:add(" ")
    end
    l:add(" ")
  end
  local room = math.max(1, width - l.cells - TAIL)
  -- a file's history: where the commit renamed the file
  local renamed = c.old_path and c.path and c.old_path ~= c.path and ("  ← " .. c.old_path) or nil
  local note = renamed and math.min(text.width(renamed), math.floor(room / 2)) or 0
  room = room - note
  if not column then
    local labels = format.labels(c.refs, lane, math.floor(room / 2) - 1, opts.branch, graph_row and graph_row.merged)
    local used = math.min(format.width(labels), math.max(0, math.floor(room / 2) - 1))
    if used > 0 then
      l:segments(labels, used):add(" ")
      room = room - used - 1
    end
  end
  local muted = #c.parents > 1 or (graph_row ~= nil and graph_row.side == "behind")
  l:cell(c.subject, math.max(1, room), muted and "GitlabDetailMuted" or nil)
  if note > 0 then
    l:cell(renamed, note, "GitlabDetailMuted")
  end
  l:add("  ")
  l:cell(c.author.name, M.AUTHOR_WIDTH, "GitlabGitAuthor")
  l:add(" ")
  local age = format.age(c.committed_at, now)
  l:add(string.rep(" ", math.max(0, M.AGE_WIDTH - text.width(age))))
  l:add(age, "GitlabDetailMuted")
  return l
end

--- What the working tree has: the changed files by kind, or nil when it is
--- clean. A file can be both staged and unstaged.
---@param entries gg.git.StatusEntry[]
---@return gg.ui.git.LogWorktree|nil
function M.worktree(entries)
  local w = { staged = 0, unstaged = 0, untracked = 0, conflicts = 0 }
  for _, e in ipairs(entries) do
    if e.conflicted then
      w.conflicts = w.conflicts + 1
    elseif e.kind == "untracked" then
      w.untracked = w.untracked + 1
    elseif e.kind ~= "ignored" then
      w.staged = w.staged + (e.staged and 1 or 0)
      w.unstaged = w.unstaged + (e.unstaged and 1 or 0)
    end
  end
  return w.staged + w.unstaged + w.untracked + w.conflicts > 0 and w or nil
end

M.WORKTREE = "working tree"

-- the working tree's row, above the commits
local function worktree_line(w, width, row, cells, labels_width, sha_cells)
  local l = line.new():add(" ")
  local label = { { " " .. M.WORKTREE .. " ", "GitlabGitLabel" .. row.hl:match("^GitlabGitGraph(.+)$") } }
  graph_cells_of(l, row, cells, label, labels_width)
  if not labels_width then
    l:add(label[1][1], label[1][2]):add(" ")
  else
    l:add(string.rep("·", sha_cells), "GitlabDetailMuted"):add("  ")
  end
  local segs = {}
  for _, p in ipairs({
    { w.conflicts, w.conflicts == 1 and "conflict" or "conflicts", "GitlabGitConflict" },
    { w.staged, "staged", "GitlabGitAdded" },
    { w.unstaged, "unstaged", "GitlabGitModified" },
    { w.untracked, "untracked", "GitlabGitUntracked" },
  }) do
    if p[1] > 0 then
      if #segs > 0 then
        table.insert(segs, { " · ", "GitlabDetailMuted" })
      end
      table.insert(segs, { ("%d %s"):format(p[1], p[2]), p[3] })
    end
  end
  return l:segments(segs, math.max(1, width - l.cells))
end

-- a line between two rows where a new group of days starts; the lanes go
-- on through it
local function day_rule(label, width, above, cells)
  local l = line.new():add(" ")
  for _, sg in ipairs(above) do
    l:add(sg[1], sg[2])
  end
  l:pad_to(1 + cells + M.LEAD)
  local tail = 4
  local rule = width - l.cells - text.width(label) - 2 - tail
  l:add(string.rep("─", math.max(1, rule)), "GitlabGitLogRule")
  l:add(" " .. label .. " ", "GitlabDetailMuted")
  return l:add(string.rep("─", tail), "GitlabGitLogRule")
end

--- The header: the branch line, and the paths when the log is of files.
---@param data gg.ui.git.LogData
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
  if data.follow then
    local l = line.new():add(" "):add(text.truncate(data.paths[1], math.max(1, width - 30)), "GitlabDetailTitle")
    l:add("  its history, across renames", "GitlabDetailMuted")
    d:line(l)
  elseif data.paths and #data.paths > 0 then
    d:text(" " .. text.truncate(table.concat(data.paths, ", "), math.max(1, width - 2)), "GitlabDetailMuted")
  end
  local name = data.root:match("([^/]+)/*$") or data.root
  local title = header.border_title(width, "git › " .. name .. " › ", data.follow and "history" or "log", { { (data.all and "all branches" or (data.rev or "HEAD")) .. (data.by_date and " · by date" or "") } })
  return d, title
end

--- The commits to draw and the graph's options: a file's history is one
--- line; a log of HEAD shows the
--- commits not pulled yet above it, coming down into HEAD, and the commits
--- not pushed branched away. A log of every branch keeps the current
--- one in the first lane and only marks the commits not pulled.
---@param data gg.ui.git.LogData
---@return gg.git.Commit[]
---@return gg.ui.git.GraphOpts|nil
function M.graph_input(data)
  if data.follow then
    -- git does not rewrite parents with --follow: a file's history is drawn
    -- as one line, each commit on the one below it
    local out = {}
    for i, c in ipairs(data.commits) do
      local nxt = data.commits[i + 1]
      local parents = nxt and { nxt.sha } or (data.more and c.parents or {})
      out[i] = setmetatable({ parents = parents, original = c }, { __index = c })
    end
    return out, nil
  end
  local up = data.upstream
  if data.all then
    local side, head = {}, nil
    for _, c in ipairs(up and up.incoming or {}) do
      side[c.sha] = "behind"
    end
    for _, c in ipairs(data.commits) do
      for _, r in ipairs(c.refs or {}) do
        head = head or (r.kind == "head" and c.sha or nil)
      end
    end
    return data.commits, { side = side, marks_only = true, reserve = head and { head } or nil, worktree = data.worktree and head or nil }
  end
  local commits, opts = data.commits, nil
  if up then
    commits, opts = graph.upstream(commits, up.incoming, up.ahead)
  end
  if data.worktree and data.commits[1] then
    opts = opts or {}
    opts.worktree = data.commits[1].sha
  end
  return commits, opts
end

--- The width of the label column: the widest labels of the commits, at most
--- `LABELS_WIDTH`; 0 when there are none, nil when the window is too narrow
--- for a column.
---@param data { branch?: gg.git.StatusBranch, pipelines?: table<string, gg.Pipeline> }
---@param commits gg.git.Commit[]
---@param g gg.ui.git.Graph
---@param width integer
---@return integer|nil
function M.labels_width(data, commits, g, width)
  local w = g.worktree and #M.WORKTREE + 2 or 0
  for i, c in ipairs(commits) do
    w = math.max(w, format.width(format.labels(c.refs, g.rows[i].hl, M.LABELS_WIDTH, data.branch, g.rows[i].merged)))
  end
  w = math.min(w, M.LABELS_WIDTH)
  if w == 0 then
    return 0
  end
  local sha = commits[1] and text.width(commits[1].short_sha) or 7
  local room = width - (1 + g.cells + M.LEAD + w + 1 + sha + 2 + (data.pipelines and 2 or 0) + TAIL)
  return room >= M.MIN_SUBJECT and w or nil
end

--- The rows: `{ kind = "commit", commit, incoming }` per commit, `{ kind = "more" }`
--- for the last row while there are more.
--- The working tree's row is `{ kind = "worktree" }`.
---@param data gg.ui.git.LogData
---@param width integer
---@return gg.ui.Doc
function M.content(data, width)
  local d = doc.new()
  if data.status == "error" and #data.commits == 0 then
    d:text(" " .. (data.err or "error"), "GitlabDetailError")
    return d
  end
  if data.status == "loading" and #data.commits == 0 then
    d:text(" Loading…", "GitlabDetailMuted")
    return d
  end
  if #data.commits == 0 then
    d:text(" No commits yet", "GitlabDetailMuted")
    return d
  end
  local commits, opts = M.graph_input(data)
  local g = graph.layout(commits, opts)
  local labels_width = M.labels_width(data, commits, g, width)
  local row_opts = { labels_width = labels_width, branch = data.branch }
  if g.worktree then
    d:line(worktree_line(data.worktree, width, g.worktree, g.cells, labels_width, text.width(commits[1].short_sha)), { kind = "worktree" })
  end
  local oldest = 0
  for i, c in ipairs(commits) do
    local side = g.rows[i].side
    local orig = rawget(c, "original") or c
    if data.by_date and side ~= "behind" then
      local label, age = format.day(c.committed_at, data.now)
      if age > oldest then
        oldest = age
        d:line(day_rule(label, width, g.rows[i].above, g.cells), { kind = "rule" })
      end
    end
    d:line(M.row(c, width, data.now, data.pipelines, g.rows[i], g.cells, data.marked ~= nil and orig.sha == data.marked.sha, row_opts), { kind = "commit", commit = orig, incoming = side == "behind" or nil })
  end
  if data.loading_more then
    d:text(" Loading more…", "GitlabDetailMuted", { kind = "more" })
  elseif data.more then
    local k = data.more_key and ("[" .. data.more_key .. "] more") or "more"
    d:text(" " .. k, "GitlabDetailMuted", { kind = "more" })
  end
  return d
end

return M
