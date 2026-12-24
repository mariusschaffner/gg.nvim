--- A stack of screens: the picker at the bottom, detail views pushed on top.
---
--- Only the top screen is visible. `push` hides the current top (its
--- windows stay, with their buffers and state) and suspends it; `pop`
--- closes the top and resumes the one below, so the picker comes back with
--- its selection, filter and tab untouched. A screen's scope
--- (`gg.ui.runtime.scope`) is suspended, resumed and closed with it.
---
--- The screens live in a frame, an ordinary window
--- (`gg.ui.components.frame`), opened with the first of them. The user can
--- leave it, put it beside other windows or `:edit` over it: a file opened in
--- a screen takes the frame's place and `<C-o>` brings the screens back.
--- Closing a screen's window (`:close`) closes the whole stack. Without a
--- frame (place "float") the screens cover the editor and close when the
--- focus leaves them.
---
--- The keys that leave the UI (`q` on the last screen, `Q`) go through
--- `back` and `quit`, which ask first (the `confirm_close` option); `close`
--- and `pop` never ask: they are for code that has decided already.
---
--- The screens share what they know through the stack's `store`
--- (`gg.ui.runtime.store`): a change made in one reaches the others.
local config = require("gg.ui.config")
local confirm = require("gg.ui.components.confirm")
local float = require("gg.ui.components.float")
local frame = require("gg.ui.components.frame")
local layout = require("gg.ui.components.layout")
local store = require("gg.ui.runtime.store")

local M = {}

---@class gg.ui.Screen
---@field group gg.ui.FloatGroup the screen's windows
---@field suspend? fun(self: gg.ui.Screen) covered by another screen: pause timers
---@field resume? fun(self: gg.ui.Screen) on top again
---@field teardown? fun(self: gg.ui.Screen) closed: cancel requests, stop timers
---@field reload? fun(self: gg.ui.Screen) load again what it shows
---@field scope? gg.ui.Scope its requests, timers and redraws

---@class gg.ui.Stack
---@field screens gg.ui.Screen[] bottom first
---@field store gg.ui.Store what the screens know, shared
---@field frame gg.ui.Frame|nil the window the screens live in (from the first screen on)
---@field private _opts { name?: string, place?: gg.ui.Place|"float" }
---@field private _popping gg.ui.Screen|nil
---@field private _closing boolean
---@field private _asking boolean a quit confirmation is open
---@field private _on_close fun()[]
local Stack = {}
Stack.__index = Stack

-- a hook of the screen, then the same of its scope
local function call(screen, method, ...)
  local fn = screen[method]
  if fn then
    local ok, err = pcall(fn, screen, ...)
    if not ok then
      vim.notify(("gg.ui: %s: %s"):format(method, tostring(err)), vim.log.levels.ERROR)
    end
  end
  local scope = screen.scope
  if scope then
    if method == "suspend" then
      scope:suspend()
    elseif method == "resume" then
      scope:resume()
    elseif method == "teardown" then
      scope:close()
    end
  end
end

--- An empty stack. With a `place` its screens live in a frame there, called
--- `name`; without one they cover the editor.
---@param opts? { name?: string, place?: gg.ui.Place|"float" }
---@return gg.ui.Stack
function M.new(opts)
  return setmetatable({ screens = {}, store = store.new(), _opts = opts or {}, _closing = false, _asking = false, _on_close = {} }, Stack)
end

--- The frame that is open under this stack's name (another stack's), or nil.
---@return gg.ui.Frame|nil
function Stack:find_frame()
  local o = self._opts
  return o.name and o.place and o.place ~= "float" and frame.find(o.name) or nil
end

--- Open the frame, if the stack has one: the first screen is about to open
--- (`push` does this).
---@return gg.ui.Frame|nil
function Stack:open_frame()
  local o = self._opts
  if self.frame or not o.place or o.place == "float" then
    return self.frame
  end
  -- (two may want one name: a second diff of the same commit)
  local name, n = o.name or "gg://", 1
  while frame.find(name) do
    n = n + 1
    name = ("%s (%d)"):format(o.name or "gg://", n)
  end
  self.frame = frame.new({ name = name, place = o.place })
  local function top(fn)
    return function()
      local screen = self:top()
      if screen and not self._closing then
        fn(screen)
      end
    end
  end
  self.frame.on = {
    enter = top(function(s)
      s.group:enter()
    end),
    resize = top(function(s)
      s.group:relayout()
    end),
    hidden = top(function(s)
      s.group:hide()
      call(s, "suspend")
    end),
    shown = top(function(s)
      s.group:show()
      call(s, "resume")
    end),
    rest = top(function(s)
      call(s, "suspend")
    end),
    wake = top(function(s)
      call(s, "resume")
    end),
    closed = function()
      self:close()
    end,
  }
  return self.frame
end

