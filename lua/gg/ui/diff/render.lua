--- Draw one file's diff with its annotations (a review's threads). Pure.
---
---    ⋯ 39 unchanged lines · [za] expand
---    @@ -40,7 +40,9 @@ local function request(opts)
---    40  40    local args = build(opts)
---    41      - local res = run(args)
---        41  + local res, err = retry(run, args)
---    ╭ MS Marius ─────────────────────── ◷ pending ─╮
---    │ should this back off on 429 only?             │
---    ╰───────────────────────────────────────────────╯
---    42  43    return res
---
--- Every line of the diff is a buffer line (removed ones too), so each can
--- take a comment. Added and removed lines have a whole-line tint; where a
--- removed line was replaced by an added one, the characters that differ
--- are marked on both. Annotations are drawn by their source under the
--- line they are placed on (`annotations.draw`); the renderer only knows
--- where they go.
---
--- Side by side (`render_split`) there are two docs of the same length, one
--- per box: the old file and the new one (`model.pairs`), line N of one
--- beside line N of the other. A side with nothing beside a line of the
--- other gets an empty filler row; an annotation goes on the side
--- `annotations.side` names (default: the new one), the other side gets as
--- many filler rows. Rows have the same metadata as unified ones.
---
--- Annotations can also go beside the diff (`render_beside`): two docs of the
--- same length again, the diff and a box of cards, each card level with the
--- line it is on. Where two would overlap the diff gets empty rows, before a
--- run of changed lines rather than inside it.
local doc = require("gg.ui.lib.doc")
local intraline = require("gg.ui.diff.intraline")
local line = require("gg.ui.lib.line")
local model = require("gg.ui.diff.model")

local M = {}

M.GAP = "⋯"
M.MIN_DIGITS = 3

local SIGN = { add = "+", delete = "-", context = " " }
local SIGN_HL = { add = "GitlabDiffAdd", delete = "GitlabDiffDelete" }
local LINE_HL = { add = "GitlabDiffAddLine", delete = "GitlabDiffDeleteLine" }
local TEXT_HL = { add = "GitlabDiffAddText", delete = "GitlabDiffDeleteText" }

---@class gg.ui.diff.Placed annotations by where they go
---@field top any[] above the diff (on the file, or on lines it does not show)
---@field at table<integer, any[]> row index -> under that row (or beside it)
---@field ends? table<any, integer> an annotation on several rows: its last one (`at` has the first)

---@class gg.ui.diff.Drawer
---@field draw fun(d: gg.ui.Doc, item: any, width: integer) draw one annotation
---@field side? fun(item: any): "left"|"right" side by side: its box (default "right")

---@class gg.ui.diff.RenderInput
---@field width integer
---@field width_right? integer the right box's width (`render_split`)
---@field status "loading"|"ready"|"error"
---@field error? string
---@field file? gg.ui.diff.File
---@field rows? gg.ui.diff.Row[]
---@field placed? gg.ui.diff.Placed
---@field annotations? gg.ui.diff.Drawer draws `placed`
---@field keys? { fold?: string } first key of `toggle_fold`
---@field fetching? boolean the file's content is being fetched (an expand is waiting)
---@field cards? { draw: fun(d: gg.ui.Doc, item: any, width: integer), width: integer } the box beside the diff (`render_beside`)
---@field label? fun(item: any): string what the row of an annotation above the diff says (`render_beside`, `render_split`)
---@field truncated? boolean the source has more files than were loaded
---@field empty? string what an empty diff says (default "No changes.")

