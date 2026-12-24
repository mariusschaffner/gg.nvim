--- Draw the dashboard's wall: a box per project, in columns. Pure.
---
---   ╭─ api ──────────────────────────── 1 ─╮
---   │ feat/lookup-cache       5 changed ↑2 │
---   │ ▁▁▂▁▃▁▁▁▅▇▆▄▇▆  last commit 50m  ✓ ✗ │
---   │                                      │
---   │ failed   !57  Cache layer for proj…  │
---   ╰─ [i] Open • [s] Git status ──────────╯
local date = require("gg.ui.lib.date")
local doc = require("gg.ui.lib.doc")
local hint = require("gg.ui.lib.hint")
local line = require("gg.ui.lib.line")
local model = require("gg.ui.dashboard.model")
local pipeline_status = require("gg.ui.lib.pipeline_status")
local text = require("gg.ui.lib.text")

local M = {}

--- Items a tile shows; the rest are counted in its border.
M.ITEMS = 3
--- Rows inside a tile: the branch, the activity, a blank one, the items.
M.INNER = 3 + M.ITEMS
--- Rows of a tile with its border.
M.HEIGHT = M.INNER + 2

--- Commits in a day that fill a bar, at least: one commit is no busy day.
M.BAR_FULL = 4

local BARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

local WHY_HL = {
  failed = "GitlabInboxFailed",
  conflict = "GitlabInboxFailed",
  changes = "GitlabInboxTodo",
  review = "GitlabInboxReview",
  reviewed = "GitlabInboxMention",
  approved = "GitlabInboxApproved",
  mention = "GitlabInboxMention",
  assigned = "GitlabInboxAssigned",
  ["to-do"] = "GitlabInboxTodo",
  yours = "GitlabInboxYours",
}

local COUNT_HL = { failed = "GitlabPillFailed", waiting = "GitlabPillReview", own = "GitlabPillDraft", none = "GitlabPillDraft" }

---@class gg.ui.dashboard.RenderInput
---@field width integer
---@field wall gg.ui.dashboard.Wall placed (`model.place`)
---@field columns integer
---@field status "loading"|"ready"
---@field selected string|nil the selected tile's id
---@field item integer|nil the selected item in it
---@field now integer unix time
---@field query string|nil
---@field dirs string where the projects were looked for, as shown
---@field help string[]|nil lines under "no repositories"
---@field notices { [1]: string, [2]: string }[] text and highlight, above the tiles
---@field inbox boolean the inbox has been read
---@field hints gg.ui.Hint[] of the selected tile

---@class gg.ui.dashboard.Spot where a tile is in the document
---@field id string
---@field top integer its first line, 1-based
---@field bottom integer
---@field col integer byte column of its border in the first line
---@field from integer its first cell, 0-based
---@field to integer the cell after its last
---@field items table<integer, { lnum: integer, col: integer }> the items shown

local function width_of(segs)
  local w = 0
  for _, s in ipairs(segs) do
    w = w + text.width(s[1])
  end
  return w
end

-- `left`, cut where `right` begins, in exactly `width` cells
local function between(l, left, right, width)
  local start, w = l.cells, width_of(right)
  if w >= width then
    return l:segments(right, width)
  end
  l:segments(left, width - w - (w > 0 and 1 or 0))
  l:pad_to(start + width - w)
  return l:segments(right, w)
end

