--- The pipeline detail view: the stage/job graph in the header, the log of
--- the selected job below it.
---
--- Two key modes on the log window: in graph mode `h` / `l` pick the
--- stage, `j` / `k` the job and `<CR>` moves into the log; in log mode the
--- usual motions and `/` work and `<Esc>` goes back to the graph. `F`
--- follows the log of a running job. Read-only.
---
--- Live while visible: the pipeline is polled while it is active
--- (`pipeline_detail_poll_ms`), its clocks tick every second, and the log
--- of a running job is tailed (`job_log_poll_ms`) with byte ranges, so
--- only new output is fetched; the buffer is rewritten from the first
--- changed line on.
local actions = require("gg.ui.runtime.actions")
local confirm = require("gg.ui.components.confirm")
local date = require("gg.ui.lib.date")
local doc = require("gg.ui.lib.doc")
local edit = require("gg.ui.runtime.edit")
local gg = require("gg.gitlab")
local graph = require("gg.ui.detail.pipeline.graph")
local header = require("gg.ui.detail.header")
local highlights = require("gg.ui.highlights")
local hint = require("gg.ui.lib.hint")
local host = require("gg.ui.runtime.host")
local keys_of = require("gg.ui.runtime.keys")
local layout = require("gg.ui.components.layout")
local log_model = require("gg.ui.detail.pipeline.log_model")
local status = require("gg.ui.detail.pipeline.status")

local M = {}

M.TICK_MS = 1000
M.GRACE_S = 10 -- keep polling this long after an action (the pipeline may start again)

-- the elapsed clock in the colour of the status
local CLOCK_HL = {
  running = "GitlabPipelineRunning",
  success = "GitlabPipelineSuccess",
  failed = "GitlabPipelineFailed",
}

---@class gg.ui.PipelineLog
---@field job gg.Job
---@field model gg.ui.LogModel
---@field offset integer bytes fetched
---@field done boolean the job finished and its log is complete
---@field error string|nil
---@field loading boolean

---@class gg.ui.PipelineDetail
---@field ctx gg.ui.DetailCtx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field project string
---@field id integer
---@field pipeline gg.Pipeline
---@field status "loading"|"ready"|"error"
---@field sel { stage: integer, job: integer }|nil
---@field mode "graph"|"log"
---@field following boolean
---@field log gg.ui.PipelineLog|nil
local View = {}
View.__index = View

-- in the graph: act on the selected job
local function job(key, desc, action, hint, can)
  return {
    key = key,
    desc = desc,
    mode = "graph",
    hint = function(v)
      if v.status ~= "ready" or not v:_can()[can] or (action == "play" and v:_job().playable == false) then
        return nil
      end
      return hint
    end,
    run = function(v)
      v:job_action(action)
    end,
  }
end

local function pipeline(key, desc, action, hint, can)
  return {
    key = key,
    desc = desc,
    hint = function(v)
      return v.status == "ready" and v:_can()[can] and hint or nil
    end,
    run = function(v)
      v:pipeline_action(action)
    end,
  }
end

-- The keys of the header. An action with a `mode` is on only while the
-- keyboard is in the graph, or in the log.
---@class gg.ui.PipelineAction : gg.ui.Action
---@field mode? "graph"|"log"

---@type gg.ui.PipelineAction[]
M.ACTIONS = {
  {
    key = { "graph_left", "graph_right" },
    desc = "Previous / next stage",
    mode = "graph",
    hint = "Stage",
    run = function(v, i)
      v:move_stage(i == 1 and -1 or 1)
    end,
  },
  {
    key = { "graph_down", "graph_up" },
    desc = "Next / previous job",
    mode = "graph",
    hint = "Job",
    run = function(v, i)
      v:move_job(i == 1 and 1 or -1)
    end,
  },
  {
    key = "log_focus",
    desc = "Into the log",
    mode = "graph",
    hint = "Log",
    run = function(v)
      v:_set_mode("log")
    end,
  },
  job("retry_job", "Retry the job", "retry", "Retry", "retry_job"),
  job("play_job", "Play the job", "play", "Play", "play_job"),
  job("cancel_job", "Cancel the job", "cancel", "Cancel", "cancel_job"),
  {
    key = "graph_back",
    desc = "Back to the graph",
    mode = "log",
    hint = "Graph",
    run = function(v)
      v:_set_mode("graph")
    end,
  },
  pipeline("retry_pipeline", "Retry the failed jobs", "retry", "Retry failed", "retry_pipeline"),
  pipeline("cancel_pipeline", "Cancel the pipeline", "cancel", "Cancel pipeline", "cancel_pipeline"),
}

