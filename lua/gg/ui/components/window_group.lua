--- A screen in an ordinary window: one named buffer, shown like any other.
---
--- It answers to what the stack and the view host ask of a screen's windows
--- (`gg.ui.components.float_group`), but the user owns the windows: the
--- buffer may be split, moved to a tab or left with `:edit` and come back to
--- with `<C-o>`. So the group belongs to the buffer, not to a window:
---
---   * leaving the window does not close it; while no window shows the
---     buffer the screen is suspended (`on_hidden`, `on_shown`);
---   * `:bdelete` ends it;
---   * `close` (`q`) gives the window back: one opened for the buffer
---     closes, any other shows the buffer it had before.
local M = {}

--- How the buffer is brought up: in the current window, or in a new split
--- or tab. Or the modifiers of a command (`:h nvim_parse_cmd()`, `mods`):
--- `:botright vertical` and the like.
M.PLACES = { "current", "split", "vsplit", "tab" }

---@alias gg.ui.Place "current"|"split"|"vsplit"|"tab"|table

local COMMANDS = { split = "split", vsplit = "vsplit", tab = "tab split" }

---@class gg.ui.WindowGroup
---@field buf integer
---@field members { content: gg.ui.Float } `win`: the window showing the buffer (-1: none)
---@field persistent true it stays when the screens above it are closed
---@field private _own table<integer, true> windows opened for the buffer
---@field private _back table<integer, integer> window -> the buffer it showed before
---@field private _win_opts table<string, any>
---@field private _closed boolean
---@field private _on_close fun()[]
---@field private _on_resize fun()[]
---@field private _on_shown fun()[]
---@field private _on_hidden fun()[]
local Group = {}
Group.__index = Group

local function valid(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win)
end

--- A new, empty buffer called `name`, brought up at `place`.
---@param opts { name: string, place: gg.ui.Place, filetype: string, win_opts?: table<string, any> }
---@return gg.ui.WindowGroup
function M.new(opts)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, opts.name)
  local bo = vim.bo[buf]
  -- left with `:edit`, it is still there for `<C-o>`
  bo.buftype, bo.bufhidden, bo.swapfile, bo.modifiable = "nofile", "hide", false, false
  local self = setmetatable({
    buf = buf,
    persistent = true,
    _own = {},
    _back = {},
    _win_opts = opts.win_opts or {},
    _closed = false,
    _on_close = {},
    _on_resize = {},
    _on_shown = {},
    _on_hidden = {},
  }, Group)
  local content = setmetatable({ buf = buf }, {
    __index = function(_, k)
      return k == "win" and self:win() or nil
    end,
  })
  self.members = { content = content }
  self:_watch()
  self:open(opts.place)
  bo.filetype = opts.filetype
  return self
end

--- The window that shows the buffer: the current one if it does, else the
--- first; -1 while there is none.
---@return integer
function Group:win()
  local cur = vim.api.nvim_get_current_win()
  if self._closed or vim.api.nvim_win_get_buf(cur) == self.buf then
    return self._closed and -1 or cur
  end
  return vim.fn.win_findbuf(self.buf)[1] or -1
end

--- Bring the buffer up at `place` and go there; in this tab page it may be
--- up already: then just go there.
---@param place gg.ui.Place
function Group:open(place)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == self.buf then
      return vim.api.nvim_set_current_win(win)
    end
  end
  local before = vim.api.nvim_get_current_buf()
  if place ~= "current" then
    vim.cmd(type(place) == "table" and { cmd = "split", mods = place } or COMMANDS[place])
    self._own[vim.api.nvim_get_current_win()] = true
  end
  local win = vim.api.nvim_get_current_win()
  self._back[win] = before
  vim.api.nvim_win_set_buf(win, self.buf)
end

-- the options of every window that shows the buffer; local to the two, so
-- the next buffer in the window has its own again
---@private
function Group:_style()
  for _, win in ipairs(vim.fn.win_findbuf(self.buf)) do
    for name, value in pairs(self._win_opts) do
      vim.api.nvim_set_option_value(name, value, { win = win, scope = "local" })
    end
  end
