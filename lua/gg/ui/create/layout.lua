--- Geometry of a creation popup: a centred box over 70 % of the editor,
--- holding the title float, an optional row of field floats and the body
--- float, stacked with no empty row between them. A popup with a side pane takes 84 %: the
--- pane is right of the others when the box is wide enough, else below the
--- body; without a body (the commit popup) it fills the room below the
--- title. Pure given `area`.
local M = {}

M.SHARE = 70 -- percent of the editor's width and height
M.SIDE_SHARE = 84 -- the same with a side pane
M.SIDE_BESIDE = 130 -- outer columns from which the side pane is beside the others
M.LEFT = 42 -- percent of the width left of a side pane beside them
M.SIDE_BELOW_BODY = 40 -- percent of the rows below the title (and fields) for the body when the side pane is below it
M.MIN_WIDTH = 60 -- outer columns
M.MIN_HEIGHT = 14 -- outer rows
M.GAP = 0 -- empty rows between the floats
M.FIELD_GAP = 2 -- cells between two field floats
local BORDER = 2

---@class gg.ui.CreateRects
---@field title gg.ui.Rect
---@field fields gg.ui.Rect[] left to right
---@field body gg.ui.Rect|nil nil without a body
---@field side? gg.ui.Rect the side pane (with `opts.side`)

--- The popup's outer box: `share` (default 70) % of the area, at least
--- `MIN_WIDTH` x `MIN_HEIGHT` (or the whole area when that is smaller),
--- centred.
---@param area { columns: integer, lines: integer }
---@param share? integer percent
---@return { row: integer, col: integer, width: integer, height: integer }
function M.box(area, share)
  share = share or M.SHARE
  -- whole numbers: 170 * 0.7 is not 119 in floating point
  local width = math.max(math.floor(area.columns * share / 100), M.MIN_WIDTH)
  local height = math.max(math.floor(area.lines * share / 100), M.MIN_HEIGHT)
  width = math.max(BORDER + 1, math.min(width, area.columns))
  height = math.max(BORDER + 1, math.min(height, area.lines))
  return {
    row = math.max(0, math.floor((area.lines - height) / 2)),
    col = math.max(0, math.floor((area.columns - width) / 2)),
    width = width,
    height = height,
  }
end

-- title, fields and body stacked in `box`
local function column(box, nfields)
  local inner_w = box.width - BORDER
  local out = { title = { row = box.row, col = box.col, width = inner_w, height = 1 }, fields = {} }
  local row = box.row + 1 + BORDER + M.GAP
  if nfields > 0 then
    local outer = math.floor((box.width - M.FIELD_GAP * (nfields - 1)) / nfields)
    local col = box.col
    for i = 1, nfields do
      -- the last one takes what the division left over
      local w = i == nfields and (box.col + box.width - col) or outer
      out.fields[i] = { row = row, col = col, width = math.max(1, w - BORDER), height = 1 }
      col = col + w + M.FIELD_GAP
    end
    row = row + 1 + BORDER + M.GAP
  end
  local body_h = box.row + box.height - row - BORDER
  out.body = { row = row, col = box.col, width = inner_w, height = math.max(1, body_h) }
  return out
end

--- Rects (inner sizes, outer positions) of the popup's floats for `nfields`
--- field floats (0 to 2) side by side with equal widths, and with
--- `opts.side` the side pane.
---@param nfields integer
---@param area { columns: integer, lines: integer }
---@param opts? { side?: boolean, body?: boolean } `body = false`: no body, the side pane takes its place
---@return gg.ui.CreateRects
function M.rects(nfields, area, opts)
  if not (opts and opts.side) then
    return column(M.box(area), nfields)
  end
  local box = M.box(area, M.SIDE_SHARE)
  if opts.body == false then
    local out = column(box, nfields)
    out.side, out.body = out.body, nil
    return out
  end
  if box.width >= M.SIDE_BESIDE then
    -- beside: the others on the left, the pane over the whole height
    local left_w = math.floor(box.width * M.LEFT / 100)
    local out = column({ row = box.row, col = box.col, width = left_w, height = box.height }, nfields)
    local col = box.col + left_w + M.FIELD_GAP
    out.side = { row = box.row, col = col, width = math.max(1, box.col + box.width - col - BORDER), height = math.max(1, box.height - BORDER) }
    return out
  end
  -- below: the body gets a share of the rows, the pane the rest
  local out = column(box, nfields)
  local rest = out.body.height + BORDER -- outer rows from the body's top
  local body_outer = math.max(BORDER + 2, math.floor(rest * M.SIDE_BELOW_BODY / 100))
  out.body.height = body_outer - BORDER
  local row = out.body.row + body_outer + M.GAP
  out.side = { row = row, col = box.col, width = out.body.width, height = math.max(1, box.row + box.height - row - BORDER) }
  return out
end

return M