--- The keys of the log, in both modes.
---@type gg.ui.Action[]
M.LOG_ACTIONS = {
  {
    key = "log_follow",
    desc = "Follow the log",
    hint = "Follow",
    run = function(v)
      v:follow()
    end,
  },
  { lhs = "/", desc = "Search", hint = "Search" },
}

--- Open the pipeline detail view (called through `gg.ui.detail.pipeline`).
---@param ctx gg.ui.DetailCtx
---@param item gg.Pipeline|{ id: integer, project?: string }
---@return gg.ui.PipelineDetail
function M.open(ctx, item)
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    project = item.project or ctx.project,
    id = item.id,
    pipeline = vim.deepcopy(item),
    status = "loading",
    mode = "graph",
    following = true,
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "pipeline",
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
    -- a change made in a screen above: resuming loads anyway
    on_change = function() end,
  })
  self.screen = self.h.screen
  -- visible again: it may have moved on
  self.h.scope:on_resume(function()
    self:load()
  end)
  self.buf = self.h:buf("main")
  local win = self.h.content_float.win
  for o, v in pairs({ number = true, foldmethod = "manual", foldenable = true, foldtext = "", fillchars = "fold: ,eob: " }) do
    vim.api.nvim_set_option_value(o, v, { win = win })
  end
  self.h:actions(M.LOG_ACTIONS, self)
  self:_set_mode("graph")
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = self.h.augroup,
    buffer = self.buf,
    callback = function()
      self:_on_cursor()
    end,
  })
  -- opened before: shown at once, and loaded again behind it
  local known = ctx.stack.store:recall("pipeline", ctx.host, self, "graph")
  if known then
    self:_update(known)
  end
  self:load()
  return self
end

-- Keys -------------------------------------------------------------------------

-- the actions of the mode the keyboard is in, and those of both
---@private
function View:_mode_actions()
  return vim.tbl_filter(function(a)
    return a.mode == nil or a.mode == self.mode
  end, M.ACTIONS)
end

-- Actions ------------------------------------------------------------------------

-- what the selected job and the pipeline allow
---@private
function View:_can()
  local job = self:_job()
  local js = job and (job.status or ""):lower() or ""
  local ps = (self.pipeline.status or ""):lower()
  return {
    retry_job = job ~= nil and (job.retryable == true or js == "failed" or js == "canceled"),
    play_job = job ~= nil and js == "manual",
    cancel_job = job ~= nil and (job.cancelable == true or status.is_active(js) and js ~= "manual"),
    retry_pipeline = ps == "failed" or ps == "canceled",
    cancel_pipeline = status.is_active(ps),
  }
end

-- run an action, then refresh at once and keep polling for a while
---@private
function View:_act(what, busy, success, task)
  edit.run({
    what = what,
    busy = busy,
    success = success,
    task = task,
    alive = function()
      return not self.h.closed
    end,
    changed = function()
      self.ctx.stack:changed("pipeline", self.h.scope)
    end,
    apply = function()
      self.grace_until = os.time() + M.GRACE_S
      self:load()
    end,
  })
end

