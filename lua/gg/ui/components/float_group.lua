--- A set of floats that live and die together.
---
--- * Closing any member closes them all.
--- * In a frame (`opts.frame`, `gg.ui.components.frame`) the members are part of
---   an ordinary window: the user comes and goes as with any other. Without
---   one they cover the editor: leaving to a window outside the group closes
---   them too, and the window that was current before gets the focus back.
--- * A file the user opens in a member (`:edit`, `gf`, `<C-o>`) does not
---   belong there: `on_foreign` tells the stack, which closes the screens and
---   shows it in the window under them.
--- * `VimResized` recomputes the layout.
--- * The focused member's border uses the active highlight.
--- * A member with a right border label (`title_right`, `footer_right`) gets
---   its labels rebuilt when its width or its border colour changes.
--- * `hide` / `show` keep the group alive while another screen covers it
---   (see `gg.ui.runtime.stack`); while hidden, leaving the group does
---   not close it.
--- * `hold` keeps it open while a prompt outside the group has the focus.
--- * `link` joins two groups shown side by side (one screen): the focus moves
---   between them without either closing.
local float = require("gg.ui.components.float")

local M = {}

-- the open groups, so a prompt can hold the one that has the focus
---@type table<gg.ui.FloatGroup, true>
local live = setmetatable({}, { __mode = "k" })

---@class gg.ui.GroupMemberSpec : gg.ui.FloatSpec
---@field name string
---@field border_hl? string this member's border (default: the group's)
---@field border_active_hl? string this member's border while focused
---@field winhighlight? string extra 'winhighlight' entries ("CursorLine:X")

---@class gg.ui.FloatGroup
---@field members table<string, gg.ui.Float>
---@field entered integer|nil when a member got the focus last
---@field frame gg.ui.Frame|nil the window the members belong to
---@field private _order string[]
---@field private _layout fun(): table<string, gg.ui.Rect>
---@field private _augroup integer
---@field private _prev_win integer
---@field private _closed boolean
---@field private _on_close fun()[]
---@field private _on_resize fun()[]
---@field private _on_foreign fun(guest: gg.ui.Guest, win: integer)[]
---@field private _border { active: string, inactive: string }
---@field private _borders table<integer, { active: string, inactive: string }> per member window
---@field private _hidden boolean
---@field private _focus string|nil member focused when the group was hidden
---@field private _specs table<string, { focusable: boolean, winhl?: string, border?: string|string[] }>
---@field private _closed_au table<string, integer> WinClosed autocmd per member
local Group = {}
Group.__index = Group

local function winhighlight(border, extra)
  local s = ("FloatBorder:%s,FloatTitle:GitlabPickerTitle,FloatFooter:GitlabPickerFooter"):format(border)
  return extra and (s .. "," .. extra) or s
end

--- Create a group. `layout()` returns a rect per member name.
---@param opts { layout: fun(): table<string, gg.ui.Rect>, border_hl?: string, border_active_hl?: string, frame?: gg.ui.Frame }
---@return gg.ui.FloatGroup
function M.new(opts)
  local self = setmetatable({
    members = {},
    _order = {},
    _layout = opts.layout,
    frame = opts.frame,
    _prev_win = vim.api.nvim_get_current_win(),
    _closed = false,
    _on_close = {},
    _on_resize = {},
    _on_foreign = {},
    _border = { active = opts.border_active_hl or "GitlabPickerBorderActive", inactive = opts.border_hl or "GitlabPickerBorder" },
    _hidden = false,
    _specs = {},
    _closed_au = {},
    _labels = {},
    _holds = 0,
  }, Group)
  live[self] = true
  self._augroup = vim.api.nvim_create_augroup(("gg.ui.group.%s"):format(tostring(self):match("0x%x+") or vim.uv.hrtime()), { clear = true })
  return self
end

