--- The rebase editor: a screen of the git stack where the plan of a rebase
--- is made, one row per commit (newest on top) with its action, drawn as
--- the history it makes. Nothing runs until `S` (see
--- `docs/git_rebase_design_spec.md`).
---
--- Opened by `gg.ui.git.rebase` (which reads the commits and refuses what
--- cannot be rebased); messages are written in the commit popup
--- (`gg.ui.git.commit.view.message`) before the rebase starts.
local act = require("gg.ui.git.act")
local confirm = require("gg.ui.components.confirm")
local git = require("gg.git")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.detail.host")
local model = require("gg.ui.git.rebase.model")
local picker = require("gg.ui.components.picker")
local render = require("gg.ui.git.rebase.render")
local source = require("gg.ui.git.source")

local M = {}

M.TAB = "main"

---@class gg.ui.git.RebaseOpts
---@field mode "onto"|"above"|"root"
---@field upstream string|nil `gg.git.rebase.start`'s upstream
---@field onto string|nil where the commits go when not `upstream`
---@field onto_name string|nil the ref they go onto, for the header ("main")
---@field range gg.git.RebaseRange the commits (read by the caller)
---@field dirty boolean local changes: autostash
---@field on_done? fun(res: gg.git.RebaseResult) after the rebase started (the editor is gone)

---@class gg.ui.git.RebaseView
---@field ctx gg.ui.git.Ctx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field data gg.ui.git.RebaseData
---@field opts gg.ui.git.RebaseOpts
local View = {}
View.__index = View
M.View = View

local function fk(k)
  return picker.first_key(k)
end

--- Open the editor on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@param opts gg.ui.git.RebaseOpts
---@return gg.ui.git.RebaseView
function M.open(ctx, opts)
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    root = ctx.root,
    opts = opts,
    data = {
      root = ctx.root,
      mode = opts.mode,
      onto_name = opts.onto_name,
      range = opts.range,
      plan = model.new(opts.range.commits),
      dirty = opts.dirty == true,
      now = os.time(),
    },
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "git_rebase",
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:render()
    end,
  })
  self.screen = self.h.screen
  self.screen.teardown = function()
    if self.request then
      -- the rebase goes on in git; only the screen is gone
      self.request = nil
    end
  end
  self:_maps()
  self:render()
  self:_first()
  return self
end

---@private
function View:_first()
  local doc = self.h.docs[self.h:buf(M.TAB)]
  for lnum = 1, doc and #doc.lines or 0 do
    if doc.rows[lnum] and doc.rows[lnum].kind == "row" then
      self.h:set_cursor(lnum)
      return
    end
  end
end

--- Redraw.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  self.data.now = self.ctx.now and self.ctx.now() or os.time()
  local body, title = render.header(self.data, h:header_width())
  h:set_header(body, title)
  local _, lnum = h:current()
  h:set_content(M.TAB, render.content(self.data, h:content_width()))
  if lnum then
    h:set_cursor(lnum)
  end
  h:set_right(nil, render.footer_right(self.data, fk(h.keys.git_rebase_start)))
  h:set_hints(M.TAB, self:hints())
end

--- The footer's hints.
---@return gg.ui.Hint[]
function View:hints()
  local k = self.h.keys
  local list = {}
  local function add(key, desc)
    table.insert(list, { key = fk(key), desc = desc })
  end
  add(k.git_rebase_pick, "Pick")
  add(k.git_rebase_reword, "Reword")
  add(k.git_rebase_squash, "Squash")
  add(k.git_rebase_fixup, "Fixup")
  add(k.git_rebase_drop, "Drop")
  local down, up = fk(k.git_rebase_down), fk(k.git_rebase_up)
  if down and up then
    table.insert(list, { key = down .. "/" .. up, desc = "Move" })
  end
  add(k.open_item, "Diff")
  return list
end

--- The row index under the cursor (a commit row or its "was:" line).
---@return integer|nil
function View:index()
  local info = self.h:current()
  if info and (info.kind == "row" or info.kind == "was") then
    return info.index
  end
  return nil
end

-- the rows of buffer lines first..last
---@private
function View:_indexes(first, last)
  local doc = self.h.docs[self.h:buf(M.TAB)]
  local lo, hi
  for lnum = first, last do
    local r = doc and doc.rows[lnum]
    if r and r.index then
      lo = lo and math.min(lo, r.index) or r.index
      hi = hi and math.max(hi, r.index) or r.index
    end
  end
  return lo, hi
end

-- the cursor on row `index`
---@private
function View:_cursor_to(index)
  local doc = self.h.docs[self.h:buf(M.TAB)]
  for lnum = 1, doc and #doc.lines or 0 do
    local r = doc.rows[lnum]
    if r and r.kind == "row" and r.index == index then
      return self.h:set_cursor(lnum)
    end
  end
end

---@private
function View:_busy()
  if self.data.busy then
    act.refuse("The rebase is running")
    return true
  end
  return false
end

---@private
function View:_changed(err, index)
  if err then
    return act.refuse(err)
  end
  self.data.err = nil
  self:render()
  if index then
    self:_cursor_to(index)
  end