--- `r` / `p` / `X` (graph mode): retry, play or cancel the selected job.
---@param action "retry"|"play"|"cancel"
function View:job_action(action)
  local job = self:_job()
  if not job then
    return
  end
  local can = self:_can()
  local args = { host = self.ctx.host, project = self.project, id = job.id }
  if action == "retry" then
    if not can.retry_job then
      return edit.refuse(("Job %s cannot be retried"):format(job.name))
    end
    self:_act("job", "Retrying " .. job.name .. "…", "Job " .. job.name .. " retried", function()
      return gg.jobs.retry(args)
    end)
  elseif action == "play" then
    if not can.play_job then
      return edit.refuse(("Job %s is not a manual job"):format(job.name))
    end
    if job.playable == false then
      return edit.refuse(("Job %s is blocked"):format(job.name))
    end
    self:_act("job", "Starting " .. job.name .. "…", "Job " .. job.name .. " started", function()
      return gg.jobs.play(args)
    end)
  else
    if not can.cancel_job then
      return edit.refuse(("Job %s cannot be canceled"):format(job.name))
    end
    confirm.ask(("Cancel job %s?"):format(job.name), function()
      self:_act("job", "Canceling " .. job.name .. "…", "Job " .. job.name .. " canceled", function()
        return gg.jobs.cancel(args)
      end)
    end)
  end
end

--- `gR` / `gX`: retry the failed jobs or cancel the pipeline.
---@param action "retry"|"cancel"
function View:pipeline_action(action)
  local can = self:_can()
  local args = { host = self.ctx.host, project = self.project, id = self.id }
  local ref = "#" .. tostring(self.id)
  if action == "retry" then
    if not can.retry_pipeline then
      return edit.refuse(("Pipeline %s has no failed jobs to retry"):format(ref))
    end
    self:_act("pipeline", "Retrying the failed jobs…", "Pipeline " .. ref .. " retried", function()
      return gg.pipelines.retry(args)
    end)
  else
    if not can.cancel_pipeline then
      return edit.refuse(("Pipeline %s is not running"):format(ref))
    end
    confirm.ask(("Cancel pipeline %s?"):format(ref), function()
      self:_act("pipeline", "Canceling the pipeline…", "Pipeline " .. ref .. " canceled", function()
        return gg.pipelines.cancel(args)
      end)
    end)
  end
end

-- the keyboard goes to the graph or the log: the keys of the other are off
---@private
function View:_set_mode(mode)
  for _, lhs in ipairs(self._mapped or {}) do
    pcall(vim.keymap.del, "n", lhs, { buffer = self.buf })
  end
  self.mode = mode
  local list = self:_mode_actions()
  self.mode_keys = self.mode_keys or self.h:add_keys({ list = list, view = self })
  self.mode_keys.list = list
  self._mapped = keys_of.bind(self.h:key_context(), self.buf, list, self)
  self:render_header()
  self:_log_chrome()
end

-- Loading ----------------------------------------------------------------------

---@private
function View:_args(extra)
  return vim.tbl_extend("force", { host = self.ctx.host, project = self.project }, extra or {})
end

--- (Re)load the pipeline graph; the selection stays on the same job.
function View:load()
  if self.h.scope:busy("graph") then
    return
  end
  self.h.scope:run("graph", gg.pipelines.graph(self:_args({ id = self.id })), function(p, err)
    if err then
      if self.status ~= "ready" then
        self.status, self.err = "error", err.message or tostring(err)
      end
      return self:render()
    end
    -- the tables below show this version
    local store = self.ctx.stack.store
    store:remember("pipeline", self.ctx.host, p, "graph", p)
    store:put("pipeline", self.ctx.host, p, "full", self.h.scope)
    self:_update(p)
  end)
  self:render()
end

-- the job at the selection
---@private
function View:_job()
  local sel = self.sel
  local st = sel and self.pipeline.stages and self.pipeline.stages[sel.stage]
  return st and st.jobs and st.jobs[sel.job] or nil
end

-- a fresh pipeline arrived: keep the selection on the same job (by stage
-- and job name: a retried job has a new id)
---@private
function View:_update(p)
  local old = self:_job()
  local old_stage = self.sel and self.pipeline.stages and self.pipeline.stages[self.sel.stage]
  self.pipeline, self.status, self.err = p, "ready", nil
  local found
  if old and old_stage then
    for si, st in ipairs(p.stages or {}) do
      for ji, j in ipairs(st.jobs or {}) do
        if st.name == old_stage.name and j.name == old.name then
          found = { stage = si, job = ji }
        end
      end
    end
  end
  if found then
    self.sel = found
  else
    local si, ji = status.default_job(p.stages)
    self.sel = si and { stage = si, job = ji } or nil
  end
  local job = self:_job()
  if not job then
    self.log = nil
  elseif not self.log or self.log.job.id ~= job.id then
    self:_select_log(job)
  else
    local was_active = status.is_active(self.log.job.status)
    self.log.job = job
    if was_active and not status.is_active(job.status) then
      self:fetch_trace(true) -- the last of the log
    end
  end
  self:render()
  self:_sync_timers()