--- Open a member float. Its rect comes from the layout.
---@param spec gg.ui.GroupMemberSpec
---@return gg.ui.Float
function Group:add(spec)
  spec.rect = spec.rect or self._layout()[spec.name]
  spec.hide = self._hidden or nil
  spec.label_hl = spec.border_hl or self._border.inactive
  local f
  local frame = self.frame
  if frame and not frame:here() and vim.api.nvim_win_is_valid(frame.win) then
    -- a float opens in the tab page the user is in: go there for a moment
    spec.enter = false
    vim.api.nvim_win_call(frame.win, function()
      f = float.open(spec)
    end)
  else
    f = float.open(spec)
  end
  if frame then
    vim.w[f.win].gg_frame = frame.name
    if vim.bo[f.buf].buftype == "nofile" then
      frame:map(f.buf)
    end
  end
  self.members[spec.name] = f
  self._labels[spec.name] = { title = spec.title, title_right = spec.title_right, footer = spec.footer, footer_right = spec.footer_right }
  self._specs[spec.name] = { focusable = spec.focusable ~= false, winhl = spec.winhighlight, border = spec.border }
  table.insert(self._order, spec.name)
  self._borders = self._borders or {}
  self._borders[f.win] = {
    active = spec.border_active_hl or self._border.active,
    inactive = spec.border_hl or self._border.inactive,
  }
  vim.api.nvim_set_option_value("winhighlight", winhighlight(self._borders[f.win].inactive, spec.winhighlight), { win = f.win })
  self:_watch(spec.name, f)
  return f
end

--- Close one member without closing the group (e.g. a side panel that does
--- not fit any more). A no-op for an unknown name.
---@param name string
function Group:remove(name)
  local f = self.members[name]
  if not f then
    return
  end
  pcall(vim.api.nvim_del_autocmd, self._closed_au[name])
  self._closed_au[name] = nil
  self.members[name] = nil
  self._specs[name] = nil
  self._labels[name] = nil
  for i, n in ipairs(self._order) do
    if n == name then
      table.remove(self._order, i)
      break
    end
  end
  float.close(f)
end

---@private
function Group:_watch(name, f)
  self._closed_au[name] = vim.api.nvim_create_autocmd("WinClosed", {
    group = self._augroup,
    pattern = tostring(f.win),
    callback = function()
      vim.schedule(function()
        self:close()
      end)
    end,
  })
  if not self._watching then
    self._watching = true
    if not self.frame then
      -- (a frame says itself when its window moves or changes its size)
      vim.api.nvim_create_autocmd("VimResized", {
        group = self._augroup,
        callback = function()
          self:relayout()
        end,
      })
    end
    vim.api.nvim_create_autocmd("BufLeave", {
      group = self._augroup,
      callback = function()
        local win = vim.api.nvim_get_current_win()
        if self:name_of(win) then
          float.leaving(win)
        end
      end,
    })
    vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
      group = self._augroup,
      callback = function()
        local win = vim.api.nvim_get_current_win()
        if self:name_of(win) and float.foreign(win) then
          vim.schedule(function()
            self:_check_foreign(win)
          end)
        end
      end,
    })
    vim.api.nvim_create_autocmd("WinEnter", {
      group = self._augroup,
      callback = function()
        vim.schedule(function()
          -- held: a prompt has the focus for now (see `hold`)
          if self._closed or self._hidden or self._holds > 0 then
            return
          end
          local cur = vim.api.nvim_get_current_win()
          if self:_owns(cur) then
            self._focus = self:name_of(cur) or self._focus
            self.entered = vim.uv.hrtime()
            self:_paint()
          elseif self.frame then
            self:_paint() -- the user is elsewhere: they come back
          else
            -- focus moved outside the group: close, but stay where the user went
            self:close({ restore = false })
          end
        end)
      end,
    })
  end
end

-- a buffer the user brought into member window `win`: hand it on, once
---@private
function Group:_check_foreign(win)
  if self._closed or not self:name_of(win) or not float.foreign(win) then
    return
  end
  local guest = float.guest(win)
  for _, fn in ipairs(self._on_foreign) do
    fn(guest, win)
  end
end

--- Run `fn(guest, win)` when the user opened a buffer of their own in a member
--- (see `gg.ui.components.float`: `settle` shows it elsewhere).
---@param fn fun(guest: gg.ui.Guest, win: integer)
function Group:on_foreign(fn)
  table.insert(self._on_foreign, fn)
end

--- The member name of window `win`, or nil.
---@param win integer
---@return string|nil
function Group:name_of(win)
  for name, f in pairs(self.members) do
    if f.win == win then
      return name
    end
  end
  return nil
end

--- Let window `win` (an overlay such as a field editor) take the focus
--- without the group closing. `false` forgets it again.
---@param win integer
---@param allowed? boolean default true
function Group:allow(win, allowed)
  self._guests = self._guests or {}
  self._guests[win] = allowed ~= false or nil
