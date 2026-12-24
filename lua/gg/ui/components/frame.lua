--- The ordinary window a stack of screens lives in: it holds one empty, named
--- buffer, and the screens' boxes are drawn over it. They move, resize and
--- go away with it, so to the user gg is a window like any other: it has its
--- place among the splits and tabs, `:edit` puts a file in its place and
--- `<C-o>` brings it back.
---
---   * Entering the window goes on into its boxes (`on.enter`); `<C-w>` keys
---     pressed in a box count from the window (`wincmd`).
---   * No window shows the buffer: the boxes are hidden (`on.hidden`) until
---     one does again (`on.shown`). In another tab page they only rest
---     (`on.rest`, `on.wake`).
---   * The boxes cannot be in two windows: a second one that shows the buffer
---     (`:split`), or the buffer of a box (`:vsplit` in a box), gets the
---     buffer the window had before.
---   * Closing the window, or `:bdelete`, is the end (`on.closed`). `close`
---     gives the window back: one opened for the buffer closes, any other
---     shows the buffer it had before.
---
--- Boxes are floats, and a float cannot leave its tab page: neither can the
--- frame.
local float = require("gg.ui.components.float")

local M = {}

--- Where a frame opens: in a tab page of its own, in the current window or in
--- a new split. Or the modifiers of a command (`:h nvim_parse_cmd()`, `mods`):
--- `:botright vertical` and the like.
---@alias gg.ui.Place "tab"|"current"|"split"|"vsplit"|table

local COMMANDS = { split = "split", vsplit = "vsplit", tab = "tab split" }

local WIN_OPTS = {
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  statuscolumn = "",
  colorcolumn = "",
  cursorline = false,
  cursorcolumn = false,
  list = false,
  spell = false,
  winbar = "",
  fillchars = "eob: ",
}

-- the `<C-w>` keys that mean the window, not the box
local WINCMDS = vim.split("h j k l w W t b p v s S n c q o H J K L = + - < > _ | x r R T <Up> <Down> <Left> <Right>", " ")

---@class gg.ui.FrameEvents
---@field enter fun() the window got the focus: go on into the boxes
---@field resize fun() it moved, or its size changed
---@field hidden fun() no window shows it any more
---@field shown fun() a window shows it again
---@field rest fun() its tab page was left
---@field wake fun() and entered again
---@field closed fun() the window was closed

---@class gg.ui.Frame
---@field name string the buffer's name
---@field buf integer
---@field tab integer
---@field win integer the window (it may show another buffer for now, see `visible`)
---@field on gg.ui.FrameEvents
---@field root string|nil the repository its screens are about
---@field owner any what lives in it, for who finds it open (`find`)
---@field closed boolean
---@field private _own boolean the window was opened for it
---@field private _back integer the buffer the window showed before
---@field private _passing boolean the window is only stepped on (see `pass`)
---@field private _shown boolean
---@field private _area gg.ui.Area|nil the area the boxes were laid out for
local Frame = {}
Frame.__index = Frame

-- the frames that are open, by name
---@type table<string, gg.ui.Frame>
local open = {}

--- The open frame called `name`.
---@param name string
---@return gg.ui.Frame|nil
function M.find(name)
  return open[name]
end

--- The frame window `win` belongs to: its window, or one of the boxes.
---@param win? integer default: the current window
---@return gg.ui.Frame|nil
function M.of(win)
  return open[vim.w[win or 0].gg_frame or ""]
end

--- Where the modifiers of a command put its window; nil without any.
---@param mods table|nil `smods` of a user command
---@return gg.ui.Place|nil
function M.place_of(mods)
  mods = mods or {}
  local placed = mods.vertical or mods.horizontal or (mods.tab or -1) >= 0 or (mods.split or "") ~= ""
  return placed and { vertical = mods.vertical, horizontal = mods.horizontal, tab = mods.tab, split = mods.split } or nil
end

local function valid(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win)
end

local function is_float(win)
  return vim.api.nvim_win_get_config(win).relative ~= ""
end

