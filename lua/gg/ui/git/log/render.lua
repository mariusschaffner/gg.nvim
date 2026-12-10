--- The git log screen: one row per commit, with the commit graph. Pure.
---
---   ●   1a2b3c4  HEAD → main origin/main  Subject of the commit   Test User   2h
---   ○─╮ 5d6e7f8  Merge branch 'topic'                             Test User   3h
---   │ ● 9a0b1c2  The topic's commit                               Test User   4h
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

---@class gg.ui.git.LogData
---@field root string
---@field rev string|nil the revision shown (nil: HEAD)
---@field all boolean|nil every branch (and tag and remote branch), not only `rev`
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
---@field marked? gg.git.Commit the commit marked to compare (`m`)

--- One commit's row, exactly `width` cells (author and age on the right).
--- With `pipelines`, the commit's pipeline icon follows the sha (a blank
--- when it has none). With `graph`, its row of the graph comes first,
--- padded to `graph_cells` so the shas line up; a commit not pulled yet
--- has a dimmed subject.
---@param c gg.git.Commit
---@param width integer
---@param now integer
---@param pipelines? table<string, gg.Pipeline>
---@param graph_row? gg.ui.git.GraphRow
---@param graph_cells? integer
---@param marked? boolean marked to compare (`m`): a bar in the first cell
---@return gg.ui.Line
function M.row(c, width, now, pipelines, graph_row, graph_cells, marked)
  local l = line.new()
  if marked then
    l:add("▌", "GitlabGitMarked")
  else
    l:add(" ")
  end
  if graph_row then
    for _, sg in ipairs(graph_row.segs) do
      l:add(sg[1], sg[2])
    end
    l:add(string.rep(" ", (graph_cells or graph_row.width) - graph_row.width + 1))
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
  local room = math.max(1, width - l.cells - (2 + M.AUTHOR_WIDTH + 1 + M.AGE_WIDTH))
  -- a file's history: where the commit renamed the file
  local renamed = c.old_path and c.path and c.old_path ~= c.path and ("  ← " .. c.old_path) or nil
  local note = renamed and math.min(text.width(renamed), math.floor(room / 2)) or 0
  format.subject(l, c, room - note, graph_row ~= nil and graph_row.side == "behind")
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
  local title = header.border_title(width, "git › " .. name .. " › ", data.follow and "history" or "log", { { data.all and "all branches" or (data.rev or "HEAD") } })
  return d, title
end

--- The commits to draw and the graph's options: a file's history is one
--- line; a log of HEAD shows the
--- commits not pulled yet above it, coming down into HEAD, and the commits
--- not pushed branched away; a log of every branch only colours them.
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
  if not up then
    return data.commits, nil
  end
  if data.all then
    local side = {}
    for sha in pairs(up.ahead) do
      side[sha] = "ahead"
    end
    for _, c in ipairs(up.incoming) do
      side[c.sha] = "behind"
    end
    return data.commits, { side = side }
  end
  return graph.upstream(data.commits, up.incoming, up.ahead)
end

--- The rows: `{ kind = "commit", commit, incoming }` per commit, `{ kind = "more" }`
--- for the last row while there are more.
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
  for i, c in ipairs(commits) do
    local side = g.rows[i].side
    local orig = rawget(c, "original") or c
    d:line(M.row(c, width, data.now, data.pipelines, g.rows[i], g.cells, data.marked ~= nil and orig.sha == data.marked.sha), { kind = "commit", commit = rawget(c, "original") or c, incoming = side == "behind" or nil })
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