end

-- is `win` one of this group's own windows (a member or an allowed overlay)?
---@private
function Group:_owns_here(win)
  return self:name_of(win) ~= nil or (self._guests ~= nil and self._guests[win] == true)
end

-- is `win` one of the group's windows, or one of a linked group's?
---@private
function Group:_owns(win)
  if self:_owns_here(win) then
    return true
  end
  for peer in pairs(self._peers or {}) do
    if not peer._closed and peer:_owns_here(win) then
      return true
    end
  end
  return false
end

--- Join `other` to this group (both ways): they make one screen, so the
--- focus may move from one to the other without either closing, and a
--- prompt holds both. `unlink` parts them again.
---@param other gg.ui.FloatGroup
function Group:link(other)
  self._peers = self._peers or {}
  other._peers = other._peers or {}
  self._peers[other] = true
  other._peers[self] = true
end

--- Part this group from `other` (see `link`).
---@param other gg.ui.FloatGroup
function Group:unlink(other)
  if self._peers then
    self._peers[other] = nil
  end
  if other._peers then
    other._peers[self] = nil
  end
end

-- bring the focus back into the group: to `win` when it is still one of the
-- group's windows, else to the first member that takes the focus
---@private
function Group:_refocus(win)
  if self._closed or self._hidden or self:_owns(vim.api.nvim_get_current_win()) then
    return
  end
  if not (win and vim.api.nvim_win_is_valid(win) and self:_owns(win)) then
    win = nil
    for _, name in ipairs(self._order) do
      local f = self.members[name]
      if self._specs[name].focusable and vim.api.nvim_win_is_valid(f.win) then
        win = f.win
        break
      end
    end
  end
  if win then
    vim.api.nvim_set_current_win(win)
    self:_paint()
  end
end

--- Keep the group open while something outside it has the focus for a
--- moment: a prompt (`vim.ui.select`, `vim.ui.input`) that a plugin draws in
--- its own window. Call the returned function when the prompt is over; the
--- focus then returns to the window that had it.
---@return fun() release
function Group:hold()
  local win = vim.api.nvim_get_current_win()
  -- a linked group would close when the prompt takes the focus: hold it too
  local held = { self }
  for peer in pairs(self._peers or {}) do
    table.insert(held, peer)
  end
  for _, g in ipairs(held) do
    g._holds = g._holds + 1
  end
  local released = false
  return function()
    if released then
      return
    end
    released = true
    self:_refocus(win)
    -- the prompt's windows may close only after its callback: stay held
    -- until the window events of this tick are through
    vim.schedule(function()
      for _, g in ipairs(held) do
        g._holds = g._holds - 1
      end
      if self._holds == 0 then
        self:_refocus(win)
      end
    end)
  end
end

--- Hold the open group that has the focus (see `Group:hold`); a no-op when
--- the current window belongs to none.
---@return fun() release
function M.hold()
  local cur = vim.api.nvim_get_current_win()
  for g in pairs(live) do
    if not g._closed and not g._hidden and g:_owns(cur) then
      return g:hold()
    end
  end
  return function() end
end

--- Draw member `name`'s border in `hl` (focused or not) until it is reset
--- with nil, e.g. while its content is being edited.
---@param name string
---@param hl string|nil
function Group:set_border(name, hl)
  self._border_override = self._border_override or {}
  self._border_override[name] = hl
  self:_paint()
end

-- the border group member `name` is drawn in right now
---@private
function Group:_border_of(name)
  local f = self.members[name]
  local b = self._borders[f.win]
  local focused = f.win == vim.api.nvim_get_current_win()
  return (self._border_override and self._border_override[name]) or (focused and b.active or b.inactive)
end

-- rebuild the left + right border labels of `name` for its width and colour
---@private
function Group:_relabel(name)
  local labels, f = self._labels[name], self.members[name]
  -- a member without a right label keeps whatever its owner set on the window
  if not (labels and (labels.title_right or labels.footer_right) and f and vim.api.nvim_win_is_valid(f.win)) then
    return
  end
  local hl = self:_border_of(name)
  local width = vim.api.nvim_win_get_width(f.win)
  local key = ("%s|%d|%s"):format(hl, width, tostring(labels.rev))
  if labels.drawn == key then
    return
  end
  labels.drawn = key
  float.set_text(f.win, {
    title = labels.title,
    title_right = labels.title_right,
    footer = labels.footer,
    footer_right = labels.footer_right,
    label_hl = hl,
  })
