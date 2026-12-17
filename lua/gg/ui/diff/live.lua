--- The edit mode of the diff viewer (pure): the file's own buffer shown as
--- the diff, everything that is not a line of the file drawn around it.
---
---    40  40    local args = build(opts)          ← a line of the buffer
---    41      - local res = run(args)              ← virtual: removed by the diff
---        41  + local res, err = retry(run, args)  ← the diff's added line
---    ╭ MS Marius ───────────────────────────╮    ← virtual: a thread
---    ╰──────────────────────────────────────╯
---            - return res                         ← virtual: removed here, not saved in a commit yet
---        42  ~ return res, err                    ← pending: changed here
---
--- The diff is from the old side to `head` (the new side the diff was made
--- of); the buffer is `head` with the edits made since. Lines the buffer
--- changed are pending (until they are committed and the diff is reloaded):
--- their own sign and tint, the lines they replaced drawn above them. The
--- gutter's new number is the buffer's line number.
local track = require("gg.ui.diff.track")

local M = {}

M.MIN_DIGITS = 3
M.PENDING_SIGN = "~"

---@class gg.ui.diff.LiveInput
---@field head string[] the new side of the diff (the file the diff was made to)
---@field lines string[] the buffer's lines
---@field rows gg.ui.diff.Row[] the diff's rows, every gap expanded from `head`
---@field placed? gg.ui.diff.Placed annotations by row index of `rows`

---@class gg.ui.diff.LiveLine a line of the buffer
---@field type "context"|"add"|"pending"
---@field old_line integer|nil its number on the old side (context lines)
---@field head_line integer|nil its number in `head` (nil: pending)

---@class gg.ui.diff.LiveItem what is drawn between the buffer's lines
---@field kind "delete"|"pending_delete"|"annotation"
---@field old_line? integer a line removed by the diff
---@field text? string the text of a removed line
---@field item? any an annotation
---@field at? integer an annotation: the buffer line it is under (0: above the first)

