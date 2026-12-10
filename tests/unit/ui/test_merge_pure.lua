-- The pure parts of the diff viewer's merge layout: conflict markers
-- (gg.ui.diff.conflict) and the rows that keep the sides level with the
-- result (gg.ui.diff.align).
local align = require("gg.ui.diff.align")
local conflict = require("gg.ui.diff.conflict")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local MERGE = {
  "one",
  "<<<<<<< HEAD",
  "ours",
  "=======",
  "theirs",
  ">>>>>>> topic",
  "three",
}

local DIFF3 = {
  "one",
  "<<<<<<< ours",
  "ours a",
  "ours b",
  "||||||| base",
  "base",
  "=======",
  "theirs",
  ">>>>>>> theirs",
  "three",
  "<<<<<<< ours",
  "=======",
  "added",
  ">>>>>>> theirs",
}

-- ---------------------------------------------------------------- regions

T["regions: the default style"] = function()
  local r = conflict.regions(MERGE)
  eq(#r, 1)
  eq({ r[1].first, r[1].split, r[1].last, r[1].base_at }, { 2, 4, 6, nil })
  eq(r[1].ours, { "ours" })
  eq(r[1].theirs, { "theirs" })
  eq(r[1].base, nil)
  eq(r[1].labels, { ours = "HEAD", theirs = "topic" })
end

T["regions: diff3, with an empty part"] = function()
  local r = conflict.regions(DIFF3)
  eq(#r, 2)
  eq(r[1].ours, { "ours a", "ours b" })
  eq(r[1].base, { "base" })
  eq(r[1].base_at, 5)
  eq(r[1].labels.base, "base")
  eq(r[1].theirs, { "theirs" })
  eq(r[2].ours, {})
  eq(r[2].theirs, { "added" })
  eq({ r[2].first, r[2].last }, { 11, 14 })
end

T["regions: CRLF markers"] = function()
  local r = conflict.regions({ "<<<<<<< a\r", "x\r", "=======\r", "y\r", ">>>>>>> b\r" })
  eq(#r, 1)
  eq(r[1].labels, { ours = "a", theirs = "b" })
  eq(r[1].ours, { "x\r" })
end

T["regions: longer markers, and markers of another length are content"] = function()
  local lines = {
    "<<<<<<<<< ours",
    "<<<<<<< inner",
    "x",
    "=======",
    "y",
    ">>>>>>> inner",
    "=========",
    "z",
    ">>>>>>>>> theirs",
  }
  local r = conflict.regions(lines)
  eq(#r, 1)
  eq(r[1].ours, { "<<<<<<< inner", "x", "=======", "y", ">>>>>>> inner" })
  eq(r[1].theirs, { "z" })
end

T["regions: an unclosed region is none; text that only looks like a marker"] = function()
  eq(conflict.regions({ "<<<<<<< a", "x", "=======", "y" }), {})
  eq(conflict.regions({ "<<<<<<<x", "=======", ">>>>>>>" }), {})
  eq(conflict.regions({ "<<<<<< six", "=======", ">>>>>> six" }), {})
  -- a broken region, then a whole one
  local r = conflict.regions({ "<<<<<<< a", "x", "<<<<<<< b", "y", "=======", "z", ">>>>>>> c" })
  eq(#r, 1)
  eq(r[1].first, 3)
end

T["at and step"] = function()
  local r = conflict.regions(DIFF3)
  eq(conflict.at(r, 1), nil)
  eq(conflict.at(r, 2), 1)
  eq(conflict.at(r, 9), 1)
  eq(conflict.at(r, 10), nil)
  eq(conflict.at(r, 12), 2)
  eq(conflict.step(r, 1, 1), 1)
  eq(conflict.step(r, 5, 1), 2)
  eq(conflict.step(r, 12, 1), nil)
  eq(conflict.step(r, 12, -1), 1)
  eq(conflict.step(r, 3, -1), nil)
end

T["take"] = function()
  local r = conflict.regions(DIFF3)[1]
  eq(conflict.take(r, "ours"), { "ours a", "ours b" })
  eq(conflict.take(r, "theirs"), { "theirs" })
  eq(conflict.take(r, "both"), { "ours a", "ours b", "theirs" })
  eq(conflict.take(r, "both_theirs_first"), { "theirs", "ours a", "ours b" })
  eq(conflict.take(r, "none"), {})
  eq(conflict.take(r, "base"), { "base" })
  local m = conflict.regions(MERGE)[1]
  eq({ conflict.take(m, "base") }, { nil, "no base" })
end

T["view: every region as one side, with the lines it comes from"] = function()
  local r = conflict.regions(DIFF3)
  local v, from = conflict.view(DIFF3, r, "ours")
  eq(v, { "one", "ours a", "ours b", "three" })
  eq(from, { 1, 3, 4, 10 })
  v, from = conflict.view(DIFF3, r, "theirs")
  eq(v, { "one", "theirs", "three", "added" })
  eq(from, { 1, 8, 10, 13 })
  v, from = conflict.view(DIFF3, r, "base")
  eq(v, { "one", "base", "three" })
  eq(from, { 1, 6, 10 })
end

-- ---------------------------------------------------------------- align

-- the lines of a side as laid out: "·" for a filler row
local function column(layout, side, lines)
  local out = {}
  for _, row in ipairs(layout.rows[side]) do
    table.insert(out, row.line and lines[row.line] or "·")
  end
  return out
end

T["layout: a side's part faces its lines in the result"] = function()
  local result = MERGE
  local ours = { "one", "ours", "three" }
  local theirs = { "one", "theirs", "three" }
  local l = align.layout(result, conflict.regions(result), { ours = ours, theirs = theirs })
  eq(column(l, "ours", ours), { "one", "·", "ours", "·", "·", "·", "three" })
  eq(column(l, "theirs", theirs), { "one", "·", "·", "·", "theirs", "·", "three" })
  eq(l.above, {})
  eq(l.row_of, { 1, 2, 3, 4, 5, 6, 7 })
  eq(l.rows.ours[3].region, 1)
  eq(l.rows.ours[7].region, nil)
end

T["layout: lines a side has that the result does not are filler-faced"] = function()
  -- the result took theirs for the conflict and dropped "x"
  local result = { "a", "b", "c" }
  local ours = { "a", "x", "y", "b", "c" }
  local theirs = { "a", "b", "c" }
  local l = align.layout(result, {}, { ours = ours, theirs = theirs })
  eq(l.above, { [2] = 2 })
  eq(column(l, "ours", ours), { "a", "x", "y", "b", "c" })
  eq(column(l, "theirs", theirs), { "a", "·", "·", "b", "c" })
  eq(l.row_of, { 1, 4, 5 })
  eq(l.result_of, { [1] = 1, [4] = 2, [5] = 3 })
  eq(l.rows.ours[2].result, nil)
end

T["layout: a changed line faces the line it replaces; lines at the end"] = function()
  local result = { "a", "B", "c" }
  local ours = { "a", "b", "c", "d" }
  local l = align.layout(result, {}, { ours = ours })
  eq(column(l, "ours", ours), { "a", "b", "c", "d" })
  eq(l.above, { [4] = 1 })
  eq(l.rows.ours[2].result, 2)
end

T["layout: empty sides and an empty result"] = function()
  local l = align.layout({}, {}, { ours = {}, theirs = { "x" } })
  eq(l.above, { [1] = 1 })
  eq(column(l, "theirs", { "x" }), { "x" })
  eq(column(l, "ours", {}), { "·" })
  l = align.layout({ "a" }, {}, { ours = {} })
  eq(column(l, "ours", {}), { "·" })
end

T["layout: changes merged in from the other side show as fillers"] = function()
  -- theirs added "t" at the top, merged without a conflict; ours does not have it
  local result = { "t", "one", "<<<<<<< ours", "o", "=======", "x", ">>>>>>> theirs" }
  local ours = { "one", "o" }
  local theirs = { "t", "one", "x" }
  local l = align.layout(result, conflict.regions(result), { ours = ours, theirs = theirs })
  eq(column(l, "ours", ours), { "·", "one", "·", "o", "·", "·", "·" })
  eq(column(l, "theirs", theirs), { "t", "one", "·", "·", "·", "x", "·" })
end

T["changed: the lines of a side that differ from the base"] = function()
  eq(align.changed({ "a", "b", "c" }, { "a", "B", "c", "d" }), { [2] = true, [4] = true })
  eq(align.changed(nil, { "a", "b" }), { [1] = true, [2] = true })
  eq(align.changed({ "a" }, { "a" }), {})
end

return T
