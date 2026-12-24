--- Several float groups shown as one screen (e.g. two detail views, one
--- above the other): what `gg.ui.runtime.stack` needs of a screen's
--- group (`hide`, `show`, `close`, `on_close`), for all of them at once.
---
--- The first group is the main one: `members` are its members, and closing
--- it returns to the window it started from. The groups are linked
--- (`FloatGroup:link`), so the focus moves between them freely. Closing any
--- group from outside (`:close`, focus leaving the screen) closes the set;
--- `remove` takes one away without that.
local M = {}

---@class gg.ui.GroupSet
---@field members table<string, gg.ui.Float> the main group's members
---@field groups gg.ui.FloatGroup[] the main group first
---@field private _closed boolean
---@field private _hidden boolean
---@field private _removing table<gg.ui.FloatGroup, true>
---@field private _on_close fun()[]
---@field private _on_foreign fun(guest: gg.ui.Guest, win: integer)[]
---@field private _focus gg.ui.FloatGroup|nil the group that had the focus when hidden
local Set = {}
Set.__index = Set

--- A set of one group, `main`.
---@param main gg.ui.FloatGroup
---@return gg.ui.GroupSet
function M.new(main)
  local self = setmetatable({
    members = main.members,
    groups = {},
    _closed = false,
    _hidden = false,
    _removing = {},
    _on_close = {},
    _on_foreign = {},
  }, Set)
  self:add(main)
  return self
end

--- The main group.
---@return gg.ui.FloatGroup
function Set:main()
  return self.groups[1]
end

--- Add `group` (already open): it is linked to the others and hidden when
--- the set is.
---@param group gg.ui.FloatGroup
function Set:add(group)
  for _, g in ipairs(self.groups) do
    g:link(group)
  end
  table.insert(self.groups, group)
  if self._hidden then
    group:hide()
  end
  group:on_foreign(function(guest, win)
    for _, fn in ipairs(self._on_foreign) do
      fn(guest, win)
    end
  end)
  group:on_close(function()
    if not self._removing[group] then
      self:close({ restore = false })
    end
  end)
end

--- Run `fn(guest, win)` when the user opened a buffer of their own in one of the
--- groups (`FloatGroup:on_foreign`).
---@param fn fun(guest: gg.ui.Guest, win: integer)
function Set:on_foreign(fn)
  table.insert(self._on_foreign, fn)
end

--- Close `group` and take it out of the set; the others stay.
---@param group gg.ui.FloatGroup
function Set:remove(group)
  for i, g in ipairs(self.groups) do
    if g == group then
      table.remove(self.groups, i)
      break
    end
  end
  for _, g in ipairs(self.groups) do
    g:unlink(group)
  end
  self._removing[group] = true
  group:close({ restore = false })
end

-- the group whose window has the focus
---@private
function Set:_focused()
  local cur = vim.api.nvim_get_current_win()
  for _, g in ipairs(self.groups) do
    if g:name_of(cur) then
      return g
    end
  end
  return nil
end

--- Hide every group; the one with the focus gets it back on `show`.
function Set:hide()
  if self._closed or self._hidden then
    return
  end
  self._hidden = true
  self._focus = self:_focused() or self._focus
  for _, g in ipairs(self.groups) do
    g:hide()
  end
end

--- Show every group again; the one that had the focus last, so it keeps it.
function Set:show()
  if self._closed or not self._hidden then
    return
  end
  self._hidden = false
  local last = self._focus and vim.tbl_contains(self.groups, self._focus) and self._focus or self.groups[1]
  for _, g in ipairs(self.groups) do
    if g ~= last then
      g:show()
    end
  end
  last:show()
end

--- Focus the window that had the focus last.
function Set:enter()
  local last = self.groups[1]
  for _, g in ipairs(self.groups) do
    if (g.entered or 0) > (last.entered or 0) then
      last = g
    end
  end
  last:enter()
end

--- Lay every group out again.
function Set:relayout()
  for _, g in ipairs(self.groups) do
    g:relayout()
  end
end

--- Close every group (the main one last, restoring its window unless
--- `opts.restore == false`), then run the `on_close` hooks.
---@param opts? { restore?: boolean }
function Set:close(opts)
  if self._closed then
    return
  end
  self._closed = true
  for i = #self.groups, 2, -1 do
    self.groups[i]:close({ restore = false })
  end
  self.groups[1]:close(opts)
  for _, fn in ipairs(self._on_close) do
    pcall(fn)
  end
end

--- Run `fn` once when the set closes.
---@param fn fun()
function Set:on_close(fn)
  table.insert(self._on_close, fn)
end

---@return boolean
function Set:is_hidden()
  return self._hidden
end

---@return boolean
function Set:is_closed()
  return self._closed
end

return M