--- The part of the editor the screens take.
---@return gg.ui.Area
function Stack:area()
  if self.frame then
    return self.frame:area()
  end
  local e = layout.editor()
  return { row = 0, col = 0, columns = e.columns, lines = e.lines }
end

--- Run `fn` in the window the screens are in: a file it opens there takes
--- their place, what it splits is beside them. Without a frame the screens
--- close first.
---@param fn fun()
function Stack:leave(fn)
  if not self.frame then
    self:close()
    return vim.schedule(fn)
  end
  self.frame:leave(fn)
end

--- The top screen, or nil.
---@return gg.ui.Screen|nil
function Stack:top()
  return self.screens[#self.screens]
end

--- The number of screens.
---@return integer
function Stack:depth()
  return #self.screens
end

--- Add the first screen (it is already open), or put `open(stack)`'s screen
--- on top: the current top is hidden and suspended first, so the new
--- windows can take the focus.
---@param open fun(stack: gg.ui.Stack): gg.ui.Screen
---@return gg.ui.Screen|nil
function Stack:push(open)
  if self._closing then
    return nil
  end
  local below = self:top()
  if not below then
    self:open_frame()
  elseif self.frame then
    self.frame:go() -- the user may be elsewhere, or have a file in its place
  end
  if below then
    below.group:hide()
    call(below, "suspend")
  end
  local ok, screen = pcall(open, self)
  if not ok or not screen then
    if below then
      below.group:show()
      call(below, "resume")
    end
    if not ok then
      vim.notify("gg.ui: " .. tostring(screen), vim.log.levels.ERROR)
    end
    if not below then
      self:close()
    end
    return nil
  end
  self:adopt(screen)
  return screen
end

--- Track `screen` (already open) as the new top. `push` does this; the
--- first screen (the picker) is adopted directly.
---@param screen gg.ui.Screen
function Stack:adopt(screen)
  table.insert(self.screens, screen)
  if screen.group.on_foreign then
    -- `:edit` in a screen: out of the floats, into the window under them
    screen.group:on_foreign(function(guest, win)
      if self.frame and float.restore(win) then
        return self.frame:leave(function()
          float.settle(guest)
        end)
      end
      self:close()
      float.settle(guest)
    end)
  end
  screen.group:on_close(function()
    if self._popping == screen then
      return
    end
    -- closed from outside (`:close`, focus left): everything goes
    self:close()
  end)
end

--- Close the top screen and show the one below; closing the last one closes
--- the stack.
function Stack:pop()
  if self._closing then
    return
  end
  if #self.screens <= 1 then
    return self:close()
  end
  local top = table.remove(self.screens)
  self._popping = top
  top.group:close({ restore = false })
  self._popping = nil
  call(top, "teardown")
  local below = self:top()
  below.group:show()
  call(below, "resume")
end

--- `q`: back to the screen below; on the last screen, `quit`.
function Stack:back()
  if self._closing then
    return
  end
  if #self.screens <= 1 then
    return self:quit()
  end
  self:pop()
end

--- `Q` (or `q` on the last screen): close every screen, after asking
--- "Close gg?" when the `confirm_close` option is on.
function Stack:quit()
  if self._closing or self._asking then
    return
  end
  if not config.get().confirm_close then
    return self:close()
  end
  self._asking = true
  confirm.ask("Close gg?", function()
    self._asking = false
    self:close()
  end, function()
    self._asking = false
  end)
end

--- Something of `kind` ("issue", "milestone", "merge_request", "pipeline",
--- "git") changed beyond what an item itself shows: the other screens load
--- again (`Store:changed`). `source` made the change and is not told
--- (default: the screen on top).
---@param kind string
---@param source? gg.ui.Scope
function Stack:changed(kind, source)
  local top = self:top()
  self.store:changed(kind, source or (top and top.scope))
end

--- `<C-o>`: back to the screen below; on the last one, back to what the
--- window showed before (`<C-i>` returns).
function Stack:jump_back()
  if #self.screens > 1 then
    return self:pop()
  end
  if self.frame then
    self.frame:leave(function()
      vim.cmd("normal! \15")
    end)
  end
end

--- Close every screen, top first, and give the frame's window back; without
--- a frame, focus returns to the window that was current before the first
--- screen opened.
function Stack:close()
  if self._closing then
    return
  end
  self._closing = true
  while #self.screens > 0 do
    local s = table.remove(self.screens)
    self._popping = s
    s.group:close({ restore = #self.screens == 0 })
    call(s, "teardown")
  end
  self._popping = nil
  if self.frame then
    self.frame:close()
  end
  for _, fn in ipairs(self._on_close) do
    pcall(fn)
  end
end

--- Run `fn` once when the stack closes.
---@param fn fun()
function Stack:on_close(fn)
  table.insert(self._on_close, fn)
end

---@return boolean
function Stack:is_closed()
  return self._closing
end

return M
