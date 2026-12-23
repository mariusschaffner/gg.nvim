--- The lifetime of a view: everything it starts belongs to its scope, and
--- closing the scope ends all of it.
---
---   * `run(name, task, done)`: a request. A newer one of the same name
---     replaces it (and cancels it); `done` never runs for a replaced,
---     cancelled or closed one, so a view needs no "still open?" checks.
---   * `every(name, ms, fn)` / `after(name, ms, fn)`: timers. They pause while
---     the scope is suspended (another screen covers the view).
---   * `invalidate()`: the data changed, draw once, soon: many calls in one
---     tick are one redraw, and a covered view draws when it is shown again.
---     `redraw()` draws now: for what the user just did, so the next key
---     finds the screen it expects.
---
--- Scopes nest (`child`, `adopt`): suspending, resuming or closing one does
--- the same to those inside it. The screen stack (`gg.ui.runtime.stack`)
--- drives the scope of every screen.
local M = {}

---@class gg.ui.Scope
---@field closed boolean
---@field suspended boolean
---@field private _draw fun()|nil
---@field private _dirty boolean
---@field private _queued boolean
---@field private _tasks table<string, gg.Task>
---@field private _timers table<string, { ms: integer, fn: fun(), once: boolean, timer: uv.uv_timer_t|nil }>
---@field private _waiting { name: string, fn: fun() }[]
---@field private _on_resume fun()[]
---@field private _cleanup fun()[]
---@field private _children gg.ui.Scope[]
local Scope = {}
Scope.__index = Scope

--- A new scope; `draw` redraws the view (see `invalidate`).
---@param draw? fun()
---@return gg.ui.Scope
function M.new(draw)
  return setmetatable({
    closed = false,
    suspended = false,
    _draw = draw,
    _dirty = false,
    _queued = false,
    _tasks = {},
    _timers = {},
    _waiting = {},
    _on_resume = {},
    _cleanup = {},
    _children = {},
  }, Scope)
end

-- Requests ----------------------------------------------------------------------

--- Run `task` as `name`: a newer one replaces it. `done(result, err)` runs
--- only while this one is current and the scope is open.
---@param name string
---@param task gg.Task
---@param done? fun(result: any, err: gg.Error|nil)
---@return gg.Task
function Scope:run(name, task, done)
  self:cancel(name)
  if self.closed then
    task:cancel()
    return task
  end
  self._tasks[name] = task
  task:on_done(function(result, err)
    if self.closed or self._tasks[name] ~= task then
      return
    end
    self._tasks[name] = nil
    if done then
      done(result, err)
    end
  end)
  return task
end

--- Is the request `name` still running?
---@param name string
---@return boolean
function Scope:busy(name)
  return self._tasks[name] ~= nil
end

--- Cancel the request `name`, or every one.
---@param name? string
function Scope:cancel(name)
  if name then
    local t = self._tasks[name]
    self._tasks[name] = nil
    if t then
      t:cancel()
    end
    return
  end
  local tasks = self._tasks
  self._tasks = {}
  for _, t in pairs(tasks) do
    t:cancel()
  end
end

-- Timers ------------------------------------------------------------------------

---@private
function Scope:_start(name)
  local e = self._timers[name]
  local t = assert(vim.uv.new_timer())
  e.timer = t
  t:start(e.ms, e.once and 0 or e.ms, vim.schedule_wrap(function()
    if self.closed or self.suspended or e.timer ~= t then
      return
    end
    if e.once then
      self:stop(name)
    end
    e.fn()
  end))
end

local function halt(e)
  local t = e.timer
  e.timer = nil
  if t and not t:is_closing() then
    t:stop()
    t:close()
  end
end

--- Run `fn` every `ms` milliseconds as timer `name`, until `stop`. A no-op
--- when that timer is on already, or `ms` is 0.
---@param name string
---@param ms integer
---@param fn fun()
function Scope:every(name, ms, fn)
  if self.closed or self._timers[name] or ms <= 0 then
    return
  end
  self._timers[name] = { ms = ms, fn = fn, once = false }
  if not self.suspended then
    self:_start(name)
  end
end