end

-- start over with the log of `job`
---@private
function View:_select_log(job)
  self.h.scope:cancel("trace")
  self.log = { job = job, model = log_model.new(), offset = 0, done = false, loading = false }
  self.shown = nil
  self.positioned = false
  self.following = status.is_active(job.status)
  self:fetch_trace()
end

-- statuses whose job has run (and so has a log), even without started_at
local RAN = { running = true, success = true, failed = true, canceled = true, canceling = true }

local function started(job)
  return job.started_at ~= nil or RAN[(job.status or ""):lower()] == true
end

--- Fetch the selected job's log (the new part of it); `final` after the
--- job has finished.
---@param final? boolean
function View:fetch_trace(final)
  local log = self.log
  if not log or log.done then
    return
  end
  if not started(log.job) then
    self:render_log()
    return
  end
  if self.h.scope:busy("trace") then
    self.pending_final = self.pending_final or final
    return
  end
  local offset = log.offset
  local chunks = {}
  log.loading = offset == 0
  local trace = gg.jobs.trace(self:_args({
    id = log.job.id,
    offset = offset > 0 and offset or nil,
    on_chunk = function(data)
      if offset == 0 then
        log.model:feed(data)
      else
        table.insert(chunks, data)
      end
    end,
  }))
  self.h.scope:run("trace", trace, function(res, err)
    log.loading = false
    if err then
      log.error = err.message or tostring(err)
    else
      log.error = nil
      if offset > 0 and res.range_ignored then
        -- the server sent the whole log: start over with it
        log.model = log_model.new()
        self.shown = nil
        log.offset = 0
      end
      for _, c in ipairs(chunks) do
        log.model:feed(c)
      end
      log.offset = log.offset + (res.bytes or 0)
      if not status.is_active(log.job.status) then
        log.model:finish()
        log.done = true
      end
    end
    self:render_log()
    if self.pending_final then
      self.pending_final = false
      self:fetch_trace(true)
    end
  end)
  if offset == 0 then
    self:render_log()
  end
end

-- Timers -----------------------------------------------------------------------

---@private
function View:_sync_timers()
  local cfg, scope = self.ctx.cfg, self.h.scope
  local grace = self.grace_until and os.time() < self.grace_until
  if status.is_active(self.pipeline.status) or grace then
    scope:every("poll", cfg.pipeline_detail_poll_ms or 0, function()
      self:load()
    end)
    scope:every("tick", M.TICK_MS, function()
      self:render_header()
    end)
  else
    scope:stop("poll")
    scope:stop("tick")
  end
  local selected = self:_job()
  if selected and status.is_active(selected.status) and started(selected) then
    scope:every("trace", cfg.job_log_poll_ms or 0, function()
      self:fetch_trace()
    end)
  else
    scope:stop("trace")
  end
end

-- Selection --------------------------------------------------------------------

