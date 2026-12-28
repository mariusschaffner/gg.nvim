--- A review's threads as diff annotations: the cards beside the diff, the
--- marks on its lines, and (in the edit mode, where there is no room for the
--- cards) the Activity tab's comment boxes under the line they are on. Pure.
---
---   ▎ Anna Berg  14:02                         line 40
---   ▎   Does this also retry on a 404?
---   ▎ Max Frey  14:10
---   ▎   Good point. Only when transient(err) says so.
---
---   ▎ ✓ Ben Ott                                line 42
---   ▎   log.warn prints the token when the…  1 reply
---
--- The colour of a card says how its thread stands (unresolved, resolved,
--- pending); the names keep their author's. A resolved thread is folded to
--- two rows until it is opened.
local activity = require("gg.ui.detail.activity.render")
local activity_model = require("gg.ui.detail.activity.model")
local date = require("gg.ui.lib.date")
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")
local user_hl = require("gg.ui.lib.user_hl")

local M = {}

M.BAR = "▎"
M.ICON = { unresolved = "●", resolved = "✓", pending = "◌", plain = "•", slot = "✎" }
M.HL = {
  unresolved = "GitlabThreadUnresolved",
  resolved = "GitlabThreadResolved",
  pending = "GitlabThreadPending",
  plain = "GitlabThreadPlain",
  slot = "GitlabDetailBorderEditing",
}

---@class gg.ui.ReviewDrawOpts
---@field state? gg.ui.ActivityState folded threads, expanded long comments
---@field me? string signed-in username
---@field utc_offset? integer
---@field user_colors? table<string, string>
---@field fold? string first key of `toggle_fold`
---@field open? table<string, boolean> thread id -> its card is open (nil: unless it is resolved)
---@field laid? boolean the card has a border of its own, which says where the thread is
---@field slot? gg.ui.ReviewSlot the place kept for a composer

---@class gg.ui.ReviewSlot : gg.ui.ReviewThread where a composer goes: a card of its own, or in a thread's
---@field kind "slot"
---@field height integer rows it takes
---@field thread? string the thread it is in: below its comments, or
---@field note? string|integer in place of this one

--- How a thread stands.
---@param t gg.ui.ReviewThread|gg.ui.ReviewSlot
---@return "unresolved"|"resolved"|"pending"|"plain"|"slot"
function M.state(t)
  if t.kind == "slot" then
    return "slot"
  elseif t.pending then
    return "pending"
  elseif not t.resolvable then
    return "plain"
  end
  return t.resolved and "resolved" or "unresolved"
end

--- The highlight group of a thread: its bar, its line to the code.
---@param t gg.ui.ReviewThread
---@return string
function M.hl(t)
  return M.HL[M.state(t)]
end

