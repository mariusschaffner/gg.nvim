--- Geometry for the boxes of a screen: over the whole editor, or in the area
--- of an ordinary window.
local M = {}

---@class gg.ui.Rect
---@field row integer outer top row (border included)
---@field col integer outer left column
---@field width integer inner width
---@field height integer inner height

---@class gg.ui.StackItem
---@field height? integer fixed inner height
---@field fill? boolean takes the remaining height (one item)

--- The editor area floats may use: all columns, all lines but the command line.
---@return { columns: integer, lines: integer }
function M.editor()
  return { columns = vim.o.columns, lines = vim.o.lines - vim.o.cmdheight }
end

--- Rects for bordered floats stacked top to bottom, full width, `gap` blank
--- rows between them. Pure given `area`.
---@param items gg.ui.StackItem[]
---@param opts? { gap?: integer, area?: { columns: integer, lines: integer } }
---@return gg.ui.Rect[]
function M.stack(items, opts)
  opts = opts or {}
  local area = opts.area or M.editor()
  local gap = opts.gap or 1
  local border = 2
  local width = math.max(1, area.columns - border)
  local used = 0
  for i, item in ipairs(items) do
    used = used + border + (item.fill and 0 or (item.height or 1))
    if i > 1 then
      used = used + gap
    end
  end
  local fill_h = math.max(1, area.lines - used)
  local rects = {}
  local row = 0
  for i, item in ipairs(items) do
    if i > 1 then
      row = row + gap
    end
    local h = item.fill and fill_h or (item.height or 1)
    rects[i] = { row = row, col = 0, width = width, height = h }
    row = row + h + border
  end
  return rects
end

M.SIDEBAR_WIDTH = 34 -- outer, border included
M.SIDEBAR_GAP = 0 -- boxes touch: a gap would show the buffer behind
M.NARROW = 100 -- below this many columns there is no sidebar
M.HEADER_MAX = 0.55 -- the header takes at most this share of the height
M.DETAIL_GAP = 0 -- empty rows between the header and the boxes below it (none: a gap would show the buffer behind)

--- True when a detail view has room for its sidebar.
---@param area? { columns: integer, lines: integer }
---@return boolean
function M.has_sidebar(area)
  area = area or M.editor()
  return area.columns >= M.NARROW
end

--- The largest header height (inner) for `area`.
---@param area? { columns: integer, lines: integer }
---@return integer
function M.header_max(area)
  area = area or M.editor()
  return math.max(1, math.floor((area.lines - 4) * M.HEADER_MAX))
end

--- Rects for a detail view: the header across the top, the content below
--- it (`DETAIL_GAP` rows apart) and, when `sidebar` is set and the editor is
--- wide enough, a sidebar to the right of the content (to its left with
--- `left`). `gap` replaces `DETAIL_GAP`. Pure given `area`.
---@param opts { header_h: integer, sidebar?: boolean, left?: boolean, gap?: integer, area?: { columns: integer, lines: integer } }
---@return { header: gg.ui.Rect, content: gg.ui.Rect, sidebar?: gg.ui.Rect }
function M.detail(opts)
  local area = opts.area or M.editor()
  local border = 2
  local header_h = math.max(1, math.min(opts.header_h, M.header_max(area)))
  local full = math.max(1, area.columns - border)
  local below = header_h + border + (opts.gap or M.DETAIL_GAP)
  local content_h = math.max(1, area.lines - below - border)
  local out = {
    header = { row = 0, col = 0, width = full, height = header_h },
  }
  if opts.sidebar and opts.left and M.has_sidebar(area) then
    local content_col = M.SIDEBAR_WIDTH + M.SIDEBAR_GAP
    out.sidebar = { row = below, col = 0, width = M.SIDEBAR_WIDTH - border, height = content_h }
    out.content = { row = below, col = content_col, width = math.max(1, area.columns - content_col - border), height = content_h }
  elseif opts.sidebar and M.has_sidebar(area) then
    local side_col = area.columns - M.SIDEBAR_WIDTH
    out.content = { row = below, col = 0, width = math.max(1, side_col - M.SIDEBAR_GAP - border), height = content_h }
    out.sidebar = { row = below, col = side_col, width = M.SIDEBAR_WIDTH - border, height = content_h }
  else
    out.content = { row = below, col = 0, width = full, height = content_h }
  end
  return out
end

M.HALVES_MIN = 30 -- the fewest editor lines two stacked detail views need

---@class gg.ui.Area
---@field row integer top row on the editor
---@field col integer left column on the editor
---@field columns integer
---@field lines integer

--- An area cut into two, one above the other (the upper one
--- gets the odd line). Nil when it has fewer than `HALVES_MIN` lines. Pure
--- given `area`.
---@param area? gg.ui.Area|{ columns: integer, lines: integer }
---@return gg.ui.Area|nil upper
---@return gg.ui.Area|nil lower
function M.halves(area)
  area = area or M.editor()
  if area.lines < M.HALVES_MIN then
    return nil, nil
  end
  local upper = math.ceil(area.lines / 2)
  local row, col = area.row or 0, area.col or 0
  return { row = row, col = col, columns = area.columns, lines = upper },
    { row = row + upper, col = col, columns = area.columns, lines = area.lines - upper }
end

--- Move every rect of `rects` by `row` rows and `col` columns. Pure.
---@param rects table<string, gg.ui.Rect>
---@param row integer
---@param col integer
---@return table<string, gg.ui.Rect>
function M.offset(rects, row, col)
  local out = {}
  for name, r in pairs(rects) do
    out[name] = { row = r.row + row, col = r.col + col, width = r.width, height = r.height }
  end
  return out
end

M.SPLIT_SHARE = 0.35 -- of a split side pane, for its lower box
M.SPLIT_MIN = 3

--- Split a side pane's rect into two boxes, one above the other: the lower
--- one takes `SPLIT_SHARE` of the height (at least `SPLIT_MIN` rows). Nil
--- for the lower box when there is no room for both.
---@param rect gg.ui.Rect
---@return gg.ui.Rect upper
---@return gg.ui.Rect|nil lower
function M.split(rect)
  local border = 2
  local room = rect.height - border -- the second box's border comes out of the height
  local lower_h = math.max(M.SPLIT_MIN, math.floor(room * M.SPLIT_SHARE))
  local upper_h = room - lower_h
  if upper_h < M.SPLIT_MIN then
    return rect, nil
  end
  return { row = rect.row, col = rect.col, width = rect.width, height = upper_h },
    { row = rect.row + upper_h + border, col = rect.col, width = rect.width, height = lower_h }
end

return M
