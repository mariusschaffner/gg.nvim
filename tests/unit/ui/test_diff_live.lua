-- The edit mode's pure parts: line numbers carried between two versions of
-- a file, the diff laid out over the buffer, annotations as virtual lines.
local doc = require("gg.ui.lib.doc")
local gdiff = require("gg.diff")
local live = require("gg.ui.diff.live")
local model = require("gg.ui.diff.model")
local track = require("gg.ui.diff.track")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local A = { "1", "2", "3", "4", "5" }

T["track: a replaced line, an insertion, a deletion, an addition at the end"] = function()
  local t = track.new(A, { "1", "X", "Y", "3", "4", "5" })
  eq({ track.forward(t, 1), track.forward(t, 2), track.forward(t, 3), track.forward(t, 5) }, { 1, 2, 4, 6 })
  eq({ track.back(t, 3), track.back(t, 6) }, { 2, 5 })
  t = track.new(A, { "0", "1", "2", "3", "4", "5" })
  eq({ track.forward(t, 1), track.forward(t, 5), track.back(t, 1), track.back(t, 2) }, { 2, 6, 1, 1 })
  t = track.new(A, { "1", "4", "5" })
  eq({ track.forward(t, 2), track.forward(t, 3), track.forward(t, 4), track.back(t, 2) }, { 2, 2, 2, 4 })
  t = track.new(A, { "1", "2", "3", "4", "5", "6" })
  eq({ track.forward(t, 5), track.back(t, 5) }, { 5, 5 })
  eq(track.forward(track.same(), 7), 7)
end

-- the new side of DIFF: 1..8, line 3 replaced by "C", "D" added after 5
local HEAD = { "l1", "l2", "C", "l4", "l5", "D", "l7", "l8" }
local DIFF = "@@ -2,4 +2,5 @@\n l2\n-c\n+C\n l4\n l5\n+D\n"

local function file()
  return model.file({ new_path = "a.txt", status = "M", hunks = gdiff.parse(DIFF) }, 1)
end

local function rows()
  return model.rows(file(), { content = HEAD, expanded = true })
end

local function summary(lay)
  local out = {}
  for b, l in ipairs(lay.lines) do
    local above = {}
    for _, it in ipairs(lay.above[b] or {}) do
      table.insert(above, it.kind == "annotation" and ("@" .. it.item) or (it.kind .. ":" .. it.text))
    end
    table.insert(out, ("%s%d %s %s/%s"):format(#above > 0 and ("[" .. table.concat(above, ",") .. "] ") or "", b, l.type, tostring(l.old_line), tostring(l.head_line)))
  end
  return out
end

T["layout: the diff over an unchanged buffer"] = function()
  local r = rows()
  -- a thread under "C" (its row) and one on the whole file
  local at_c
  for i, row in ipairs(r) do
    if row.kind == "line" and row.new_line == 3 then
      at_c = i
    end
  end
  local lay = live.layout({ head = HEAD, lines = HEAD, rows = r, placed = { top = { "file" }, at = { [at_c] = { "t1" } } } })
  eq(summary(lay), {
    "[@file] 1 context 1/1",
    "2 context 2/2",
    "[delete:c] 3 add nil/3",
    "[@t1] 4 context 4/4",
    "5 context 5/5",
    "6 add nil/6",
    "7 context 6/7",
    "8 context 7/8",
  })
  eq(lay.pending, 0)
  eq(lay.changes, { 3, 6 })
  eq(lay.annotations, { { lnum = 1, item = "file" }, { lnum = 3, item = "t1" } })
  eq(lay.tail, {})
  eq(lay.w, 3)
end

T["layout: lines changed in the buffer are pending; the diff and threads move with them"] = function()
  local r = rows()
  local at_c
  for i, row in ipairs(r) do
    if row.kind == "line" and row.new_line == 3 then
      at_c = i
    end
  end
  -- two lines added at the top, l5 changed, l8 removed
  local buf = { "new1", "new2", "l1", "l2", "C", "l4", "L5!", "D", "l7" }
  local lay = live.layout({ head = HEAD, lines = buf, rows = r, placed = { top = {}, at = { [at_c] = { "t1" } } } })
  eq(summary(lay), {
    "1 pending nil/nil",
    "2 pending nil/nil",
    "3 context 1/1",
    "4 context 2/2",
    "[delete:c] 5 add nil/3",
    "[@t1] 6 context 4/4",
    "[pending_delete:l5] 7 pending nil/nil",
    "8 add nil/6",
    "9 context 6/7",
  })
  eq(#lay.tail, 1)
  eq({ lay.tail[1].kind, lay.tail[1].text }, { "pending_delete", "l8" })
  eq(lay.pending, 3)
  eq(lay.changes, { 1, 5, 7, 8 })
  eq(lay.annotations, { { lnum = 5, item = "t1" } })
end

T["layout: a file without a diff is all context; an empty buffer"] = function()
  local lay = live.layout({ head = { "a", "b" }, lines = { "a", "b" }, rows = {} })
  eq(summary(lay), { "1 context nil/1", "2 context nil/2" })
  lay = live.layout({ head = {}, lines = {}, rows = {}, placed = { top = { "x" }, at = {} } })
  eq(#lay.lines, 0)
  eq(lay.tail[1].item, "x")
end

T["gutter, tint and removed lines look like the drawn diff"] = function()
  local function text(chunks)
    return table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks))
  end
  eq(text(live.gutter({ type = "context", old_line = 3 }, 3, 3)), "   3   3   ")
  eq(text(live.gutter({ type = "add" }, 4, 3)), "       4 + ")
  eq(text(live.gutter({ type = "pending" }, 12, 3)), "      12 ~ ")
  eq(live.gutter({ type = "pending" }, 12, 3)[4][2], "GitlabDiffPending")
  eq({ live.tint({ type = "add" }), live.tint({ type = "pending" }), live.tint({ type = "context" }) }, { "GitlabDiffAddLine", "GitlabDiffPendingLine", nil })
  local r = live.removed({ kind = "delete", old_line = 4, text = "b\tx" }, 3, 20, 4)
  eq(text(r), "   4     - b   x    ")
  eq(r[2][2], { "GitlabDiffDeleteLine", "GitlabDiffDelete" })
  eq(live.removed({ kind = "pending_delete", text = "y" }, 3, 0)[2][2], { "GitlabDiffDeleteLine", "GitlabDiffPending" })
end

T["virt_lines: a doc's marks as chunks, a tinted line filled out"] = function()
  local d = doc.new()
  d:segments({ { "ab", "A" }, { "cd" }, { "ef", "B" } })
  local l = d:text("tinted")
  d:line_tint(l, "T")
  local v = live.virt_lines(d, 10)
  eq(v[1], { { "ab", { "A" } }, { "cd", "Normal" }, { "ef", { "B" } } })
  eq(v[2], { { "tinted", { "T" } }, { "    ", "T" } })
end

T["step: the next and previous line of a list, wrapping"] = function()
  eq({ live.step({ 3, 8 }, 1, 1), live.step({ 3, 8 }, 3, 1), live.step({ 3, 8 }, 8, 1) }, { 3, 8, 3 })
  eq({ live.step({ 3, 8 }, 9, -1), live.step({ 3, 8 }, 3, -1), live.step({}, 3, 1) }, { 8, 8, nil })
end

return T