--- The mark on a line that has a thread: "● 3", "✓ 2", "◌ pending".
---@param t gg.ui.ReviewThread
---@return gg.ui.Chunk[]
function M.mark(t)
  local state = M.state(t)
  local what = state == "pending" and "pending" or state == "slot" and "" or tostring(1 + #t.replies)
  return { { M.ICON[state] .. " " .. what, M.HL[state] } }
end

--- What a thread is on: "line 40", "lines 3–5", "whole file".
---@param t gg.ui.ReviewThread
---@return string
function M.where(t)
  if t.file_level then
    return "whole file"
  end
  local a = t.anchor or {}
  local n = a.new_line or a.old_line
  local f = t.from and (t.from.new_line or t.from.old_line)
  if n and f and f ~= n then
    return ("lines %d–%d"):format(math.min(f, n), math.max(f, n))
  end
  return n and ("line %d"):format(n) or "whole file"
end

--- The row above the diff that stands for a thread not on one of its lines.
---@param t gg.ui.ReviewThread
---@return string
function M.label(t)
  return t.file_level and "whole file" or (M.where(t) .. " · not in this diff")
end

--- The side a thread goes on side by side: the old one only when it is on
--- an old line alone.
---@param t gg.ui.ReviewThread
---@return "left"|"right"
function M.side(t)
  local a = t.anchor or {}
  return (a.old_line and not a.new_line) and "left" or "right"
end

--- Is the card of a thread folded to its first line?
---@param t gg.ui.ReviewThread
---@param open? table<string, boolean>
---@return boolean
function M.folded(t, open)
  local want = open and open[t.id]
  if want == nil then
    return t.resolved == true
  end
  return not want
end

--- Draw the card of a thread, `width` cells wide. Rows carry `{ kind =
--- "comment", thread, note, long }`; those kept for a composer `kind =
--- "slot"`.
---@param d gg.ui.Doc
---@param t gg.ui.ReviewThread|gg.ui.ReviewSlot
---@param width integer
---@param opts gg.ui.ReviewDrawOpts
function M.card(d, t, width, opts)
  local slot = not opts.laid and opts.slot or nil -- (over the code the composer is below the card)
  local function keep(s)
    for _ = 1, s.height do
      d:blank({ kind = "slot", thread = t.id })
    end
  end
  if t.kind == "slot" then
    ---@cast t gg.ui.ReviewSlot
    return keep(t)
  end
  local hl = M.hl(t)
  local first = true
  -- one row: `segs` on the left, `right` at the end
  local function row(segs, right, info)
    local l = line.new():add(M.BAR, hl):add(" ")
    local rw = 0
    for _, s in ipairs(right or {}) do
      rw = rw + text.width(s[1])
    end
    local room = width - 1 - (rw > 0 and rw + 1 or 0)
    for _, s in ipairs(segs) do
      local left = room - l.cells
      if left > 0 then
        l:add(text.truncate(s[1], left), s[2])
      end
    end
    if rw > 0 then
      l:pad_to(width - 1 - rw)
      for _, s in ipairs(right or {}) do
        l:add(s[1], s[2])
      end
    end
    local lnum = d:line(l, info)
    d:line_tint(lnum, "GitlabThreadCard")
  end
  local function place(info)
    if not first then
      return nil
    end
    first = false
    info.head = true
    local out = {}
    if t.outdated then
      table.insert(out, { opts.laid and "outdated" or "outdated · ", "GitlabBadgeOutdated" })
    end
    if not opts.laid then
      table.insert(out, { M.where(t), "GitlabDetailMuted" })
    end
    return out
  end
  local function name_hl(note)
    local who = note.author and note.author.username
    return who and user_hl.group(who, opts.user_colors) or "GitlabTimelineActor"
  end
  local mine = slot and slot.thread == t.id and slot or nil
  if M.folded(t, opts.open) and not mine then
    local info = { kind = "comment", thread = t.id, note = t.root.id, folded = true }
    local quiet = t.resolved and "GitlabDetailMuted" or nil
    row({ { M.ICON[M.state(t)] .. " ", hl }, { activity_model.display_name(t.root.author), quiet or name_hl(t.root) } }, place(info), info)
    local said = text.clean(((t.root.body or ""):match("^%s*([^\n]*)")) or "")
    local n = #t.replies
    row({ { "  " .. said, quiet or "GitlabDetailValue" } }, n > 0 and { { ("%d %s"):format(n, n == 1 and "reply" or "replies"), "GitlabDetailMuted" } } or nil, info)
    return
  end
  local notes = { t.root }
  for _, n in ipairs(t.replies) do
    table.insert(notes, n)
  end
  for _, note in ipairs(notes) do
    if mine and mine.note == note.id then
      keep(mine)
      first = false
    else
      local info = { kind = "comment", thread = t.id, note = note.id }
      local head = {}
      if first and t.resolved then
        table.insert(head, { M.ICON.resolved .. " ", hl })
      end
      table.insert(head, { activity_model.display_name(note.author), name_hl(note) })
      if note.pending then
        table.insert(head, { "  pending", M.HL.pending })
      else
        table.insert(head, { "  " .. date.hhmm(note.created_at, opts.utc_offset), "GitlabTimelineTime" })
      end
      row(head, place(info), info)
      local wrapped = {}
      for _, src in ipairs(activity_model.body_lines(note.body)) do
        vim.list_extend(wrapped, text.wrap(src, width - 5))
      end
      if #wrapped == 0 then
        wrapped = { "(empty comment)" }
      end
      local rest = { kind = "comment", thread = t.id, note = note.id }
      local long = #wrapped > activity_model.COMMENT_LINES
      local all = long and ((opts.state or {}).expanded_notes or {})[note.id] == true
      info.long, rest.long = long or nil, long or nil
      for i, s in ipairs(wrapped) do
        if long and not all and i > activity_model.COMMENT_LINES then
          local more = ("  … %d more lines"):format(#wrapped - activity_model.COMMENT_LINES)
          row({ { more, "GitlabTimelineMore" }, { opts.fold and (" [" .. opts.fold .. "]") or "", "GitlabHintKey" } }, nil, rest)
          break
        end
        row({ { "  " .. s, "GitlabDetailValue" } }, nil, rest)
      end
      local reactions = activity_model.reactions(note.reactions)
      if #reactions > 0 then
        local segs = { { "  ", nil } }
        for i, r in ipairs(reactions) do
          table.insert(segs, { (i > 1 and "  " or "") .. r[1], "GitlabReaction" })
          table.insert(segs, { " " .. r[2], "GitlabTimelineMore" })
        end
        row(segs, nil, rest)
      end
    end
  end
  if mine and not mine.note then
    keep(mine)
  end
end

--- The drawer of a review's threads between the lines (`gg.ui.diff.Drawer`),
--- for the edit mode.
---@param opts gg.ui.ReviewDrawOpts
---@return gg.ui.diff.Drawer
function M.drawer(opts)
  return {
    draw = function(d, t, width)
      activity.thread(d, t, {
        width = math.max(30, width),
        status = "ready",
        state = opts.state,
        me = opts.me,
        utc_offset = opts.utc_offset,
        user_colors = opts.user_colors,
        keys = { fold = opts.fold },
      })
    end,
    side = M.side,
  }
end

--- The files pane's badges of a review: pending comments, then the
--- unresolved threads ("●2"); a file whose threads are all resolved says so.
---@param counts table<string, { threads: integer, unresolved: integer, pending: integer }> by path
---@return table<string, table[]>
function M.badges(counts)
  local out = {}
  for path, c in pairs(counts or {}) do
    local b = {}
    if (c.pending or 0) > 0 then
      table.insert(b, { "◌" .. c.pending, M.HL.pending })
    end
    if (c.unresolved or 0) > 0 then
      table.insert(b, { "●" .. c.unresolved, M.HL.unresolved })
    elseif (c.threads or 0) > 0 then
      table.insert(b, { "✓" .. c.threads, "GitlabDetailMuted" })
    end
    out[path] = b
  end
  return out
end

return M