end

--- Set border labels of member `name`: any of `title`, `title_right`,
--- `footer`, `footer_right` (the others stay). They are kept across
--- resizes and focus changes.
---@param name string
---@param labels { title?: string|gg.ui.Chunk[], title_right?: string|gg.ui.Chunk[], footer?: string|gg.ui.Chunk[], footer_right?: string|gg.ui.Chunk[] }
function Group:set_labels(name, labels)
  if not self.members[name] then
    return
  end
  local cur = self._labels[name] or {}
  for _, k in ipairs({ "title", "title_right", "footer", "footer_right" }) do
    if labels[k] ~= nil then
      cur[k] = labels[k]
    end
  end
  cur.rev = (cur.rev or 0) + 1
  self._labels[name] = cur
  self:_relabel(name)
end

---@private
function Group:_paint()
  for name, f in pairs(self.members) do
    if vim.api.nvim_win_is_valid(f.win) then
      vim.api.nvim_set_option_value("winhighlight", winhighlight(self:_border_of(name), self._specs[name].winhl), { win = f.win })
      self:_relabel(name)
    end
  end
end

--- Focus the member that had the focus last.
function Group:enter()
  if not self._closed and not self._hidden then
    self:focus(self.members[self._focus] and self._focus or self:_first())
  end
end

-- the first member that takes the focus
---@private
function Group:_first()
  for _, name in ipairs(self._order) do
    if self._specs[name].focusable then
      return name
    end
  end
  return self._order[1]
end

--- Focus a member window.
---@param name string
function Group:focus(name)
  local f = self.members[name]
  if f and vim.api.nvim_win_is_valid(f.win) then
    vim.api.nvim_set_current_win(f.win)
    self:_paint()
  end
end

--- Recompute the layout (after `VimResized`) and notify `on_resize`.
function Group:relayout()
  if self._closed then
    return
  end
  local rects = self._layout()
  for name, f in pairs(self.members) do
    if rects[name] then
      float.update(f.win, rects[name], { hide = self._hidden, focusable = self._specs[name].focusable, border = self._specs[name].border })
      self:_relabel(name)
    end
  end
  for _, fn in ipairs(self._on_resize) do
    fn()
  end
end

--- Run `fn` after every relayout.
---@param fn fun()
function Group:on_resize(fn)
  table.insert(self._on_resize, fn)
end

--- Run `fn` once when the group closes.
---@param fn fun()
function Group:on_close(fn)
  table.insert(self._on_close, fn)
end

---@return boolean
function Group:is_closed()
  return self._closed
end

---@return boolean
function Group:is_hidden()
  return self._hidden
end

--- Hide every member (the windows and buffers stay). Remembers the focused
--- member for `show`.
function Group:hide()
  if self._closed or self._hidden then
    return
  end
  self._hidden = true
  self._focus = self:name_of(vim.api.nvim_get_current_win()) or self._focus
  for _, name in ipairs(self._order) do
    float.set_hidden(self.members[name].win, true)
  end
end

--- Show the members again, re-run the layout (the editor may have been
--- resized meanwhile) and focus the member that had focus (or `focus`).
---@param focus? string
function Group:show(focus)
  if self._closed or not self._hidden then
    return
  end
  self._hidden = false
  for _, name in ipairs(self._order) do
    float.set_hidden(self.members[name].win, false)
  end
  self:relayout()
  focus = focus or self._focus
  self:focus(self.members[focus] and focus or self:_first())
end

--- Close every member, restore the previous window (unless
--- `opts.restore == false`), run `on_close` hooks.
---@param opts? { restore?: boolean }
function Group:close(opts)
  if self._closed then
    return
  end
  self._closed = true
  live[self] = nil
  pcall(vim.api.nvim_del_augroup_by_id, self._augroup)
  for _, name in ipairs(self._order) do
    local f = self.members[name]
    if f then
      float.close(f)
    end
  end
  if not self.frame and not (opts and opts.restore == false) and vim.api.nvim_win_is_valid(self._prev_win) then
    pcall(vim.api.nvim_set_current_win, self._prev_win)
  end
  for _, fn in ipairs(self._on_close) do
    pcall(fn)
  end
end

return M