--- Open a frame at `place`; its window has the focus.
---@param opts { name: string, place: gg.ui.Place }
---@return gg.ui.Frame
function M.new(opts)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, opts.name)
  local bo = vim.bo[buf]
  bo.buftype, bo.bufhidden, bo.swapfile, bo.modifiable = "nofile", "hide", false, false
  local nop = function() end
  local self = setmetatable({
    name = opts.name,
    buf = buf,
    on = { enter = nop, resize = nop, hidden = nop, shown = nop, rest = nop, wake = nop, closed = nop },
    closed = false,
    _own = false,
    _passing = false,
    _shown = true,
  }, Frame)
  -- opened from a box: the split is made beside its window
  local from = M.of()
  if from and from:visible() then
    from:pass(function()
      vim.api.nvim_set_current_win(from.win)
    end)
  end
  self._back = vim.api.nvim_get_current_buf()
  if from and self._back == from.buf then
    self._back = from._back
  end
  if opts.place ~= "current" then
    local place = opts.place
    vim.cmd(type(place) == "table" and { cmd = "split", mods = place } or COMMANDS[place])
    self._own = true
  end
  self.win, self.tab = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_tabpage()
  open[opts.name] = self
  vim.api.nvim_win_set_buf(self.win, buf)
  self:_style()
  bo.filetype = "gg_ui"
  self:_watch()
  return self
end

---@private
function Frame:_style()
  vim.w[self.win].gg_frame = self.name
  for name, value in pairs(WIN_OPTS) do
    vim.api.nvim_set_option_value(name, value, { win = self.win, scope = "local" })
  end
end

--- Does its window show it?
---@return boolean
function Frame:visible()
  return not self.closed and valid(self.win) and vim.api.nvim_win_get_buf(self.win) == self.buf
end

--- Is it in the tab page the user is in?
---@return boolean
function Frame:here()
  return vim.api.nvim_get_current_tabpage() == self.tab
end

--- The part of the editor its window takes: where the boxes go.
---@return gg.ui.Area
function Frame:area()
  if valid(self.win) then
    local at = vim.api.nvim_win_get_position(self.win)
    self._area = { row = at[1], col = at[2], columns = vim.api.nvim_win_get_width(self.win), lines = vim.api.nvim_win_get_height(self.win) }
  end
  return self._area
end

--- Run `fn` with the window as a stepping stone: entering it does not go on
--- into the boxes.
---@param fn fun()
function Frame:pass(fn)
  local was = self._passing
  self._passing = true
  local ok, err = pcall(fn)
  self._passing = was
  if not ok then
    vim.notify(tostring(err):gsub("^.-(E%d+:)", "%1"), vim.log.levels.ERROR)
  end
end

--- Go to the window, and into its boxes; brought back when another buffer
--- took its place.
function Frame:go()
  if self.closed or not valid(self.win) then
    return
  end
  self:pass(function()
    vim.api.nvim_set_current_win(self.win)
    if not self:visible() then
      vim.api.nvim_win_set_buf(self.win, self.buf)
    end
  end)
  self:_check() -- (at once: the next key is for the boxes)
  if vim.api.nvim_get_current_win() == self.win then
    self.on.enter()
  end
end

--- Run `fn` in its window: what it opens there replaces the frame, what it
--- splits is beside it. Without either the boxes have the focus again.
---@param fn fun()
function Frame:leave(fn)
  self:pass(function()
    vim.api.nvim_set_current_win(self.win)
    fn()
  end)
  if self:visible() and vim.api.nvim_get_current_win() == self.win then
    self.on.enter()
  end
end