--- The bars of a project's commits per day.
---@param days integer[]
---@return string
function M.bars(days)
  local top = M.BAR_FULL
  for _, n in ipairs(days) do
    top = math.max(top, n)
  end
  local out = {}
  for i, n in ipairs(days) do
    -- a day with a commit is never as low as one without
    out[i] = BARS[n == 0 and 1 or math.max(2, math.ceil(n / top * #BARS))]
  end
  return table.concat(out)
end

-- `name` with what the filter found in it
local function name_segs(name, query, hl)
  local hits = {}
  for word in (query or ""):lower():gmatch("%S+") do
    local from, to = name:lower():find(word, 1, true)
    for i = from or 1, to or 0 do
      hits[i] = true
    end
  end
  local out = {}
  for i = 1, #name do
    local h = hits[i] and "GitlabDashboardMatch" or hl
    local last = out[#out]
    if last and last[2] == h then
      last[1] = last[1] .. name:sub(i, i)
    else
      table.insert(out, { name:sub(i, i), h })
    end
  end
  return out
end

local function git_segs(g)
  local out = {}
  if g.changed > 0 then
    table.insert(out, { ("%d changed"):format(g.changed), "GitlabGitModified" })
  else
    table.insert(out, { "clean", "GitlabDetailMuted" })
  end
  if g.ahead > 0 then
    table.insert(out, { " ↑" .. g.ahead, "GitlabGitAhead" })
  end
  if g.behind > 0 then
    table.insert(out, { " ↓" .. g.behind, "GitlabGitBehind" })
  end
  return out
end

local function age(t, now)
  return date.age(os.date("!%Y-%m-%dT%H:%M:%SZ", t), now)
end

-- the items a tile shows: the selected one is among them
local function window(items, room, selected)
  local first = 1
  if selected and selected > room then
    first = selected - room + 1
  end
  return first, math.min(#items, first + room - 1)
end

-- the rows inside a tile, each `fn(line, width)`; and the item of a row
local function project_rows(t, input, selected)
  local p, g = t.project, t.project.git
  local rows = {}
  local function add(left, right)
    table.insert(rows, function(l, w)
      between(l, left, right or {}, w)
    end)
  end
  if g then
    local branch = g.branch and { g.branch, "GitlabBranchSource" } or { "detached at " .. (g.sha or "?"), "GitlabSha" }
    add({ branch }, git_segs(g))
    local stages = {}
    if p.target then
      stages = pipeline_status.stages(p.pipeline or nil, { loading = p.pipeline == nil })
    end
    add({
      { M.bars(g.activity), t.level ~= "none" and "GitlabDashboardActivity" or "GitlabDetailMuted" },
      { g.last and "  last commit " .. age(g.last, input.now) or "  no commits yet", "GitlabDetailMuted" },
    }, stages)
  else
    add({ { p.git_err or "reading…", p.git_err and "GitlabDetailError" or "GitlabDetailMuted" } })
    add({})
  end
  add({})
  local at = {}
  local first, last = window(t.items, M.ITEMS, selected)
  for i = first, last do
    local it = t.items[i]
    add({
      { text.pad(it.why, 9), WHY_HL[it.why] },
      { text.pad(it.ref, 6), "GitlabIid" },
      { text.clean(it.title), "GitlabIssueTitle" },
    })
    at[#rows] = i
  end
  if #t.items == 0 and p.target ~= nil then
    local s = p.target == false and "no GitLab project" or input.inbox and "nothing waiting" or "asking GitLab…"
    add({ { s, "GitlabDetailMuted" } })
  end
  return rows, at, #t.items - (last - first + 1)
end

local function other_rows(t, input, selected)
  local rows, at = {}, {}
  table.insert(rows, function(l, w)
    l:segments({ { "not cloned here", "GitlabDetailMuted" } }, w)
  end)
  table.insert(rows, function(l, w)
    l:segments({}, w)
  end)
  local room = M.INNER - 2
  local first, last = window(t.items, room, selected)
  local wide = 0
  for _, it in ipairs(t.items) do
    wide = math.max(wide, text.width(model.name(it.project or "")))
  end
  for i = first, last do
    local it = t.items[i]
    table.insert(rows, function(l, w)
      between(l, {
        { text.pad(it.why, 9), WHY_HL[it.why] },
        { text.pad(model.name(it.project or ""), math.min(wide, math.floor(w * 0.4)) + 2), "GitlabDetailMuted" },
        { text.pad(it.ref, 6), "GitlabIid" },
        { text.clean(it.title), "GitlabIssueTitle" },
      }, { { it.at > 0 and age(it.at, input.now) or "", "GitlabDetailMuted" } }, w)
    end)
    at[#rows] = i
  end
  return rows, at, #t.items - (last - first + 1)
end

-- one border row: "╭─ left ──── right ─╮"
local function border(l, left, right, width, hl, ends)
  local room = width - 4
  local rw = #right > 0 and width_of(right) + 2 or 0
  local lw = math.min(width_of(left), room - rw - 2)
  l:add(ends[1] .. "─", hl)
  local used = 2
  if #left > 0 and lw > 0 then
    l:add(" "):segments(left, lw):add(" ")
    used = used + lw + 2
  end
  l:add(string.rep("─", width - used - rw - 2), hl)
  if #right > 0 then
    l:add(" "):segments(right, rw - 2):add(" ")
  end
  l:add("─" .. ends[2], hl)
end

--- The wall, and where everything is on it.
---@param input gg.ui.dashboard.RenderInput
---@return gg.ui.Doc
---@return gg.ui.dashboard.Spot[] one per tile
function M.render(input)
  local d, spots = doc.new(), {}
  for _, n in ipairs(input.notices) do
    d:segments({ { " " .. text.truncate(text.clean(n[1]), input.width - 2), n[2] } })
  end
  local tiles = input.wall.tiles
  if #tiles == 0 then
    d:blank()
    if input.status == "loading" then
      d:text(" Looking for projects in " .. input.dirs .. "…", "GitlabDetailMuted")
    elseif input.wall.total > 0 then
      d:text((" No project matches %q"):format(input.query or ""), "GitlabDetailMuted")
    else
      d:text(" No git repositories in " .. input.dirs, "GitlabDetailTitle")
      for _, s in ipairs(input.help or {}) do
        d:text(" " .. s, "GitlabDetailMuted")
      end
    end
    return d, spots
  end
  local one = math.floor((input.width + model.GAP) / input.columns) - model.GAP
  local from = 1
  while from <= #tiles do
    local to = from
    while tiles[to + 1] and tiles[to + 1].row == tiles[from].row do
      to = to + 1
    end
    local boxes = {}
    for i = from, to do
      local t = tiles[i]
      local selected = t.id == input.selected
      local item = selected and input.item or nil
      local rows, at, more = (t.kind == "others" and other_rows or project_rows)(t, input, item)
      local start = (t.col - 1) * (one + model.GAP)
      -- the last column takes the cells the division left over
      local width = t.col + t.span - 1 == input.columns and input.width - start or t.span * (one + model.GAP) - model.GAP
      boxes[#boxes + 1] = { t = t, selected = selected, item = item, rows = rows, at = at, more = more, start = start, width = width }
      spots[i] = { id = t.id, top = d:count() + 1, bottom = d:count() + M.HEIGHT, col = 0, from = start, to = start + width, items = {} }
    end
    for r = 0, M.HEIGHT - 1 do
      local l = line.new()
      local lnum = d:count() + 1
      local lit
      for n, b in ipairs(boxes) do
        local t, spot = b.t, spots[from + n - 1]
        local hl = b.selected and "GitlabPickerBorderActive" or "GitlabTableBorder"
        l:pad_to(b.start)
        if r == 0 then
          spot.col = l.bytes
          local left = name_segs(t.name, input.query, b.selected and "GitlabDetailAccent" or "GitlabDetailTitle")
          if t.kind == "others" then
            left = { { t.name, "GitlabDetailTitle" }, { " " .. #t.items, "GitlabDetailMuted" } }
          elseif t.note then
            table.insert(left, { " " .. t.note, "GitlabDetailMuted" })
          end
          local right = t.kind == "project" and #t.items > 0 and { { (" %d "):format(#t.items), COUNT_HL[t.level] } } or {}
          border(l, left, right, b.width, hl, { "╭", "╮" })
        elseif r == M.HEIGHT - 1 then
          local more = b.more > 0 and { { ("+%d more"):format(b.more), "GitlabDetailMuted" } } or {}
          local left = {}
          if b.selected and #input.hints > 0 then
            left = hint.chunks(hint.fit(input.hints, b.width - 4), { pad = false })
            -- the hints come first: the count in the title says it too
            if width_of(left) + width_of(more) + 8 > b.width then
              more = {}
            end
          end
          border(l, left, more, b.width, hl, { "╰", "╯" })
        else
          l:add("│", hl)
          local inner = b.width - 4
          local i = b.at[r]
          local start = l.bytes
          if i and i == b.item then
            l:add("▌", "GitlabCursorMark")
          else
            l:add(" ")
          end
          if i then
            spot.items[i] = { lnum = lnum, col = start }
          end
          if b.rows[r] then
            b.rows[r](l, inner)
          else
            l:segments({}, inner)
          end
          l:add(" ")
          if i and i == b.item then
            lit = { start, l.bytes }
          end
          l:add("│", hl)
        end
      end
      d:line(l)
      if lit then
        -- (below the colours of the text)
        table.insert(d.marks, { row = lnum - 1, col = lit[1], end_col = lit[2], hl = "GitlabCursorLine", priority = 50 })
      end
    end
    from = to + 1
  end
  return d, spots
end

return M
