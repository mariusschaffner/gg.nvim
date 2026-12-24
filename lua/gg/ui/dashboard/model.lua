--- What the dashboard shows: the user's to-dos and merge requests as one
--- inbox, given out to the projects they are in; the projects in the order
--- they need attention; the filter; the wall's columns and moving on it. Pure.
local date = require("gg.ui.lib.date")
local filter = require("gg.ui.lib.filter")
local pipeline_status = require("gg.ui.lib.pipeline_status")

local M = {}

--- The days of a project's commit activity.
M.DAYS = 14
--- The wall: the narrowest tile, the space between two, the most columns.
M.TILE_MIN = 44
M.GAP = 1
M.COLUMNS_MAX = 3

---@alias gg.ui.dashboard.Why "failed"|"conflict"|"changes"|"review"|"mention"|"approved"|"reviewed"|"assigned"|"to-do"|"yours"

-- why an item is in the inbox, the most urgent first
local RANK = {
  failed = 1,
  conflict = 2,
  changes = 3,
  review = 4,
  mention = 5,
  approved = 6,
  reviewed = 7,
  assigned = 8,
  ["to-do"] = 9,
  yours = 10,
}

-- GitLab's to-do actions (the others are a "to-do")
local WHY = {
  build_failed = "failed",
  unmergeable = "conflict",
  review_requested = "review",
  approval_required = "review",
  -- somebody's review of the user's merge request (GitLab 19: by its outcome)
  review_changes_requested = "changes",
  review_approved = "approved",
  review_submitted = "reviewed",
  mentioned = "mention",
  directly_addressed = "mention",
  assigned = "assigned",
}

local SIGIL = { merge_request = "!", issue = "#", work_item = "#", epic = "&" }

---@class gg.ui.dashboard.Item one thing in the inbox: every to-do about it, and the merge request when it is the user's
---@field key string
---@field why gg.ui.dashboard.Why the most urgent reason
---@field waiting boolean it waits for the user (else it is only theirs)
---@field kind string "merge_request", "issue", "commit", …
---@field host string
---@field project string|nil full path (of the group, for an epic)
---@field iid integer|nil
---@field ref string "!12", "#3", "" for what has no number
---@field title string
---@field from string|nil who asked: a username
---@field at integer unix time of the newest to-do, or of the merge request's last update
---@field url string|nil
---@field todos integer[] the to-dos behind it, for "done"

---@class gg.ui.dashboard.Local what git says about a clone
---@field branch string|nil
---@field sha string|nil short sha when detached
---@field changed integer paths changed
---@field ahead integer
---@field behind integer
---@field last integer|nil unix time of the last commit
---@field activity integer[] commits per day, the oldest first (`DAYS`)

---@class gg.ui.dashboard.Project
---@field root string
---@field folder string its path below the folder that was searched
---@field target gg.ui.Target|false|nil its GitLab project; false: none; nil: not known yet
---@field git gg.ui.dashboard.Local|nil
---@field git_err string|nil
---@field pipeline gg.Pipeline|false|nil the branch's latest; false: none; nil: not known yet

---@class gg.ui.dashboard.Tile
---@field id string
---@field kind "project"|"others"
---@field name string
---@field note string|nil what tells it from another of the same name: the group, or the folder of a second clone
---@field project gg.ui.dashboard.Project|nil
---@field items gg.ui.dashboard.Item[]
---@field level "failed"|"waiting"|"own"|"none" what its count is coloured by
---@field row integer place on the wall, 1-based
---@field col integer
---@field span integer columns

local function same(a, b)
  return type(a) == "string" and type(b) == "string" and a:lower() == b:lower()
end

local function key_of(host, project, kind, id)
  return table.concat({ host:lower(), tostring(project or ""):lower(), kind, tostring(id) }, "|")
end

local function failed(pipeline)
  return pipeline and pipeline_status.icon_class(pipeline.status) == "failed" or false
end