--- Previous (-1) or next (1) stage with jobs; the job index is kept
--- (clamped).
---@param dir integer
function View:move_stage(dir)
  local stages = self.pipeline.stages or {}
  if not self.sel then
    return
  end
  local i = self.sel.stage + dir
  while stages[i] do
    if stages[i].jobs and #stages[i].jobs > 0 then
      self:_select({ stage = i, job = math.min(self.sel.job, #stages[i].jobs) })
      return
    end
    i = i + dir
  end
end

--- Next (1) or previous (-1) job of the stage.
---@param dir integer
function View:move_job(dir)
  local st = self.sel and self.pipeline.stages[self.sel.stage]
  if not st then
    return
  end
  local j = self.sel.job + dir
  if j >= 1 and j <= #st.jobs then
    self:_select({ stage = self.sel.stage, job = j })
  end
end

---@private
function View:_select(sel)
  self.sel = sel
  local job = self:_job()
  if job and (not self.log or self.log.job.id ~= job.id) then
    self:_select_log(job)
  end
  self:render()
  self:_sync_timers()
end

--- `F`: follow the log (jump to its end).
function View:follow()
  self.following = true
  self:_to_end()
  self:_log_chrome()
end

---@private
function View:_to_end()
  local win = self.h.content_float.win
  if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == self.buf then
    self._moving = true
    pcall(vim.api.nvim_win_set_cursor, win, { vim.api.nvim_buf_line_count(self.buf), 0 })
    self._moving = false
  end
end

---@private
function View:_on_cursor()
  if self._moving or not self.following then
    return
  end
  local win = self.h.content_float.win
  if vim.api.nvim_win_get_cursor(win)[1] < vim.api.nvim_buf_line_count(self.buf) then
    self.following = false
    self:_log_chrome()
  end
end

-- Rendering --------------------------------------------------------------------

--- Redraw the header and the log.
function View:render()
  if self.h.closed then
    return
  end
  self:render_header()
  self:render_log()
end

---@private
function View:_now()
  return self.ctx.now and self.ctx.now() or os.time()
end

--- Redraw the header (title, graph, hints).
function View:render_header()
  local h = self.h
  if h.closed then
    return
  end
  local p = self.pipeline
  local now = self:_now()
  local width = h:header_width()
  local extra
  if self.status == "loading" then
    extra = doc.new()
    extra:text(" Loading pipeline…", "GitlabDetailMuted")
  elseif self.status == "error" then
    extra = doc.new()
    extra:text(" " .. (self.err or "Failed to load the pipeline"), "GitlabDetailError")
  else
    local g, start = graph.render({
      stages = p.stages,
      width = width - 2,
      selected = self.sel,
      focus = self.mode == "graph",
      now = now,
      start = self.graph_start,
      -- the header also holds two padding lines, the title and a blank line
      max_rows = layout.header_max(h:area()) - 4,
    })
    self.graph_start = start
    extra = g
  end
  local done, total = 0, 0
  for _, st in ipairs(p.stages or {}) do
    for _, j in ipairs(st.jobs or {}) do
      total = total + 1
      if not status.is_active(j.status) and j.status ~= "manual" then
        done = done + 1
      end
    end
  end
  local right = {}
  local secs = status.elapsed(p, now)
  if secs then
    table.insert(right, { date.clock(secs), CLOCK_HL[(p.status or ""):lower()] or "GitlabDetailValue" })
    table.insert(right, { status.is_active(p.status) and " elapsed" or " total", "GitlabDetailMuted" })
  end
  if total > 0 then
    table.insert(right, { (" · %d/%d jobs"):format(done, total), "GitlabDetailMuted" })
  end
  local title = (p.merge_request and p.merge_request.title) or p.commit_title or ("Pipeline #" .. tostring(p.id))
  local body = header.build({
    width = width,
    pill = status.pill(p.status),
    title = title,
    ref = "#" .. tostring(p.id),
    title_right = right,
    extra = extra,
  })
  local meta = {}
  if p.ref then
    table.insert(meta, { "⎇ " .. p.ref, "GitlabBranchSource" })
  end
  if p.short_sha or p.sha then
    table.insert(meta, { (#meta > 0 and " · " or "") .. (p.short_sha or p.sha:sub(1, 8)), "GitlabDetailMeta" })
  end
  if p.merge_request then
    table.insert(meta, { " · !" .. p.merge_request.iid, "GitlabDetailMeta" })
  end
  if p.user then
    table.insert(meta, { " · " .. p.user.username, "GitlabDetailMeta" })
  end
  local at = p.started_at or p.created_at
  if at then
    local age = date.age(at, now)
    table.insert(meta, { " · started " .. (age == "now" and "just now" or (age .. " ago")), "GitlabDetailMeta" })
  end
  local hints = actions.hints(self:_mode_actions(), self, h.keys)
  h:set_header(body, header.border_title(width, header.crumb("pipelines"), "#" .. tostring(p.id), meta), hint.chunks(hints))
end

-- the content window's title and footer
---@private
function View:_log_chrome()
  local h = self.h
  if h.closed then
    return
  end
  local job = self.log and self.log.job
  local title = { { " ", nil } }
  if job then
    local b = status.job_badge(job, self:_now())
    table.insert(title, { b.icon .. " ", b.icon_hl })
    table.insert(title, { job.name .. " ", "GitlabDetailTitle" })
    if self.following and status.is_active(job.status) then
      table.insert(title, { " ● following ", "GitlabBadgeFollow" })
    end
  else
    title = " Log "
  end
  h:set_title(title)
  h:sync_hints(true)
end

local function message(s, hl)
  local d = doc.new()
  d:text(" " .. s, hl or "GitlabDetailMuted")
  return d
end

--- Redraw the log: only the lines from the first change on.
function View:render_log()
  local h = self.h
  if h.closed then
    return
  end
  self:_log_chrome()
  local log = self.log
  local msg
  if self.status == "loading" and not log then
    msg = message("Loading…")
  elseif not log then
    msg = message("No job selected.")
  elseif log.error and log.model:empty() then
    msg = message("Failed to load the job log: " .. log.error, "GitlabDetailError")
  elseif not started(log.job) then
    msg = message("This job hasn't started yet.")
  elseif log.loading and log.model:empty() then
    msg = message("Loading log…")
  elseif log.model:empty() and log.done then
    msg = message("(empty log)")
  end
  if msg then
    h:write(self.buf, msg)
    self.shown = nil
    return
  end
  local d, folds = log.model:render()
  local old = self.shown or {}
  local first = log_model.first_diff(old, d.lines)
  if self.shown == nil then
    h:write(self.buf, d)
    first = 1
  elseif first then
    local buf = self.buf
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, first - 1, -1, false, vim.list_slice(d.lines, first))
    vim.bo[buf].modifiable = false
    vim.api.nvim_buf_clear_namespace(buf, h.ns, first - 1, -1)
    for _, l in ipairs(d.line_hls) do
      if l.row >= first - 1 then
        pcall(vim.api.nvim_buf_set_extmark, buf, h.ns, l.row, 0, { line_hl_group = l.hl, priority = 10 })
      end
    end
    for _, m in ipairs(d.marks) do
      if m.row >= first - 1 then
        pcall(vim.api.nvim_buf_set_extmark, buf, h.ns, m.row, m.col, { end_col = m.end_col, hl_group = m.hl, strict = false })
      end
    end
    h.docs[buf] = d
  end
  self.shown = d.lines
  if first then
    self:_folds(folds)
  end
  -- the running job's tail
  local win = h.content_float.win
  if status.is_active(log.job.status) then
    pcall(vim.api.nvim_buf_set_extmark, self.buf, h.ns, #d.lines - 1, 0, { virt_text = { { "▌", "GitlabLogTail" } }, virt_text_pos = "eol" })
  end
  if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == self.buf then
    if self.following then
      self:_to_end()
    elseif not self.positioned then
      self.positioned = true
      self._moving = true
      local target = log.job.status == "failed" and log.model.first_error or #d.lines
      pcall(vim.api.nvim_win_set_cursor, win, { target, 0 })
      pcall(vim.api.nvim_win_call, win, function()
        vim.cmd("normal! zz")
      end)
      self._moving = false
    end
  end
end

-- (re)create the section folds, all open except those the user closed
---@private
function View:_folds(folds)
  local key = vim.inspect(folds)
  if key == self.fold_key then
    return
  end
  self.fold_key = key
  local win = self.h.content_float.win
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= self.buf then
    return
  end
  pcall(vim.api.nvim_win_call, win, function()
    local closed = {}
    for _, f in ipairs(self.folds or {}) do
      if vim.fn.foldclosed(f[1]) == f[1] then
        closed[f[1]] = true
      end
    end
    vim.cmd("silent! normal! zE")
    for _, f in ipairs(folds) do
      vim.cmd(("silent! %d,%dfold"):format(f[1], f[2]))
    end
    vim.cmd("silent! normal! zR")
    for _, f in ipairs(folds) do
      if closed[f[1]] then
        vim.cmd(("silent! %dfoldclose"):format(f[1]))
      end
    end
  end)
  self.folds = folds
end

return M
