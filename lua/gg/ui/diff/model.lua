--- The files of a diff and the rows of one file's diff. Pure.
---
--- A file's diff is its hunks with the unchanged lines between them
--- collapsed into gap rows. An expanded gap shows its lines, taken from the
--- file's full content (the new side) when that is loaded:
---
---   gap    ⋯ 39 unchanged lines
---   hunk   @@ -40,7 +40,9 @@ local function request(opts)
---   line   context / delete / add, with old and new line numbers
---   gap    ⋯ unchanged lines below
---
--- Sources (a merge request, the git index, a commit) describe their files
--- with `gg.ui.diff.FileSpec`; `M.file` turns one into a `gg.ui.diff.File`.
local gdiff = require("gg.diff")
local intraline = require("gg.ui.diff.intraline")

local M = {}

---@alias gg.ui.diff.Status "A"|"M"|"D"|"R"|"C"|"T"|"U" added, modified, deleted, renamed, copied, type changed, unmerged

---@class gg.ui.diff.FileSpec what a source knows about a file
---@field old_path? string defaults to new_path
---@field new_path? string defaults to old_path
---@field status gg.ui.diff.Status
---@field diff? string the unified diff of the file (parsed here)
---@field hunks? gg.DiffHunk[] instead of `diff`
---@field unavailable? string why there is no diff ("too large", "collapsed", "binary"); nil: computed
---@field loadable? boolean the source can load the missing diff (`sides`)
---@field raw? any the source's own record of the file

---@class gg.ui.diff.File
---@field index integer
---@field path string the new path (the old one of a deleted file)
---@field old_path string
---@field new_path string
---@field status gg.ui.diff.Status
---@field additions integer|nil nil without a diff (too large, collapsed)
---@field deletions integer|nil
---@field hunks gg.DiffHunk[]
---@field unavailable string|nil why there is no diff ("too large", "collapsed", "no text changes")
---@field loadable boolean|nil the missing diff can be loaded
---@field raw any the source's record

