--- A stack of screens: the picker at the bottom, detail views pushed on top.
---
--- Only the top screen is visible. `push` hides the current top (its
--- windows stay, with their buffers and state) and suspends it; `pop`
--- closes the top and resumes the one below, so the picker comes back with
--- its selection, filter and tab untouched. A screen's scope
--- (`gg.ui.runtime.scope`) is suspended, resumed and closed with it.
---
--- Closing a screen any other way (`:close`, focus leaving it) closes the
--- whole stack and returns to the window where it started. A first screen
--- in an ordinary window (`gg.ui.components.window_group`) is not part of
--- that: only the screens over it close.
---
--- The keys that leave the UI (`q` on the last screen, `Q`) go through
--- `back` and `quit`, which ask first (the `confirm_close` option); `close`
--- and `pop` never ask: they are for code that has decided already. Nor is
--- there a question while the first screen is in an ordinary window: `q`
--- gives back one window, `Q` closes what is over it.
---
--- A file opened in a screen (`:edit`, `gf`, `<C-o>`) closes the screens the
--- same way and is shown in the window under them.
---
--- The screens share what they know through the stack's `store`
--- (`gg.ui.runtime.store`): a change made in one reaches the others.
local config = require("gg.ui.config")
local confirm = require("gg.ui.components.confirm")
local float = require("gg.ui.components.float")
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
---@field private _popping gg.ui.Screen|nil
---@field private _closing boolean
---@field private _asking boolean a quit confirmation is open
---@field private _on_close fun()[]
local Stack = {}
Stack.__index = Stack

--- An empty stack.
---@return gg.ui.Stack
function M.new()
  return setmetatable({ screens = {}, store = store.new(), _closing = false, _asking = false, _on_close = {} }, Stack)
end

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
    screen.group:on_foreign(function(guest)
      self:close()
      float.settle(guest)
    end)
  end
  screen.group:on_close(function()
    if self._popping == screen then
      return
    end
    -- closed from outside (`:close`, focus left): everything goes; the
    -- focus stays where the user went
    self:close({ all = screen == self.screens[1], focus = false })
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
--- "Close gg?" (not with the `confirm_close` option off, nor when the
--- first screen is in an ordinary window).
function Stack:quit()
  if self._closing or self._asking then
    return
  end
  local first = self.screens[1]
  if not config.get().confirm_close or (first and first.group.persistent) then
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

--- Close every screen, top first; focus returns to the window that was
--- current before the first screen opened. A first screen in an ordinary
--- window stays and gets the focus (`all`: it closes too; `focus = false`:
--- the focus stays where it is).
---@param opts? { all?: boolean, focus?: boolean }
function Stack:close(opts)
  if self._closing then
    return
  end
  opts = opts or {}
  local keep = (not opts.all and #self.screens > 1 and self.screens[1].group.persistent) and 1 or 0
  self._closing = true
  while #self.screens > keep do
    local s = table.remove(self.screens)
    self._popping = s
    s.group:close({ restore = #self.screens == 0 })
    call(s, "teardown")
  end
  self._popping = nil
  if keep > 0 then
    self._closing = false
    if opts.focus ~= false then
      self.screens[1].group:show()
    end
    return call(self.screens[1], "resume")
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