end

--- Set a window option wherever the buffer is shown, now and later.
---@param name string
---@param value any
function Group:set_option(name, value)
  self._win_opts[name] = value
  self:_style()
end

---@private
function Group:_watch()
  self._augroup = vim.api.nvim_create_augroup("gg.ui.window." .. self.buf, { clear = true })
  local function au(event, opts)
    opts.group = self._augroup
    vim.api.nvim_create_autocmd(event, opts)
  end
  au("BufWinEnter", {
    buffer = self.buf,
    callback = function()
      self:_style()
      for _, fn in ipairs(self._on_shown) do
        fn()
      end
    end,
  })
  au("BufHidden", {
    buffer = self.buf,
    callback = function()
      for _, fn in ipairs(self._on_hidden) do
        fn()
      end
    end,
  })
  au({ "BufUnload", "BufWipeout" }, {
    buffer = self.buf,
    callback = function()
      vim.schedule(function()
        self:close()
      end)
    end,
  })
  au("WinResized", {
    callback = function()
      for _, win in ipairs(vim.v.event.windows or {}) do
        if valid(win) and vim.api.nvim_win_get_buf(win) == self.buf then
          return self:relayout()
        end
      end
    end,
  })
end

--- The name of the member shown in window `win`, or nil.
---@param win integer
---@return string|nil
function Group:name_of(win)
  return valid(win) and vim.api.nvim_win_get_buf(win) == self.buf and "content" or nil
end

--- Go to the window.
function Group:focus()
  local win = self:win()
  if valid(win) then
    vim.api.nvim_set_current_win(win)
  end
end

--- The width of the window changed: `on_resize`.
function Group:relayout()
  for _, fn in ipairs(self._on_resize) do
    fn()
  end
end

--- Run `fn` when the window's size changed.
---@param fn fun()
function Group:on_resize(fn)
  table.insert(self._on_resize, fn)
end

--- Run `fn` when a window shows the buffer (again).
---@param fn fun()
function Group:on_shown(fn)
  table.insert(self._on_shown, fn)
end

--- Run `fn` when the last window left the buffer.
---@param fn fun()
function Group:on_hidden(fn)
  table.insert(self._on_hidden, fn)
end

--- Run `fn` once when the screen ends.
---@param fn fun()
function Group:on_close(fn)
  table.insert(self._on_close, fn)
end

--- A screen of floats goes over the window: it stays as it is.
function Group:hide()
  self._covered = true
end

--- The screens above are gone: back to the window.
function Group:show()
  self._covered = false
  self:focus()
  self:relayout()
end

---@return boolean
function Group:is_closed()
  return self._closed
end

---@return boolean
function Group:is_hidden()
  return self._covered == true or not valid(self:win())
end

--- A window has no border to colour, and closes for no prompt: nothing to do.
function Group:set_border() end

--- See `set_border`.
function Group:allow() end

--- See `set_border`.
---@return fun() release
function Group:hold()
  return function() end
end

-- the window shows what it did before; true when it could
local function restore(win, buf)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    buf = vim.api.nvim_create_buf(true, false)
  end
  return pcall(vim.api.nvim_win_set_buf, win, buf)
end

--- End the screen: its windows are given back, the buffer is gone.
function Group:close()
  if self._closed then
    return
  end
  local wins = vim.api.nvim_buf_is_valid(self.buf) and vim.fn.win_findbuf(self.buf) or {}
  self._closed = true
  pcall(vim.api.nvim_del_augroup_by_id, self._augroup)
  for _, win in ipairs(wins) do
    -- the last window cannot be closed: it gets its buffer back instead
    if not (self._own[win] and pcall(vim.api.nvim_win_close, win, true)) then
      restore(win, self._back[win])
    end
  end
  if vim.api.nvim_buf_is_valid(self.buf) then
    pcall(vim.api.nvim_buf_delete, self.buf, { force = true })
  end
  for _, fn in ipairs(self._on_close) do
    pcall(fn)
  end
end

return M