--- The inbox of one host: one item for everything there is about an issue or
--- a merge request, the most urgent reason first, then the newest.
---@param host string
---@param todos gg.Todo[] pending ones
---@param mrs gg.MergeRequest[] the user's open merge requests
---@param pipelines table<string, gg.Pipeline> head pipelines by `mr_key`
---@return gg.ui.dashboard.Item[]
function M.inbox(host, todos, mrs, pipelines)
  local out, by = {}, {}
  local function item(key, new)
    if not by[key] then
      by[key] = new
      new.key, new.host, new.todos = key, host, {}
      table.insert(out, new)
    end
    return by[key]
  end
  local function because(it, why)
    if not it.why or RANK[why] < RANK[it.why] then
      it.why = why
    end
  end
  for _, t in ipairs(todos) do
    local project, target = t.project or t.group, t.target or {}
    local kind = t.target_type or "to-do"
    local it = item(key_of(host, project, kind, target.iid or t.target_url or t.id), {
      kind = kind,
      project = project,
      iid = target.iid,
      ref = target.iid and (SIGIL[kind] or "") .. target.iid or "",
      title = target.title or t.body or "",
      from = t.author and t.author.username or nil,
      url = t.target_url or target.web_url,
      at = 0,
    })
    because(it, WHY[t.action] or "to-do")
    it.at = math.max(it.at, date.parse_time(t.created_at) or 0)
    table.insert(it.todos, t.id)
  end
  for _, mr in ipairs(mrs) do
    local key = key_of(host, mr.project, "merge_request", mr.iid)
    local it = item(key, {
      kind = "merge_request",
      project = mr.project,
      iid = mr.iid,
      ref = "!" .. mr.iid,
      title = mr.title or "",
      from = mr.author and mr.author.username or nil,
      url = mr.web_url,
      at = date.parse_time(mr.updated_at) or 0,
    })
    if failed(pipelines[M.mr_key(mr.project, mr.iid)]) then
      because(it, "failed")
    elseif mr.has_conflicts then
      because(it, "conflict")
    else
      because(it, "yours")
    end
  end
  for _, it in ipairs(out) do
    it.waiting = it.why ~= "yours"
  end
  M.sort_items(out)
  return out
end

--- The key a merge request's pipeline is kept under.
---@param project string|nil
---@param iid integer
---@return string
function M.mr_key(project, iid)
  return ("%s!%d"):format(tostring(project or ""):lower(), iid)
end

--- Sort items: the most urgent reason first, then the newest.
---@param items gg.ui.dashboard.Item[]
function M.sort_items(items)
  table.sort(items, function(a, b)
    if RANK[a.why] ~= RANK[b.why] then
      return RANK[a.why] < RANK[b.why]
    end
    if a.at ~= b.at then
      return a.at > b.at
    end
    return a.key < b.key
  end)
end

--- Commits per day, the oldest day first, of the `DAYS` days that end now.
---@param times integer[] unix times
---@param now integer
---@return integer[]
function M.activity(times, now)
  local out = {}
  for i = 1, M.DAYS do
    out[i] = 0
  end
  for _, t in ipairs(times) do
    local i = M.DAYS - math.floor(math.max(0, now - t) / 86400)
    if i >= 1 then
      out[i] = out[i] + 1
    end
  end
  return out
end

-- a project's GitLab path, else its folder
local function path_of(p)
  return p.target and p.target.project or p.folder
end

--- What the wall calls a project: the last part of its path, without the
--- groups.
---@param path string
---@return string
function M.name(path)
  return path:match("[^/]+$") or path
end

-- how often each value is in `list`, whatever its case
local function count(list)
  local out = {}
  for _, s in ipairs(list) do
    out[s:lower()] = (out[s:lower()] or 0) + 1
  end
  return out
end

---@param query string|nil
---@return gg.ui.FilterToken[]
local function tokens(query)
  return filter.parse(query, { prefixes = {} })
end

local function named(name, toks)
  return filter.matches(name, toks, {
    text = function(n, t)
      return filter.contains(n, t.value)
    end,
  })
end

local LEVEL = { failed = 1, waiting = 2, own = 3, none = 3 }

local function level_of(items, pipeline)
  local level = #items > 0 and "own" or "none"
  for _, it in ipairs(items) do
    if it.why == "failed" then
      return "failed"
    end
    level = it.waiting and "waiting" or level
  end
  return failed(pipeline) and "failed" or level