end

--- Set the action of rows `first..last` (default: the row under the
--- cursor). A reword asks for the message first; a squash asks for the
--- message of the commit it folds into.
---@param action gg.git.RebaseAction
---@param first? integer
---@param last? integer
function View:set(action, first, last)
  if self:_busy() then
    return
  end
  first = first or self:index()
  last = last or first
  if not first then
    return act.refuse("Put the cursor on a commit")
  end
  local plan = self.data.plan
  if action == "reword" then
    if first ~= last then
      return act.refuse("Reword one commit at a time")
    end
    return self:message(first, "reword")
  end
  local err = model.set(plan, first, last, action)
  if err then
    return act.refuse(err)
  end
  self:_changed(nil, first)
  if action == "squash" then
    local target = model.target(plan, last)
    if target and model.needs_message(plan, target) and not plan.rows[target].message then
      self:message(target, nil, function()
        -- cancelled: the squash goes too
        model.undo(plan)
        plan.redos = {}
        self:_changed(nil, first)
      end)
    end
  end
end

--- Write the message of row `j` in the commit popup; `action` is set with
--- it (a reword). `on_cancel` runs when the popup closes without one.
---@param j? integer default: the row under the cursor
---@param action? gg.git.RebaseAction
---@param on_cancel? fun()
function View:message(j, action, on_cancel)
  if self:_busy() then
    return
  end
  j = j or self:index()
  if not j then
    return act.refuse("Put the cursor on a commit")
  end
  local plan = self.data.plan
  local r = plan.rows[j]
  if not action and not model.needs_message(plan, j) then
    return act.refuse(("Only a reword or a commit with squashes has a message ([%s] reword)"):format(fk(self.h.keys.git_rebase_reword) or "r"))
  end
  if r.action == "drop" or r.action == "squash" or r.action == "fixup" then
    if action == "reword" then
      return act.refuse("A " .. r.action .. " has no message of its own")
    end
  end
  local commits = { r.commit }
  local squashes = 0
  for _, i in ipairs(model.folded(plan, j)) do
    if plan.rows[i].action == "squash" then
      squashes = squashes + 1
      table.insert(commits, plan.rows[i].commit)
    end
  end
  local label = squashes > 0 and ("Squash %d %s into %s"):format(squashes, squashes == 1 and "commit" or "commits", r.commit.short_sha)
    or ("Reword " .. r.commit.short_sha)
  require("gg.ui.git.commit.view").message({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }, {
    label = label,
    message = model.draft(plan, j),
    commits = commits,
    branch = self.data.range.branch,
    on_save = function(msg)
      if self.h.closed then
        return
      end
      local err = model.set_message(plan, j, msg, action)
      self:_changed(err, j)
    end,
    on_cancel = on_cancel,
  })
end

--- Move rows `first..last` (default: the row under the cursor) by
--- `delta` (positive: down, older).
---@param delta integer
---@param first? integer
---@param last? integer
function View:move(delta, first, last)
  if self:_busy() then
    return
  end
  first = first or self:index()
  last = last or first
  if not first then
    return act.refuse("Put the cursor on a commit")
  end
  local to, err = model.move(self.data.plan, first, last, delta)
  if err then
    return act.refuse(err)
  end
  self:_changed(nil, to)
end

--- `u` / `<C-r>`: undo or redo a change of the plan.
---@param redo boolean
function View:undo(redo)
  if self:_busy() then
    return
  end
  local ok = (redo and model.redo or model.undo)(self.data.plan)
  if not ok then
    return act.refuse(redo and "Nothing to redo" or "Nothing to undo")
  end
  self:_changed(nil, self:index())
end

--- `X`: back to the original plan (asks when it has changes).
function View:reset()
  if self:_busy() then
    return
  end
  if not model.changed(self.data.plan) then
    return act.refuse("The plan has no changes")
  end
  confirm.ask("Reset the plan? Every commit back to pick, in the original order", function()
    model.reset(self.data.plan)
    self:_changed(nil, 1)
  end)
end

--- `q`: back; asks first when the plan has changes.
function View:close()
  if self.data.busy then
    return act.refuse("The rebase is running")
  end
  if not model.changed(self.data.plan) then
    return self.ctx.stack:pop()
  end
  confirm.ask("Discard the plan?", function()
    if not self.h.closed then
      self.ctx.stack:pop()
    end
  end)
end

--- `S`: start the rebase (asks first when it rewrites pushed commits).
function View:start()
  if self:_busy() then
    return
  end
  local plan = self.data.plan
  local err, j = model.validate(plan)
  if err then
    if j then
      self:_cursor_to(j)
    end
    return act.refuse(err)
  end
  local range = self.data.range
  local n = model.rewrites_pushed(plan, range.pushed, self.data.mode == "onto")
  local function go()
    self:_run()
  end
  if n > 0 then
    return confirm.ask(("%d of these commits %s on %s. Rewriting them needs a force push. Start?"):format(
      n,
      n == 1 and "is" or "are",
      range.upstream_branch or "the upstream"
    ), go)
  end
  go()
end