-- the ordinary window `dir` places after ours in the tab page, or nil
---@private
function Frame:_next(dir)
  local wins, at = {}, 1
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(self.tab)) do
    if not is_float(w) then
      table.insert(wins, w)
      at = w == self.win and #wins or at
    end
  end
  local to = wins[(at - 1 + dir) % #wins + 1]
  return to ~= self.win and to or nil
end

--- `<C-w>{key}` pressed in a box, as if it were pressed in the window.
---@param key string
---@param count integer
function Frame:wincmd(key, count)
  if key == "T" then
    return vim.notify("gg.ui: gg stays in its tab page", vim.log.levels.INFO)
  end
  self:leave(function()
    if key == "o" then
      -- (`:only` would close the boxes too)
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if w ~= self.win and valid(w) and not is_float(w) then
          pcall(vim.api.nvim_win_close, w, false)
        end
      end
      return
    end
    if key == "w" or key == "W" then
      -- (Neovim's own would go through the boxes)
      local to = self:_next(key == "w" and 1 or -1)
      return to and vim.api.nvim_set_current_win(to)
    end
    local n = count > 0 and tostring(count) or ""
    vim.cmd(n .. "wincmd " .. (key:sub(1, 1) == "<" and vim.keycode(key) or key))
  end)
end

--- Map the `<C-w>` keys in the buffer of a box.
---@param buf integer
function Frame:map(buf)
  for _, key in ipairs(WINCMDS) do
    local lhs = { "<C-w>" .. (key == "|" and "<Bar>" or key == "<" and "<lt>" or key) }
    if key:match("^[hjklwpvscqnobt]$") then
      table.insert(lhs, "<C-w><C-" .. key .. ">")
    end
    for _, l in ipairs(lhs) do
      vim.keymap.set("n", l, function()
        self:wincmd(key, vim.v.count)
      end, { buffer = buf, silent = true, nowait = true })
    end
  end
end

-- the buffer the window had before (or a new one)
---@private
function Frame:_before()
  if not vim.api.nvim_buf_is_valid(self._back) then
    self._back = vim.api.nvim_create_buf(true, false)
  end
  return self._back
end

-- a window that is not ours shows the frame's buffer, or the one of a box
---@private
function Frame:_is_copy(win)
  if win == self.win or not valid(win) or is_float(win) then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  if buf == self.buf then
    return true
  end
  if vim.bo[buf].buftype ~= "nofile" then
    return false -- a file shown in a box (edit mode, a conflict) is the user's
  end
  for _, w in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.w[w].gg_frame == self.name and float.owns(w, buf) then
      return true
    end
  end
  return false
end

---@private
function Frame:_check()
  if self.closed then
    return
  end
  local cur = vim.api.nvim_get_current_win()
  if self:_is_copy(cur) then
    local was_away = not self:visible()
    vim.w[cur].gg_frame = nil
    if was_away and vim.api.nvim_win_get_buf(cur) == self.buf and self:here() then
      -- its own window shows something else: this one is it now
      self.win, self._own = cur, false
      self:_style()
    else
      vim.api.nvim_win_set_buf(cur, self:_before())
      if was_away then
        self:go()
      end
    end
  end
  local visible = self:visible()
  if visible ~= self._shown then
    self._shown = visible
    if visible then
      self:_style()
      self.on.shown()
    else
      self.on.hidden()
    end
  end
  self:_moved()
end

-- lay the boxes out again when the window is not where it was
---@private
function Frame:_moved()
  if not self:visible() then
    return
  end
  local was = self._area
  local now = self:area()
  if was and not vim.deep_equal(was, now) then
    self.on.resize()
  end
end

---@private
function Frame:_watch()
  self._augroup = vim.api.nvim_create_augroup("gg.ui.frame." .. self.buf, { clear = true })
  local function au(event, opts)
    opts.group = self._augroup
    vim.api.nvim_create_autocmd(event, opts)
  end
  local function check()
    vim.schedule(function()
      self:_check()
    end)
  end
  au({ "BufWinEnter", "BufHidden" }, { buffer = self.buf, callback = check })
  au({ "WinNew", "WinClosed", "WinResized", "VimResized" }, { callback = check })
  au({ "BufUnload", "BufWipeout" }, {
    buffer = self.buf,
    callback = function()
      vim.schedule(function()
        self:_end()
      end)
    end,
  })
  au("WinClosed", {
    callback = function(ev)
      if tonumber(ev.match) == self.win then
        vim.schedule(function()
          self:_end()
        end)
      end
    end,
  })
  au("WinEnter", {
    callback = function()
      if self._passing or vim.api.nvim_get_current_win() ~= self.win then
        return
      end
      local from = vim.fn.win_getid(vim.fn.winnr("#"))
      local out = valid(from) and vim.w[from].gg_frame == self.name and is_float(from)
      vim.schedule(function()
        if self.closed or self._passing or vim.api.nvim_get_current_win() ~= self.win or not self:visible() then
          return
        end
        -- from a box whose keys are the file's (edit mode): on to the next
        -- window, if there is one
        if out and valid(from) then
          local to = self:_next(1)
          if to then
            return vim.api.nvim_set_current_win(to)
          end
        end
        self.on.enter()
      end)
    end,
  })
  au("TabLeave", {
    callback = function()
      if self:here() and self._shown then
        self.on.rest()
      end
    end,
  })
  au("TabEnter", {
    callback = function()
      vim.schedule(function()
        if not self.closed and self:here() then
          self:_check()
          if self._shown then
            self.on.wake()
          end
        end
      end)
    end,
  })
end

-- its window is gone, or its buffer
---@private
function Frame:_end()
  if not self.closed then
    self.on.closed()
    self:close()
  end
end

--- Give the window back; the buffer is gone.
function Frame:close()
  if self.closed then
    return
  end
  local visible = self:visible()
  self.closed = true
  open[self.name] = nil
  pcall(vim.api.nvim_del_augroup_by_id, self._augroup)
  if visible then
    vim.w[self.win].gg_frame = nil
    -- the last window cannot be closed: it gets its buffer back instead
    if not (self._own and pcall(vim.api.nvim_win_close, self.win, true)) then
      pcall(vim.api.nvim_win_set_buf, self.win, self:_before())
    end
  end
  if vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
end

return M
