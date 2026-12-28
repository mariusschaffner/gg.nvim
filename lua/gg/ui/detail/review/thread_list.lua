--- The threads of a review by file, and as a list to choose from. Pure.
---
---   ● lua/http.lua:41  should this back off on 429 only?
---   ◌ lua/http.lua:57  rename this
---   ✓ lua/retry.lua  why a new module?
---
--- `●` an unresolved thread, `✓` a resolved one, `◌` a pending comment, `•` a
--- comment that cannot be resolved.
local annotations = require("gg.ui.detail.review.annotations")
local text = require("gg.ui.lib.text")
local threads = require("gg.ui.detail.review.threads")

local M = {}

---@class gg.ui.ThreadGroup
---@field file gg.ui.diff.File
---@field threads gg.ui.ReviewThread[]

--- The threads of every file that has some, in the order of `files`.
---@param files gg.ui.diff.File[]
---@param discussions gg.Discussion[]|nil
---@param drafts gg.DraftNote[]|nil
---@param opts? gg.ui.ReviewThreadOpts
---@return gg.ui.ThreadGroup[]
---@return integer count threads in all
function M.groups(files, discussions, drafts, opts)
  local out, count = {}, 0
  for _, f in ipairs(files or {}) do
    local list = threads.for_file(f, discussions, drafts, opts)
    if #list > 0 then
      -- by line; comments on the file first
      for i, t in ipairs(list) do
        t.order = i
      end
      table.sort(list, function(a, b)
        local la = a.file_level and 0 or (a.anchor.new_line or a.anchor.old_line or 0)
        local lb = b.file_level and 0 or (b.anchor.new_line or b.anchor.old_line or 0)
        if la ~= lb then
          return la < lb
        end
        return a.order < b.order
      end)
      table.insert(out, { file = f, threads = list })
      count = count + #list
    end
  end
  return out, count
end

---@class gg.ui.ThreadEntry
---@field text string
---@field index integer the file's
---@field thread string its id

--- One entry per thread, those still open first.
---@param groups gg.ui.ThreadGroup[]
---@return gg.ui.ThreadEntry[]
function M.entries(groups)
  local open, resolved = {}, {}
  for _, g in ipairs(groups) do
    for _, t in ipairs(g.threads) do
      local state = annotations.state(t)
      local n = not t.file_level and t.anchor and (t.anchor.new_line or t.anchor.old_line)
      local first = text.clean(((t.root.body or ""):match("^%s*([^\n]*)")) or "")
      table.insert(state == "resolved" and resolved or open, {
        text = ("%s %s%s  %s"):format(annotations.ICON[state], g.file.path, n and (":" .. n) or "", first),
        index = g.file.index,
        thread = t.id,
      })
    end
  end
  return vim.list_extend(open, resolved)
end

return M