local function rjust(n, w)
  local s = n and tostring(n) or ""
  return string.rep(" ", w - #s) .. s
end

local function hint(l, key, desc, hl)
  if key then
    l:add(" · ", hl):add("[" .. key .. "]", "GitlabHintKey"):add(" " .. desc, hl)
  end
end

-- what every diff needs before its rows; `d` nil: no rows (a state, or a
-- file without a diff), the doc says why
local function prelude(input, width)
  local d = doc.new()
  if input.status == "loading" then
    d:text(" Loading the changes…", "GitlabDetailMuted")
    return d, nil
  elseif input.status == "error" then
    d:text(" " .. (input.error or "Failed to load the changes"), "GitlabDetailError")
    return d, nil
  end
  local file = input.file
  if not file then
    d:text(" " .. (input.empty or "No changes."), "GitlabDetailMuted")
    return d, nil
  end
  local keys = input.keys or {}
  if input.truncated then
    d:text(" Not every file was loaded (the limit was reached).", "GitlabDetailMuted")
  end
  local placed = input.placed or { top = {}, at = {} }
  local drawer = input.annotations or { draw = function() end }
  if file.unavailable then
    if #placed.top > 0 then
      d:blank()
      for _, t in ipairs(placed.top) do
        drawer.draw(d, t, width)
      end
    end
    local l = line.new():add(" ")
    if file.unavailable == "no text changes" then
      l:add(file.status == "R" and "Renamed without changes." or "No text changes (binary or mode change).", "GitlabDetailMuted")
      d:line(l, { kind = "unavailable" })
    else
      l:add(("The diff is not shown: %s."):format(file.unavailable), "GitlabDetailMuted")
      if not file.loadable then
        d:line(l, { kind = "unavailable" })
        return d, nil
      end
      if input.fetching then
        l:add(" · loading…", "GitlabDetailMuted")
      else
        hint(l, keys.fold, "load", "GitlabDetailMuted")
      end
      d:line(l, { kind = "unavailable", loadable = true })
    end
    return d, nil
  end
  local rows = input.rows or {}
  return d,
    {
      file = file,
      keys = keys,
      placed = placed,
      rows = rows,
      drawer = drawer,
      -- the gutter's digits, the characters that changed inside a replaced line
      w = math.max(M.MIN_DIGITS, #tostring(model.max_line(rows))),
      changed = intraline.rows(rows),
    }
end

local function gap_row(d, input, r, i, lead)
  local l = line.new():add(string.rep(" ", lead)):add(M.GAP .. " ", "GitlabDiffGap")
  if r.count then
    l:add(("%d unchanged line%s"):format(r.count, r.count == 1 and "" or "s"), "GitlabDiffGap")
  else
    l:add("unchanged lines below", "GitlabDiffGap")
  end
  if input.fetching then
    l:add(" · loading…", "GitlabDiffGap")
  else
    hint(l, (input.keys or {}).fold, "expand", "GitlabDiffGap")
  end
  d:line(l, { kind = "fold", gap = r.gap, index = i })
end

local function hunk_row(d, r, i, lead)
  d:line(line.new():add(string.rep(" ", lead)):add((r.header:gsub("\r", "")), "GitlabDiffHunk"), { kind = "hunk", hunk = r.hunk, index = i })
end

-- one line of code; the gutter shows the old and the new line number, or
-- one of them (`side`)
local function code_row(d, r, i, side, w, changed)
  local l = line.new():add(" ")
  if side ~= "new" then
    l:add(rjust(r.old_line, w), "GitlabDiffLineNr"):add(" ")
  end
  if side ~= "old" then
    l:add(rjust(r.new_line, w), "GitlabDiffLineNr"):add(" ")
  end
  if r.type == "context" then
    l:add("  ")
  else
    l:add(SIGN[r.type], SIGN_HL[r.type]):add(" ")
  end
  local col = l.bytes
  l:add((r.text:gsub("\r", "")))
  local lnum = d:line(l, { kind = "line", type = r.type, old_line = r.old_line, new_line = r.new_line, index = i, col = col, gap = r.gap })
  if LINE_HL[r.type] then
    -- below the code's colours and the marked characters (a whole-line
    -- highlight group would paint over both)
    d:line_tint(lnum, LINE_HL[r.type])
  end
  for _, range in ipairs(changed[i] or {}) do
    table.insert(d.marks, { row = lnum - 1, col = col + range[1], end_col = col + range[2], hl = TEXT_HL[r.type], priority = 110 })
  end
end

--- Render the diff of `input.file`.
---@param input gg.ui.diff.RenderInput
---@return gg.ui.Doc
function M.render(input)
  local d, c = prelude(input, input.width)
  if not c then
    return d
  end
  local function threads(list)
    for _, t in ipairs(list or {}) do
      c.drawer.draw(d, t, input.width)
    end
  end
  if #c.placed.top > 0 then
    d:blank()
    threads(c.placed.top)
  end
  local lead = 2 * c.w + 3
  for i, r in ipairs(c.rows) do
    if r.kind == "gap" then
      gap_row(d, input, r, i, lead)
    elseif r.kind == "hunk" then
      hunk_row(d, r, i, lead)
    else
      code_row(d, r, i, nil, c.w, c.changed)
    end
    threads(c.placed.at[i])
  end
  return d
end

-- the row that stands for an annotation above the diff
local function top_row(d, item, label)
  d:line(line.new():add(" "):add(label and label(item) or "", "GitlabDetailTitle"), { kind = "top", item = item })
end

---@class gg.ui.diff.Link an annotation and where it is
---@field item any
---@field lnum integer the diff's line it is on (the first one)
---@field to? integer the last line, when it is on several
---@field row? integer the first line of its card, in the box of cards

--- Render the diff of `input.file` with its annotations beside it: the diff,
--- the box of cards (`input.cards`; empty without) row for row beside it, and
--- where each annotation is.
---@param input gg.ui.diff.RenderInput
---@return gg.ui.Doc diff
---@return gg.ui.Doc cards
---@return gg.ui.diff.Link[] links in order
function M.render_beside(input)
  local placed = input.placed or { top = {}, at = {} }
  local cards = input.cards
  local left, right, links = doc.new(), doc.new(), {}
  local free = 1 -- the first row the next card may start on
  -- empty rows in the diff, until `ahead` rows later that row is reached
  local function level(ahead)
    while #left.lines + 1 + (ahead or 0) < free do
      left:blank({ kind = "filler" })
    end
  end
  local function put(item)
    local link = { item = item, lnum = #left.lines }
    table.insert(links, link)
    if cards then
      link.row = math.max(link.lnum, free)
      while #right.lines < link.row - 1 do
        right:blank()
      end
      cards.draw(right, item, cards.width)
      free = #right.lines + 2
    end
  end
  for _, item in ipairs(placed.top) do
    level()
    top_row(left, item, input.label)
    put(item)
  end
  level()
  local plain = {}
  for k, v in pairs(input) do
    plain[k] = v
  end
  plain.placed = nil
  local head, c = prelude(plain, input.width)
  left:append(head)
  if c then
    local lead = 2 * c.w + 3
    local lnum_of = {}
    local function changed(r)
      return r ~= nil and r.kind == "line" and r.type ~= "context"
    end
    for i, r in ipairs(c.rows) do
      if changed(r) and not changed(c.rows[i - 1]) then
        -- a change stays in one piece: the empty rows go before it
        local n = i
        while changed(c.rows[n]) and not placed.at[n] do
          n = n + 1
        end
        if changed(c.rows[n]) then
          level(n - i)
        end
      end
      if placed.at[i] then
        level()
      end
      if r.kind == "gap" then
        gap_row(left, input, r, i, lead)
      elseif r.kind == "hunk" then
        hunk_row(left, r, i, lead)
      else
        code_row(left, r, i, nil, c.w, c.changed)
      end
      lnum_of[i] = #left.lines
      for _, item in ipairs(placed.at[i] or {}) do
        put(item)
      end
    end
    for _, link in ipairs(links) do
      local last = placed.ends and placed.ends[link.item]
      link.to = last and lnum_of[last] or nil
    end
  end
  while #left.lines < #right.lines do
    left:blank({ kind = "filler" })
  end
  while cards and #right.lines < #left.lines do
    right:blank()
  end
  return left, right, links
end

--- Render the diff of `input.file` side by side: the old file (`width`
--- wide) and the new one (`width_right`), as two docs of the same length.
---@param input gg.ui.diff.RenderInput
---@return gg.ui.Doc left
---@return gg.ui.Doc right
function M.render_split(input)
  local width_right = input.width_right or input.width
  local left, c = prelude(input, input.width)
  local right = doc.new()
  local filler = { kind = "filler" }
  -- the shorter side catches up with filler rows
  local function even()
    while #left.lines < #right.lines do
      left:blank(filler)
    end
    while #right.lines < #left.lines do
      right:blank(filler)
    end
  end
  if not c then
    even()
    return left, right
  end
  even()
  local widths = { left = input.width, right = width_right }
  local docs = { left = left, right = right }
  local side = c.drawer.side or function()
    return "right"
  end
  local function threads(list)
    for _, t in ipairs(list or {}) do
      local s = side(t) == "left" and "left" or "right"
      c.drawer.draw(docs[s], t, widths[s])
    end
    even()
  end
  if input.label then
    -- a row for each annotation above the diff, on the new side
    for _, item in ipairs(c.placed.top) do
      top_row(right, item, input.label)
    end
    even()
  elseif #c.placed.top > 0 then
    -- annotations on the file and on lines not shown: on the new side
    right:blank()
    for _, t in ipairs(c.placed.top) do
      c.drawer.draw(right, t, width_right)
    end
    even()
  end
  local lead = c.w + 4
  for _, p in ipairs(model.pairs(c.rows)) do
    if p.kind == "gap" then
      local r = c.rows[p.index]
      gap_row(left, input, r, p.index, lead)
      gap_row(right, input, r, p.index, lead)
      threads(c.placed.at[p.index])
    elseif p.kind == "hunk" then
      local r = c.rows[p.index]
      hunk_row(left, r, p.index, lead)
      hunk_row(right, r, p.index, lead)
    else
      if p.left then
        local r = c.rows[p.left]
        code_row(left, r, p.left, "old", c.w, c.changed)
      end
      if p.right then
        local r = c.rows[p.right]
        code_row(right, r, p.right, "new", c.w, c.changed)
      end
      even()
      local list = vim.list_extend({}, c.placed.at[p.left] or {})
      if p.right ~= p.left then
        vim.list_extend(list, c.placed.at[p.right] or {})
      end
      threads(list)
    end
  end
  return left, right
end

-- the merge layout: the tint and the sign colour of a side's changed lines
local MERGE_LINE_HL = { ours = "GitlabMergeOurs", theirs = "GitlabMergeTheirs" }
local MERGE_SIGN_HL = { ours = "GitlabMergeOursSign", theirs = "GitlabMergeTheirsSign", base = "GitlabDetailMuted" }

M.MERGE_SIGN = "▌"
M.MERGE_FILLER = "┄"

---@class gg.ui.diff.MergeRenderInput
---@field layout gg.ui.diff.Layout the rows (`gg.ui.diff.align.layout`)
---@field sides table<string, string[]> each side's lines, by name ("ours", "theirs", "base")
---@field changed? table<string, table<integer, true>> by side: its lines that differ from the base

--- Render the sides of the merge layout: one doc per side, row for row
--- the layout's rows (the same number in every doc). A row of a line has
--- its number, a sign when the side changed it, and its text; a filler row
--- faces a line only another side (or the result) has.
---@param input gg.ui.diff.MergeRenderInput
---@return table<string, gg.ui.Doc>
function M.render_merge(input)
  local out = {}
  for name, rows in pairs(input.layout.rows) do
    local lines = input.sides[name] or {}
    local changed = (input.changed or {})[name] or {}
    local w = math.max(M.MIN_DIGITS, #tostring(#lines))
    local d = doc.new()
    for _, row in ipairs(rows) do
      local l = line.new():add(" ")
      if row.line then
        l:add(rjust(row.line, w), "GitlabDiffLineNr"):add(" ")
        local is_changed = changed[row.line] == true
        l:add(is_changed and M.MERGE_SIGN or " ", MERGE_SIGN_HL[name]):add(" ")
        local col = l.bytes
        l:add(((lines[row.line] or ""):gsub("\r$", "")))
        local lnum = d:line(l, { kind = "line", type = "context", side = name, line = row.line, result = row.result, region = row.region, col = col })
        if is_changed and MERGE_LINE_HL[name] then
          d:line_tint(lnum, MERGE_LINE_HL[name])
        end
      else
        l:add(string.rep(" ", w + 1)):add(M.MERGE_FILLER:rep(2), "GitlabMergeFiller")
        d:line(l, { kind = "filler", side = name, result = row.result, region = row.region })
      end
    end
    out[name] = d
  end
  return out
end

return M
