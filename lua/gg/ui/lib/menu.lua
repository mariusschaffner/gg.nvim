--- How a menu of keys is drawn: "[w] reword" cells in columns, under the
--- titles of their sections. Pure.
local doc = require("gg.ui.lib.doc")
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")

local M = {}

M.GAP = 3 -- between two columns
M.MAX_COLUMNS = 3
M.HELP_MIN = 38 -- a column of the help is not cut narrower than this

-- the cell of an entry: its key, padded to `kw`, and what it does
local function cell(l, e, kw, width)
  local from = l.cells
  l:add("[", e.enabled and "GitlabHintKey" or "GitlabDetailMuted")
  l:add(e.key, e.enabled and "GitlabHintKey" or "GitlabDetailMuted")
  l:add("]", e.enabled and "GitlabHintKey" or "GitlabDetailMuted")
  l:pad_to(from + kw + 3)
  l:add(text.truncate(e.desc, math.max(1, width - kw - 3)), e.enabled and "GitlabHintText" or "GitlabDetailMuted")
end

--- The size of the widest key and the widest cell of `sections`.
---@param sections gg.ui.MenuSection[]
---@return integer key
---@return integer cell
function M.measure(sections)
  local kw, dw = 1, 1
  for _, s in ipairs(sections) do
    for _, e in ipairs(s.entries) do
      kw, dw = math.max(kw, text.width(e.key)), math.max(dw, text.width(e.desc))
    end
  end
  return kw, kw + 3 + dw
end

-- the lines of one section: its title, then its entries one below the other
local function block(s)
  local out = { { title = s.title } }
  for _, e in ipairs(s.entries) do
    table.insert(out, { entry = e })
  end
  return out
end

-- the sections in `n` columns of about the same height, none of them split
local function flow(sections, n)
  local total = 0
  for _, s in ipairs(sections) do
    total = total + #s.entries + 2
  end
  local columns, at = { {} }, 1
  for _, s in ipairs(sections) do
    local lines = block(s)
    local here = columns[at]
    if #here > 0 and at < n and #here + #lines / 2 > total / n then
      at = at + 1
      columns[at] = {}
      here = columns[at]
    end
    if #here > 0 then
      table.insert(here, {})
    end
    vim.list_extend(here, lines)
  end
  local height = 0
  for _, c in ipairs(columns) do
    height = math.max(height, #c)
  end
  return columns, height
end

--- Draw the sections of a help: in as few columns as fit `height`.
---@param sections gg.ui.MenuSection[]
---@param width integer
---@param height integer
---@return gg.ui.Doc
---@return integer used the cells it takes
function M.render_help(sections, width, height)
  local kw, cw = M.measure(sections)
  local columns, rows
  local most = 1
  for n = 1, M.MAX_COLUMNS do
    local room = math.floor((width - 2 - (n - 1) * M.GAP) / n)
    if n > 1 and room < math.min(cw, M.HELP_MIN) then
      break
    end
    most = n
    columns, rows = flow(sections, n)
    if rows <= height then
      break
    end
  end
  cw = math.min(cw, math.floor((width - 2 - (most - 1) * M.GAP) / most))
  local d = doc.new()
  for r = 1, rows do
    local l = line.new():add(" ")
    for c, column in ipairs(columns) do
      local x = column[r]
      if x and (x.title or x.entry) then
        l:pad_to(1 + (c - 1) * (cw + M.GAP))
        if x.title then
          l:add(x.title, "GitlabDetailTitle")
        else
          cell(l, x.entry, kw, cw)
        end
      end
    end
    d:line(l)
  end
  return d, 1 + #columns * cw + (#columns - 1) * M.GAP + 1
end

--- Draw `sections` at most `width` cells wide.
---@param sections gg.ui.MenuSection[]
---@param width integer
---@return gg.ui.Doc
---@return integer used the cells it takes
function M.render(sections, width)
  local kw, cw = M.measure(sections)
  local most = 1
  for _, s in ipairs(sections) do
    most = math.max(most, #s.entries)
  end
  cw = math.min(cw, width - 2)
  local columns = math.max(1, math.min(M.MAX_COLUMNS, most, math.floor((width - 2 + M.GAP) / (cw + M.GAP))))
  local d = doc.new()
  for i, s in ipairs(sections) do
    if s.title then
      if i > 1 then
        d:blank()
      end
      d:line(line.new():add(" "):add(s.title, "GitlabDetailTitle"))
    end
    -- down the columns, so that a column reads as a list
    local rows = math.ceil(#s.entries / columns)
    for r = 1, rows do
      local l = line.new():add(" ")
      for c = 1, columns do
        local e = s.entries[(c - 1) * rows + r]
        if e then
          l:pad_to(1 + (c - 1) * (cw + M.GAP))
          cell(l, e, kw, cw)
        end
      end
      d:line(l)
    end
  end
  return d, 1 + columns * cw + (columns - 1) * M.GAP + 1
end

return M