--- Run `fn` once, `ms` milliseconds from now; asked again under the same
--- name, the wait starts over. While suspended the wait is put off: it
--- starts over when the scope is resumed.
---@param name string
---@param ms integer
---@param fn fun()
function Scope:after(name, ms, fn)
  if self.closed then
    return
  end
  self:stop(name)
  self._timers[name] = { ms = ms, fn = fn, once = true }
  if not self.suspended then
    self:_start(name)
  end
end

--- Is the timer `name` on (also while it is paused)?
---@param name string
---@return boolean
function Scope:ticking(name)
  return self._timers[name] ~= nil
end

--- Stop the timer `name`, or every one.
---@param name? string
function Scope:stop(name)
  for n, e in pairs(self._timers) do
    if name == nil or n == name then
      self._timers[n] = nil
      halt(e)
    end
  end
end

-- Drawing -----------------------------------------------------------------------

--- Draw once in the next tick (when shown again, while suspended).
function Scope:invalidate()
  if self.closed then
    return
  end
  self._dirty = true
  if self.suspended or self._queued then
    return
  end
  self._queued = true
  vim.schedule(function()
    self._queued = false
    if not self.suspended then
      self:flush()
    end
  end)
end

--- Draw now if a redraw is due.
function Scope:flush()
  if self._dirty then
    self:redraw()
  end
end

--- Draw now.
function Scope:redraw()
  self._dirty = false
  if not self.closed and self._draw then
    self._draw()
  end
end

-- Lifetime ----------------------------------------------------------------------

--- Run `fn` now, or once when the scope is resumed; while it waits, a newer
--- one of the same name replaces it.
---@param name string
---@param fn fun()
function Scope:when_shown(name, fn)
  if self.closed then
    return
  end
  if not self.suspended then
    return fn()
  end
  for _, w in ipairs(self._waiting) do
    if w.name == name then
      w.fn = fn
      return
    end
  end
  table.insert(self._waiting, { name = name, fn = fn })
end

--- `fn` as a callback that does nothing once the scope has closed: for work
--- that is not a task (a file read, a prompt).
---@param fn fun(...)
---@return fun(...)
function Scope:guard(fn)
  return function(...)
    if not self.closed then
      return fn(...)
    end
  end
end

--- Run `fn` every time the scope is resumed.
---@param fn fun()
function Scope:on_resume(fn)
  table.insert(self._on_resume, fn)
end

--- Run `fn` when the scope closes (at once when it has).
---@param fn fun()
function Scope:defer(fn)
  if self.closed then
    return fn()
  end
  table.insert(self._cleanup, fn)
end

--- A scope inside this one.
---@param draw? fun()
---@return gg.ui.Scope
function Scope:child(draw)
  return self:adopt(M.new(draw))
end

--- Put `other` inside this scope: it is suspended, resumed and closed with it.
---@param other gg.ui.Scope
---@return gg.ui.Scope other
function Scope:adopt(other)
  table.insert(self._children, other)
  if self.closed then
    other:close()
  elseif self.suspended then
    other:suspend()
  end
  return other
end

--- The view is covered: timers pause, redraws wait. Requests go on.
function Scope:suspend()
  if self.closed or self.suspended then
    return
  end
  self.suspended = true
  for _, e in pairs(self._timers) do
    halt(e)
  end
  for _, c in ipairs(self._children) do
    c:suspend()
  end
end

--- The view is shown again: timers go on, a redraw that waited is drawn.
function Scope:resume()
  if self.closed or not self.suspended then
    return
  end
  self.suspended = false
  for name in pairs(self._timers) do
    self:_start(name)
  end
  for _, c in ipairs(self._children) do
    c:resume()
  end
  for _, fn in ipairs(self._on_resume) do
    fn()
  end
  local waiting = self._waiting
  self._waiting = {}
  for _, w in ipairs(waiting) do
    w.fn()
  end
  self:flush()
end

--- The end: requests are cancelled, timers stopped, nothing draws any more.
function Scope:close()
  if self.closed then
    return
  end
  self.closed = true
  self:cancel()
  self:stop()
  for _, c in ipairs(self._children) do
    c:close()
  end
  self._children, self._waiting = {}, {}
  local cleanup = self._cleanup
  self._cleanup = {}
  for _, fn in ipairs(cleanup) do
    pcall(fn)
  end
end

return M
