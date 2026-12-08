--- A compact unified diff, as the git screens show it under a file (the
--- status's inline diff, the commit popup's staged changes). Pure.
---
---   @@ -8,3 +8,3 @@ function foo() ──────────────────────
---    8  8   a
---    9    - local b = 1
---       9 + local b = 2
---
--- Each hunk has a header (the range, the function it is in, a rule to the
--- edge); each line the old and the new line number, the sign and the
--- text. Added and removed lines are tinted, the characters that changed
--- in a replaced line marked.
local intraline = require("gg.ui.diff.intraline")
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")

local M = {}

--- The fewest digits of the line numbers.
M.MIN_DIGITS = 2

local SIGN = { add = "+", delete = "-", context = " " }
local SIGN_HL = { add = "GitlabDiffAdd", delete = "GitlabDiffDelete" }
local LINE_HL = { add = "GitlabDiffAddLine", delete = "GitlabDiffDeleteLine" }
local TEXT_HL = { add = "GitlabDiffAddText", delete = "GitlabDiffDeleteText" }

--- Lines added and removed in `hunks`.
---@param hunks gg.DiffHunk[]|nil
---@return integer added
---@return integer removed
function M.stats(hunks)
  local add, del = 0, 0
  for _, h in ipairs(hunks or {}) do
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

--- `+N −M` as segments (only the parts that are not zero; "" for none).
---@param add integer
---@param del integer
---@return { [1]: string, [2]: string|nil }[]
function M.stat_segments(add, del)
  local out = {}
  if add > 0 then
    table.insert(out, { "+" .. add, "GitlabDiffAdd" })
  end
  if del > 0 then
    if #out > 0 then
      table.insert(out, { " " })
    end
    table.insert(out, { "−" .. del, "GitlabDiffDelete" })
  end
  return out
end

local function digits(hunks)
  local most = 0
  for _, h in ipairs(hunks) do
    most = math.max(most, h.old_start + h.old_count, h.new_start + h.new_count)
  end
  return math.max(M.MIN_DIGITS, #tostring(most))
end

local function rjust(n, w)
  local s = n and tostring(n) or ""
  return string.rep(" ", w - #s) .. s
end

-- the characters that changed inside a replaced line, per line index
local function changed(lines)
  local out = {}
  local i, n = 1, #lines
  while i <= n do
    if lines[i].kind == "delete" then
      local dels = i
      while i <= n and lines[i].kind == "delete" do
        i = i + 1
      end
      local adds = i
      while i <= n and lines[i].kind == "add" do
        i = i + 1
      end
      for k = 0, math.min(adds - dels, i - adds) - 1 do
        local a, b = intraline.ranges(text.clean(lines[dels + k].text), text.clean(lines[adds + k].text))
        if a then
          out[dels + k], out[adds + k] = a, b
        end
      end
    else
      i = i + 1
    end
  end
  return out
end

--- A hunk's header line: its range, the function it is in, a rule to
--- `width` cells.
---@param h gg.DiffHunk
---@param indent integer
---@param width integer
---@return gg.ui.Line
function M.header(h, indent, width)
  local l = line.new():add(string.rep(" ", indent))
  local range = ("@@ -%d,%d +%d,%d @@"):format(h.old_start, h.old_count, h.new_start, h.new_count)
  l:add(range, "GitlabDiffHunk")
  local section = vim.trim(text.clean(h.section or ""))
  if section ~= "" then
    l:add(" "):add(text.truncate(section, math.max(1, width - l.cells - 4)), "GitlabGitHunkSection")
  end
  if width - l.cells > 2 then
    l:add(" " .. string.rep("─", width - l.cells - 1), "GitlabGitHunkRule")
  end
  return l
end

---@class gg.ui.git.HunksOpts
---@field indent integer columns before the line numbers
---@field width integer the rule of a hunk's header ends here
---@field info? fun(hunk: integer, line: integer|nil): table the metadata of a line (`line` nil: the hunk's header)

--- Append `hunks` to `d`.
---@param d gg.ui.Doc
---@param hunks gg.DiffHunk[]
---@param opts gg.ui.git.HunksOpts
function M.render(d, hunks, opts)
  local lead = string.rep(" ", opts.indent)
  local info = opts.info or function()
    return nil
  end
  local w = digits(hunks)
  for hi, h in ipairs(hunks) do
    d:line(M.header(h, opts.indent, opts.width), info(hi, nil))
    local marks = changed(h.lines)
    for li, dl in ipairs(h.lines) do
      local l = line.new():add(lead)
      l:add(rjust(dl.kind ~= "add" and dl.old_line or nil, w), "GitlabDiffLineNr"):add(" ")
      l:add(rjust(dl.kind ~= "delete" and dl.new_line or nil, w), "GitlabDiffLineNr"):add(" ")
      l:add(SIGN[dl.kind], SIGN_HL[dl.kind]):add(" ")
      local col = l.bytes
      l:add(text.clean(dl.text))
      local lnum = d:line(l, info(hi, li))
      if LINE_HL[dl.kind] then
        d:line_tint(lnum, LINE_HL[dl.kind])
      end
      for _, r in ipairs(marks[li] or {}) do
        table.insert(d.marks, { row = lnum - 1, col = col + r[1], end_col = col + r[2], hl = TEXT_HL[dl.kind], priority = 110 })
      end
    end
  end
end

return M