---@private
function View:_run()
  local d, opts = self.data, self.opts
  local steps = model.steps(d.plan)
  d.busy, d.err = true, nil
  self:render()
  local summary = model.summary(d.plan)
  local count = #d.plan.rows
  local label = render.target_label(d)
  local t = git.rebase.start(self.root, {
    steps = steps,
    upstream = opts.upstream,
    onto = opts.onto,
    root = opts.mode == "root" or nil,
    autostash = d.dirty,
  })
  self.request = t
  local stack = self.ctx.stack
  t:on_done(function(res, rerr)
    if self.request ~= t then
      return
    end
    self.request = nil
    if rerr then
      d.busy = false
      d.err = act.failure("Rebase", rerr)
      act.refuse(d.err)
      return self:render()
    end
    stack:changed(act.CHANGED)
    if not self.h.closed then
      stack:pop()
    end
    if res.stopped then
      act.notice(M.stop_notice(res, fk(self.h.keys.git_commit)))
    else
      act.notice(M.done_notice(d, label, count, summary))
    end
    if opts.on_done then
      opts.on_done(res)
    end
  end)
end

--- The notice after a rebase finished.
---@param d gg.ui.git.RebaseData
---@param label string
---@param count integer
---@param summary gg.ui.git.RebaseSummary
---@return string
function M.done_notice(d, label, count, summary)
  local what
  if d.mode == "above" then
    what = "Rewrote the history above " .. (d.range.onto and d.range.onto.short_sha or "the base")
  elseif d.mode == "root" then
    what = "Rewrote the history of " .. label
  else
    what = "Rebased " .. label
  end
  local extra = summary.changes > 0 and (" (" .. model.summary_text(summary) .. ")") or (" (%d %s)"):format(count, count == 1 and "commit" or "commits")
  local msg = what .. extra
  local pushed = false
  for _ in pairs(d.range.pushed) do
    pushed = true
  end
  if pushed then
    msg = msg .. " · push with [P] (force)"
  end
  return msg
end

--- The notice after a rebase stopped.
---@param res gg.git.RebaseResult
---@param continue_key string|nil
---@return string
function M.stop_notice(res, continue_key)
  local st = res.state
  local cur = st and st.done[#st.done]
  local at = cur and cur.sha and (cur.sha:sub(1, 7) .. (cur.subject and (" " .. cur.subject) or "")) or "a commit"
  local k = continue_key and ("[" .. continue_key .. "] continue") or "continue"
  if res.conflict then
    return ("Conflict in %s: resolve it, then %s in the status"):format(at, k)
  end
  return ("The rebase stopped at %s: %s · %s in the status"):format(at, res.message or "stopped", k)
end

---@private
function View:_maps()
  local h, k = self.h, self.h.keys
  local function m(key, fn, desc)
    h:map_all(key, fn, desc)
  end
  local function v(key, fn, desc)
    for _, lhs in ipairs(picker.lhs_list(key)) do
      vim.keymap.set("x", lhs, function()
        local a, b = vim.fn.line("v"), vim.fn.line(".")
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
        local first, last = self:_indexes(math.min(a, b), math.max(a, b))
        if first then
          fn(first, last)
        end
      end, { buffer = h:buf(M.TAB), nowait = true, silent = true, desc = desc })
    end
  end
  for action, name in pairs({ pick = "git_rebase_pick", reword = "git_rebase_reword", squash = "git_rebase_squash", fixup = "git_rebase_fixup", drop = "git_rebase_drop" }) do
    local desc = action:sub(1, 1):upper() .. action:sub(2)
    m(k[name], function()
      local i = self:index()
      if i and action == "drop" and self.data.plan.rows[i].action == "drop" then
        return self:set("pick")
      end
      self:set(action)
    end, desc)
    if action ~= "reword" then
      v(k[name], function(first, last)
        self:set(action, first, last)
      end, desc .. " the selection")
    end
  end
  for delta, name in pairs({ [1] = "git_rebase_down", [-1] = "git_rebase_up" }) do
    m(k[name], function()
      self:move(delta * math.max(1, vim.v.count))
    end, delta > 0 and "Move down" or "Move up")
    v(k[name], function(first, last)
      self:move(delta * math.max(1, vim.v.count), first, last)
    end, delta > 0 and "Move the selection down" or "Move the selection up")
  end
  m(k.git_rebase_message, function()
    self:message()
  end, "Edit the message")
  m(k.git_rebase_plan_undo, function()
    self:undo(false)
  end, "Undo")
  m(k.git_rebase_plan_redo, function()
    self:undo(true)
  end, "Redo")
  m(k.git_rebase_reset, function()
    self:reset()
  end, "Reset the plan")
  m(k.git_rebase_start, function()
    self:start()
  end, "Start the rebase")
  m(k.open_item, function()
    local i = self:index()
    if not i then
      return
    end
    local c = self.data.plan.rows[i].commit
    source.open({ stack = self.ctx.stack, cfg = self.ctx.cfg }, { root = self.root, kind = "commit", rev = c.sha, commit = c })
  end, "Diff of the commit")
  m(k.close, function()
    self:close()
  end, "Back")
end

return M