---@class gg.ui.diff.Row
---@field kind "gap"|"hunk"|"line"
---@field gap? integer gap index (1 = before the first hunk, #hunks + 1 = after the last)
---@field count? integer|nil unchanged lines in a gap (nil: unknown, the content is not loaded)
---@field hunk? integer hunk index
---@field header? string
---@field type? "context"|"add"|"delete"
---@field old_line? integer
---@field new_line? integer
---@field text? string

local function count(hunks)
  local add, del = 0, 0
  for _, h in ipairs(hunks) do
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

--- One file of a diff.
---@param spec gg.ui.diff.FileSpec
---@param index integer
---@return gg.ui.diff.File
function M.file(spec, index)
  local hunks = spec.hunks or gdiff.parse(spec.diff)
  local f = {
    index = index,
    path = spec.new_path or spec.old_path,
    old_path = spec.old_path or spec.new_path,
    new_path = spec.new_path or spec.old_path,
    status = spec.status or "M",
    hunks = hunks,
    raw = spec.raw,
  }
  if #hunks == 0 then
    if spec.unavailable then
      f.unavailable = spec.unavailable
      f.loadable = spec.loadable == true
    else
      f.unavailable = "no text changes"
      f.additions, f.deletions = 0, 0
    end
    return f
  end
  f.additions, f.deletions = count(hunks)
  return f
end

--- `file` with the hunks of a diff computed later (a file sent without
--- one): the counts follow, and without hunks there are no text changes.
---@param file gg.ui.diff.File
---@param hunks gg.DiffHunk[]
---@return gg.ui.diff.File
function M.with_hunks(file, hunks)
  local f = {}
  for k, v in pairs(file) do
    f[k] = v
  end
  f.hunks, f.unavailable, f.loadable = hunks, nil, nil
  if #hunks == 0 then
    f.unavailable = "no text changes"
    f.additions, f.deletions = 0, 0
  else
    f.additions, f.deletions = count(hunks)
  end
  return f
end

--- The files of a list of specs, in their order.
---@param specs gg.ui.diff.FileSpec[]
---@return gg.ui.diff.File[]
function M.files(specs)
  local out = {}
  for i, spec in ipairs(specs or {}) do
    out[i] = M.file(spec, i)
  end
  return out
end

-- the first line a hunk covers on each side, and the first one after it
local function span(h)
  local old_first = h.old_count == 0 and h.old_start + 1 or h.old_start
  local new_first = h.new_count == 0 and h.new_start + 1 or h.new_start
  return old_first, new_first, old_first + h.old_count, new_first + h.new_count
end

---@class gg.ui.diff.RowsOpts
---@field content? string[] the lines of the file after the change
---@field expanded? table<integer, boolean>|true gap index -> shown in full (true: all)

--- The rows of a file's diff.
---@param file gg.ui.diff.File
---@param opts? gg.ui.diff.RowsOpts
---@return gg.ui.diff.Row[]
function M.rows(file, opts)
  opts = opts or {}
  local rows = {}
  local content, expanded = opts.content, opts.expanded or {}
  local whole = file.status == "A" or file.status == "D" -- the diff is the whole file
  local function gap(index, old_from, new_from, new_to)
    if whole then
      return false
    end
    local count = new_to and (new_to - new_from + 1) or nil
    if count ~= nil and count <= 0 then
      return false
    end
    local open = expanded == true or expanded[index]
    if open and content then
      local last = new_to or #content
      for n = new_from, last do
        table.insert(rows, { kind = "line", type = "context", old_line = old_from + (n - new_from), new_line = n, text = content[n] or "", gap = index })
      end
      return last >= new_from
    end
    table.insert(rows, { kind = "gap", gap = index, count = count, old_line = old_from, new_line = new_from, new_to = new_to })
    return false
  end
  local next_old, next_new = 1, 1
  for i, h in ipairs(file.hunks) do
    local _, new_first, old_next, new_next = span(h)
    local joined = gap(i, next_old, next_new, new_first - 1)
    if not joined then
      table.insert(rows, { kind = "hunk", hunk = i, header = h.header })
    end
    for _, l in ipairs(h.lines) do
      table.insert(rows, { kind = "line", type = l.kind, old_line = l.old_line, new_line = l.new_line, text = l.text, hunk = i })
    end
    next_old, next_new = old_next, new_next
  end
  if #file.hunks > 0 then
    gap(#file.hunks + 1, next_old, next_new, content and #content or nil)
  end
  return rows
end

--- Both sides of a file in full: the old one is `content` with the diff
--- taken back. Nil when the diff was not made to `content` (the file
--- changed since).
---@param file gg.ui.diff.File
---@param content string[] the lines of the file after the change
---@return string[]|nil old
---@return string[]|nil new
function M.sides(file, content)
  local old, new = {}, {}
  for i, s in ipairs(content) do
    new[i] = (s:gsub("\r", ""))
  end
  local at = 1 -- the next line of `new`
  for _, h in ipairs(file.hunks) do
    local old_first, new_first = span(h)
    if new_first - 1 > #new then
      return nil, nil
    end
    for n = at, new_first - 1 do
      table.insert(old, new[n])
    end
    at = new_first
    if #old ~= old_first - 1 then
      return nil, nil
    end
    for _, l in ipairs(h.lines) do
      local text = l.text:gsub("\r", "")
      if l.kind ~= "delete" then
        if new[at] ~= text then
          return nil, nil
        end
        at = at + 1
      end
      if l.kind ~= "add" then
        table.insert(old, text)
      end
    end
  end
  for n = at, #new do
    table.insert(old, new[n])
  end
  return old, new
end

---@class gg.ui.diff.Pair
---@field kind "pair"|"gap"|"hunk"
---@field index? integer the row of a gap or hunk
---@field left? integer the row on the old side (nil: nothing there)
---@field right? integer the row on the new side

--- The rows of a diff side by side: an unchanged line on both sides, in a
--- run of removed lines followed by added ones each removed line beside the
--- added one that replaced it (`intraline.pair`, the pairs whose changed
--- words are marked), the rest beside nothing. Gaps and hunk headers stay
--- across both sides.
---@param rows gg.ui.diff.Row[]
---@return gg.ui.diff.Pair[]
function M.pairs(rows)
  local out = {}
  local i, n = 1, #rows
  local function is(r, kind)
    return r ~= nil and r.kind == "line" and r.type == kind
  end
  while i <= n do
    local r = rows[i]
    if r.kind ~= "line" then
      table.insert(out, { kind = r.kind, index = i })
      i = i + 1
    elseif r.type == "context" then
      table.insert(out, { kind = "pair", left = i, right = i })
      i = i + 1
    else
      local dels, olds = i, {}
      while is(rows[i], "delete") do
        table.insert(olds, (rows[i].text:gsub("\r", "")))
        i = i + 1
      end
      local adds, news = i, {}
      while is(rows[i], "add") do
        table.insert(news, (rows[i].text:gsub("\r", "")))
        i = i + 1
      end
      for _, p in ipairs(intraline.pair(olds, news)) do
        table.insert(out, { kind = "pair", left = p.left and dels + p.left - 1, right = p.right and adds + p.right - 1 })
      end
    end
  end
  return out
end

--- The gap index of every gap of a file (to expand them all).
---@param file gg.ui.diff.File
---@return table<integer, boolean>
function M.all_gaps(file)
  local out = {}
  for i = 1, #file.hunks + 1 do
    out[i] = true
  end
  return out
end

--- The widest line number of the rows (for the gutter).
---@param rows gg.ui.diff.Row[]
---@return integer
function M.max_line(rows)
  local max = 0
  for _, r in ipairs(rows) do
    max = math.max(max, r.old_line or 0, r.new_line or 0, r.new_to or 0)
  end
  return max
end

--- Totals over the files.
---@param files gg.ui.diff.File[]
---@return integer additions
---@return integer deletions
function M.totals(files)
  local a, d = 0, 0
  for _, f in ipairs(files) do
    a, d = a + (f.additions or 0), d + (f.deletions or 0)
  end
  return a, d
end

return M
