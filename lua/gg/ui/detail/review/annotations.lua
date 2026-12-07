--- A review's threads as diff annotations: drawn with the Activity tab's
--- comment boxes under the line they are on. Pure.
local activity = require("gg.ui.detail.activity.render")

local M = {}

---@class gg.ui.ReviewDrawOpts
---@field state? gg.ui.ActivityState folded threads, expanded long comments
---@field me? string signed-in username
---@field utc_offset? integer
---@field user_colors? table<string, string>
---@field fold? string first key of `toggle_fold`

--- The side a thread goes on side by side: the old one only when it is on
--- an old line alone.
---@param t gg.ui.ReviewThread
---@return "left"|"right"
function M.side(t)
  local a = t.anchor or {}
  return (a.old_line and not a.new_line) and "left" or "right"
end

--- The drawer of a review's threads (`gg.ui.diff.Drawer`).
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

--- The files pane's badges of a review: pending comments and threads.
---@param counts table<string, { threads: integer, pending: integer }> by path
---@return table<string, table[]>
function M.badges(counts)
  local out = {}
  for path, c in pairs(counts or {}) do
    local b = {}
    if (c.pending or 0) > 0 then
      table.insert(b, { "◷" .. c.pending, "GitlabBadgePending" })
    end
    if (c.threads or 0) > 0 then
      table.insert(b, { "💬" .. c.threads, "GitlabDetailMuted" })
    end
    out[path] = b
  end
  return out
end

return M