---@class gg.ui.diff.LiveLayout
---@field lines gg.ui.diff.LiveLine[] by buffer line
---@field above table<integer, gg.ui.diff.LiveItem[]> drawn above buffer line N
---@field tail gg.ui.diff.LiveItem[] drawn below the last line
---@field annotations { lnum: integer, item: any }[] the buffer line each annotation is drawn at, in order
---@field changes integer[] the buffer lines where a change starts (the diff's or a pending one)
---@field pending integer the number of pending changes
---@field w integer the gutter's digits

local function ann(t)
  return { kind = "annotation", item = t }
end

--- Lay the diff out over the buffer.
---@param input gg.ui.diff.LiveInput
---@return gg.ui.diff.LiveLayout
function M.layout(input)
  local head, cur, rows = input.head or {}, input.lines or {}, input.rows or {}
  local placed = input.placed or { top = {}, at = {} }
  -- head line -> its row, what comes before it, the annotations under it
  local info, before, after = {}, {}, {}
  local acc = {}
  for _, t in ipairs(placed.top or {}) do
    table.insert(acc, ann(t))
  end
  local max_old = 0
  for i, r in ipairs(rows) do
    local here = placed.at and placed.at[i] or {}
    if r.kind == "line" and r.type ~= "delete" and r.new_line then
      info[r.new_line] = r
      if #acc > 0 then
        before[r.new_line], acc = acc, {}
      end
      if #here > 0 then
        after[r.new_line] = vim.tbl_map(ann, here)
      end
    else
      if r.kind == "line" and r.type == "delete" then
        table.insert(acc, { kind = "delete", old_line = r.old_line, text = r.text })
      end
      for _, t in ipairs(here) do
        table.insert(acc, ann(t))
      end
    end
    max_old = math.max(max_old, r.old_line or 0)
  end
  -- the buffer's edits since `head`
  local tr = track.new(head, cur)
  local removed, inserted = {}, {}
  for _, h in ipairs(tr.hunks) do
    local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
    for n = sa, sa + ca - 1 do
      removed[n] = true
    end
    if cb > 0 then
      local at = ca > 0 and sa + ca - 1 or sa
      inserted[at] = inserted[at] or {}
      for b = sb, sb + cb - 1 do
        table.insert(inserted[at], b)
      end
    end
  end
  -- everything in order: buffer lines and what is drawn between them
  local stream = {}
  local function real(b, l)
    table.insert(stream, { real = b, line = l })
  end
  local function virt(list)
    for _, it in ipairs(list or {}) do
      table.insert(stream, it)
    end
  end
  local function pending(at)
    for _, b in ipairs(inserted[at] or {}) do
      real(b, { type = "pending" })
    end
  end
  pending(0)
  for h = 1, #head do
    virt(before[h])
    if removed[h] then
      table.insert(stream, { kind = "pending_delete", text = head[h] })
    else
      local r = info[h]
      real(track.forward(tr, h), { type = r and r.type or "context", old_line = r and r.old_line or nil, head_line = h })
    end
    virt(after[h])
    pending(h)
  end
  virt(acc)
  -- what is drawn above each line; the annotations' lines
  local out = { lines = {}, above = {}, tail = {}, annotations = {}, changes = {}, pending = #tr.hunks }
  local waiting, last, unplaced = {}, 0, {}
  for _, s in ipairs(stream) do
    if s.real then
      if #waiting > 0 then
        out.above[s.real], waiting = waiting, {}
      end
      out.lines[s.real] = s.line
      last = s.real
      for _, a in ipairs(unplaced) do
        a.lnum = s.real
      end
      unplaced = {}
    else
      table.insert(waiting, s)
      if s.kind == "annotation" then
        s.at = last
        local a = { lnum = last, item = s.item }
        table.insert(out.annotations, a)
        if last == 0 then
          table.insert(unplaced, a)
        end
      end
    end
  end
  out.tail = waiting
  for _, a in ipairs(unplaced) do
    a.lnum = math.max(1, #cur)
  end
  -- a line the stream left out (cannot happen with a consistent diff)
  for b = 1, #cur do
    out.lines[b] = out.lines[b] or { type = "pending" }
  end
  -- where changes start: removed lines above, or the first of a run of
  -- changed lines
  for b = 1, #cur do
    local removed_above = false
    for _, it in ipairs(out.above[b] or {}) do
      if it.kind == "delete" or it.kind == "pending_delete" then
        removed_above = true
      end
    end
    local t = out.lines[b].type
    local prev = b > 1 and out.lines[b - 1].type or "context"
    if removed_above or (t ~= "context" and t ~= prev) then
      table.insert(out.changes, b)
    end
  end
  out.w = math.max(M.MIN_DIGITS, #tostring(math.max(#cur, max_old)))
  return out
end

local function rjust(n, w)
  local s = n and tostring(n) or ""
  return string.rep(" ", w - #s) .. s
end

local SIGN = { context = " ", add = "+", pending = M.PENDING_SIGN }
local SIGN_HL = { add = "GitlabDiffAdd", pending = "GitlabDiffPending" }

--- The gutter of buffer line `lnum` (inline virtual text): the old line
--- number, the buffer's, the sign.
---@param l gg.ui.diff.LiveLine
---@param lnum integer
---@param w integer
---@return { [1]: string, [2]: string }[]
function M.gutter(l, lnum, w)
  local num_hl = l.type == "pending" and "GitlabDiffPending" or "GitlabDiffLineNr"
  return {
    { " " .. rjust(l.old_line, w) .. " ", "GitlabDiffLineNr" },
    { rjust(lnum, w), num_hl },
    { " ", "GitlabDiffLineNr" },
    { SIGN[l.type] or " ", SIGN_HL[l.type] or "GitlabDiffLineNr" },
    { " ", "GitlabDiffLineNr" },
  }
end

--- The tint of a buffer line (nil: none).
---@param l gg.ui.diff.LiveLine
---@return string|nil
function M.tint(l)
  if l.type == "add" then
    return "GitlabDiffAddLine"
  elseif l.type == "pending" then
    return "GitlabDiffPendingLine"
  end
  return nil
end

-- tabs as spaces (virtual text shows a tab as one cell)
local function untab(s, ts)
  if not s:find("\t", 1, true) then
    return s
  end
  local out, col = {}, 0
  for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    if ch == "\t" then
      local n = ts - col % ts
      table.insert(out, string.rep(" ", n))
      col = col + n
    else
      table.insert(out, ch)
      col = col + 1
    end
  end
  return table.concat(out)
end
M.untab = untab

-- `chunks` filled with spaces in `hl` up to `width` cells
local function fill(chunks, width, hl)
  local used = 0
  for _, c in ipairs(chunks) do
    used = used + vim.fn.strdisplaywidth(c[1])
  end
  if used < width then
    table.insert(chunks, { string.rep(" ", width - used), hl })
  end
  return chunks
end

--- A removed line as one virtual line, `width` cells wide.
---@param it gg.ui.diff.LiveItem
---@param w integer the gutter's digits
---@param width integer
---@param ts? integer tabstop (default 8)
---@return { [1]: string, [2]: string|string[] }[]
function M.removed(it, w, width, ts)
  local pending = it.kind == "pending_delete"
  local tint = "GitlabDiffDeleteLine"
  local text = untab((it.text or ""):gsub("\r", ""), ts or 8)
  return fill({
    { " " .. rjust(it.old_line, w) .. " " .. string.rep(" ", w) .. " ", { tint, "GitlabDiffLineNr" } },
    { "-", { tint, pending and "GitlabDiffPending" or "GitlabDiffDelete" } },
    { " " .. text, tint },
  }, width, tint)
end

--- A doc (an annotation drawn by its source) as virtual lines: each mark's
--- group over its bytes (the higher priority on top), a line's edge to
--- edge tint filled out to `width` cells.
---@param d gg.ui.Doc
---@param width integer
---@return { [1]: string, [2]: string|string[] }[][]
function M.virt_lines(d, width)
  local by_row = {}
  for _, m in ipairs(d.marks) do
    by_row[m.row] = by_row[m.row] or {}
    table.insert(by_row[m.row], m)
  end
  local backgrounds = {}
  for _, h in ipairs(d.line_hls) do
    backgrounds[h.row] = h.hl
  end
  local out = {}
  for i, s in ipairs(d.lines) do
    local row = i - 1
    local marks = by_row[row] or {}
    table.sort(marks, function(a, b)
      return (a.priority or 100) < (b.priority or 100)
    end)
    local base = backgrounds[row]
    local cuts = { [0] = true, [#s] = true }
    for _, m in ipairs(marks) do
      if m.hl_eol and (m.end_row or row) > row then
        base = m.hl
      else
        cuts[math.max(0, math.min(#s, m.col))] = true
        cuts[math.max(0, math.min(#s, m.end_col or #s))] = true
      end
    end
    local at = vim.tbl_keys(cuts)
    table.sort(at)
    local chunks = {}
    for k = 1, #at - 1 do
      local from, to = at[k], at[k + 1]
      if to > from then
        local hls = base and { base } or {}
        for _, m in ipairs(marks) do
          local whole = m.hl_eol and (m.end_row or row) > row
          if not whole and m.col <= from and (m.end_col or #s) >= to then
            table.insert(hls, m.hl)
          end
        end
        table.insert(chunks, { s:sub(from + 1, to), #hls > 0 and hls or "Normal" })
      end
    end
    out[i] = base and fill(chunks, width, base) or (#chunks > 0 and chunks or { { "", "Normal" } })
  end
  return out
end

--- The next (`dir` 1) or previous (-1) of `list` (sorted buffer lines)
--- from `lnum`, wrapping around.
---@param list integer[]
---@param lnum integer
---@param dir integer
---@return integer|nil
function M.step(list, lnum, dir)
  if #list == 0 then
    return nil
  end
  if dir > 0 then
    for _, n in ipairs(list) do
      if n > lnum then
        return n
      end
    end
    return list[1]
  end
  for i = #list, 1, -1 do
    if list[i] < lnum then
      return list[i]
    end
  end
  return list[#list]
end

return M