end

---@class gg.ui.dashboard.Wall
---@field tiles gg.ui.dashboard.Tile[] in the order they are shown
---@field shown integer projects that match the filter
---@field total integer projects there are

--- The tiles: the projects whose name matches `query` (failed pipelines
--- first, then what waits for the user, then by the last commit), and one for
--- the items of projects that are not cloned here.
---@param projects gg.ui.dashboard.Project[]
---@param items gg.ui.dashboard.Item[]
---@param query string|nil
---@return gg.ui.dashboard.Wall
function M.wall(projects, items, query)
  local toks = tokens(query)
  local tiles, others, unknown = {}, {}, false
  local paths = vim.tbl_map(path_of, projects)
  local clones, namesakes = count(paths), count(vim.tbl_map(M.name, paths))
  for _, p in ipairs(projects) do
    unknown = unknown or p.target == nil
  end
  local homeless = {}
  for _, it in ipairs(items) do
    homeless[it] = true
  end
  for _, p in ipairs(projects) do
    local mine = {}
    for _, it in ipairs(items) do
      if p.target and same(p.target.host, it.host) and same(p.target.project, it.project) then
        homeless[it] = nil
        table.insert(mine, it)
      end
    end
    local path = path_of(p)
    local name = M.name(path)
    if named(name, toks) then
      local note
      if p.target and clones[path:lower()] > 1 then
        note = p.folder
      elseif namesakes[name:lower()] > 1 then
        note = path:match("^(.+)/[^/]+$")
      end
      table.insert(tiles, {
        id = p.root,
        kind = "project",
        name = name,
        note = note,
        project = p,
        items = mine,
        level = level_of(mine, p.pipeline),
      })
    end
  end
  table.sort(tiles, function(a, b)
    if LEVEL[a.level] ~= LEVEL[b.level] then
      return LEVEL[a.level] < LEVEL[b.level]
    end
    local ta, tb = a.project.git and a.project.git.last or 0, b.project.git and b.project.git.last or 0
    if ta ~= tb then
      return ta > tb
    end
    return a.id < b.id
  end)
  local shown = #tiles
  -- (while a project is not known yet, its items would show up here first)
  for _, it in ipairs(not unknown and items or {}) do
    if homeless[it] and named(M.name(it.project or ""), toks) then
      table.insert(others, it)
    end
  end
  if #others > 0 then
    table.insert(tiles, { id = "others", kind = "others", name = "Other projects", items = others, level = level_of(others) })
  end
  return { tiles = tiles, shown = shown, total = #projects }
end

--- How many columns a wall `width` cells wide has.
---@param width integer
---@return integer
function M.columns(width)
  return math.max(1, math.min(M.COLUMNS_MAX, math.floor((width + M.GAP) / (M.TILE_MIN + M.GAP))))
end

--- Give the tiles their places, row by row. The other projects take the rest
--- of the last row, or a row of their own.
---@param tiles gg.ui.dashboard.Tile[]
---@param columns integer
function M.place(tiles, columns)
  local row, col = 1, 1
  for _, t in ipairs(tiles) do
    t.row, t.col, t.span = row, col, t.kind == "others" and columns - col + 1 or 1
    col = col + t.span
    if col > columns then
      row, col = row + 1, 1
    end
  end
end

--- The tile next to tile `i` in direction `dir`, or `i` at the edge. Left and
--- right go on into the row before or after; down from a full row ends on the
--- last tile when there is none below.
---@param tiles gg.ui.dashboard.Tile[]
---@param i integer
---@param dir "left"|"right"|"up"|"down"
---@return integer
function M.move(tiles, i, dir)
  if dir == "left" then
    return math.max(1, i - 1)
  elseif dir == "right" then
    return math.min(#tiles, i + 1)
  end
  local from = tiles[i]
  local want = from.row + (dir == "down" and 1 or -1)
  local best
  for j, t in ipairs(tiles) do
    if t.row == want and t.col <= from.col then
      best = j
    end
  end
  return best or i
end

return M
