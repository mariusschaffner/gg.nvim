--- The pipelines view of the picker: one line per pipeline of the project,
--- newest first, with All/Running/Failed/Passed tabs.
---
--- Loading:
---   * One page of `PER_PAGE` pipelines (`gg.pipelines.list`); the rows show
---     at once with status, ref, SHA, commit title, source, stages and start
---     time (GraphQL returns them all in that one request). `P` loads the
---     next page and appends it; the rows already shown do not move.
---   * Two fills run once per load, in parallel: the project
---     (`gg.projects.get`: default branch -> ref colour, project id) and its
---     open merge requests (`gg.merge_requests.list_all`: the MR column of
---     branch pipelines). MR pipelines carry their merge request already.
---
--- Live updates, while this view is the active one:
---   * every `pipeline_refresh_ms` the active pipelines among the shown rows
---     are fetched again (`gg.pipelines.list` with `ids`, at most 20 per
---     request, `CONCURRENCY` requests at a time); the timer stops when no
---     shown pipeline is active, the view is inactive, or the picker closes.
---   * every `STARTED_MS` the relative "Started" times are redrawn.
---
--- The same table also lives inside the merge request detail view, filtered
--- to that merge request (`M.mount` with `mr_iid`). What every picker view
--- does (selection, redraws, keys) is `gg.ui.runtime.list_view`.
local columns = require("gg.ui.pipelines.columns")
local date = require("gg.ui.lib.date")
local gg = require("gg.gitlab")
local keymap = require("gg.ui.lib.keymap")
local list_view = require("gg.ui.runtime.list_view")
local model = require("gg.ui.pipelines.model")
local queue = require("gg.ui.components.queue")
local render = require("gg.ui.pipelines.render")

local M = {}

M.PER_PAGE = 50
M.CONCURRENCY = 4
M.STARTED_MS = 30000
M.MAX_IDS = 20

---@class gg.ui.PipelinesView : gg.ui.ListView
---@field items gg.Pipeline[] every loaded pipeline, in load order
---@field next_cursor string|nil
---@field ctx gg.ui.PipelineCtx
---@field model gg.ui.PipelineModel|nil
---@field queue gg.ui.Queue
---@field mr_iid integer|nil only this merge request's pipelines
---@field no_tabs boolean|nil
---@field no_ids boolean|nil pipelines cannot be fetched by ids: one request each
local View = list_view.define({
  name = "pipelines",
  noun = "Pipelines",
  kind = "pipeline",
  reload_on = { "pipeline", "merge_request" },
  row = "pipeline",
  id = "id",
  tabs = model.TABS,
  actions = {
    {
      key = "inspect_pipeline",
      desc = "Inspect pipeline",
      hint = "Pipeline",
      run = function(v)
        v:inspect()
      end,
    },
    {
      -- only the picker's table starts pipelines, not a merge request's
      key = "create",
      desc = "Start pipeline",
      hint = "Start Pipeline",
      when = function(v)
        return v.shell and v.project
      end,
      run = function(v)
        local target = v.shell.target_opts
        require("gg.ui.create").pipeline(v.surface.ctx(), { cwd = target and target.cwd or nil })
      end,
    },
    {
      key = "next_page",
      desc = "Load more pipelines",
      run = function(v)
        v:next_page()
      end,
    },
  },
})

local function fields(extra)
  return vim.tbl_extend("force", {
    items = {},
    ctx = {},
    loading_more = false,
    utc_offset = date.utc_offset(),
    queue = queue.new({ concurrency = M.CONCURRENCY }),
  }, extra or {})
end

local function owned(self)
  self.scope:defer(function()
    self.queue:cancel_all()
  end)
  -- visible again: refresh what is active now
  self.scope:on_resume(function()
    if self.surface.active() then
      self:_tick()
      self:_start_timers()
    end
  end)
  return self
end

--- Create the pipelines view inside an open picker (not activated).
---@param shell gg.ui.Picker
---@return gg.ui.PipelinesView
function M.attach(shell)
  return owned(list_view.attach(View, shell, fields()))
end

--- The table outside the picker (the merge request detail view): one
--- project's pipelines, or only those of merge request `mr_iid`. Call
--- `activate` to load it.
---@param opts { surface: gg.ui.Surface, cfg: gg.ui.Config, host: string, project: string, mr_iid?: integer, no_tabs?: boolean }
---@return gg.ui.PipelinesView
function M.mount(opts)
  return owned(list_view.new(
    View,
    opts.surface,
    fields({
      cfg = opts.cfg,
      host = opts.host,
      project = opts.project,
      mr_iid = opts.mr_iid,
      no_tabs = opts.no_tabs,
      no_ids = opts.mr_iid ~= nil or nil,
    })
  ))
end

--- Open a picker on the pipelines view.
---@param opts? gg.ui.OpenOpts
---@return gg.ui.PipelinesView
function M.open(opts)
  return owned(list_view.open(View, opts, fields()))
end

--- The view is shown: load, or redraw and go on with the live updates.
function View:activate()
  getmetatable(View).activate(self)
  self:_start_timers()
end

-- the pipelines not in the list yet, below those that are
---@private
function View:_append(items)
  local seen = {}
  for _, p in ipairs(self.items) do
    seen[p.id] = true
  end
  for _, p in ipairs(self.store:put_rows("pipeline", self.host, items or {})) do
    if p.id and not seen[p.id] then
      seen[p.id] = true
      table.insert(self.items, p)
    end
  end
end

--- (Re)load the first page, the project and the open merge requests. On a
--- reload the current rows stay until the new page has arrived.
function View:load()
  self.queue:cancel_all()
  self.scope:cancel()
  self.scope:stop("refresh")
  self.loading_more = false
  self.refreshing = self.status == "ready" and #self.items > 0
  if not self.refreshing then
    self.status, self.err_msg = "loading", nil
    self.items, self.next_cursor = {}, nil
  end
  self:render()
  self.scope:run("page", gg.pipelines.list(self:_list_args(), { per_page = M.PER_PAGE }), function(page, err)
    self.refreshing = false
    if err then
      return self:fail(err)
    end
    self.items = {}
    self:_append(page.items)
    self.next_cursor = page.next_cursor
    self.status = "ready"
    self.scope:invalidate()
  end)
  self:_load_context()
end

---@private
function View:_list_args()
  return { host = self.host, project = self.project, mr_iid = self.mr_iid }
end

-- the default branch, the project id and the open merge requests
---@private
function View:_load_context()
  self.scope:run("project", gg.projects.get({ host = self.host, project = self.project }), function(p)
    if p then
      self.ctx.default_branch = p.default_branch
      self.project_id = p.id
      self:_update_mr_map()
    end
  end)
  if self.mr_iid then
    -- every row belongs to this merge request: no branch lookup needed
    self.ctx.mr_by_branch = {}
    return
  end
  local open = gg.merge_requests.list_all({ host = self.host, project = self.project, state = "opened" }, { limit = self.cfg.limit })
  self.scope:run("mrs", open, function(res, err)
    self.open_mrs = not err and (res.items or {}) or nil
    self.ctx.mr_failed = err ~= nil or nil
    if err then
      self.ctx.mr_by_branch = nil
    end
    self:_update_mr_map()
  end)
end

---@private
function View:_update_mr_map()
  if self.open_mrs then
    self.ctx.mr_by_branch = model.mr_map(self.open_mrs, self.project_id)
  end
  self.scope:invalidate()
end

--- The table for the current state.
---@return gg.ui.Rendered
function View:output()
  local mdl
  if self.status == "ready" then
    mdl = model.build(self.items, { tab = self.tab, query = self.query, ctx = self.ctx })
  end
  self.model = mdl
  return render.render({
    width = self.surface.width(),
    status = self.status == "idle" and "loading" or self.status,
    tab = self.tab,
    model = mdl,
    id_width = columns.id_width(self.items),
    ctx = self.ctx,
    now = os.time(),
    utc_offset = self.utc_offset,
    error = self.err_msg,
    loaded = #self.items,
    retry_key = keymap.first(self.keys.refresh) or false,
    no_tabs = self.no_tabs,
  })
end

-- Live updates ------------------------------------------------------------------

--- Other rows may be shown now: the timers follow them.
function View:drawn()
  self:_start_timers()
end

-- the active pipelines among the shown rows
---@private
function View:_active_ids()
  local ids = {}
  local r = self.rendered
  for _, lnum in ipairs(r and r.selectable or {}) do
    local p = r.rows[lnum].pipeline
    if p and model.is_active(p) then
      table.insert(ids, p.id)
    end
  end
  return ids
end

-- Start the timers that apply now: the Started clock while active and
-- ready, the refresh while a shown pipeline is active (and it is on).
---@private
function View:_start_timers()
  if self.status ~= "ready" or not self.surface.active() then
    return
  end
  self.scope:every("started", M.STARTED_MS, function()
    if not self.surface.active() then
      return self.scope:stop()
    end
    self.scope:invalidate()
  end)
  if #self:_active_ids() > 0 then
    self.scope:every("refresh", self.cfg.pipeline_refresh_ms or 0, function()
      self:_tick()
    end)
  else
    self.scope:stop("refresh")
  end
end

-- One refresh: fetch the shown active pipelines again.
---@private
function View:_tick()
  if not self.surface.active() then
    return self.scope:stop()
  end
  if self.status ~= "ready" then
    return
  end
  local ids = self:_active_ids()
  if #ids == 0 then
    return self.scope:stop("refresh")
  end
  local args = { host = self.host, project = self.project }
  if self.no_ids then
    for _, id in ipairs(ids) do
      self.queue:push("refresh:" .. id, function()
        return gg.pipelines.get(vim.tbl_extend("force", args, { id = id }))
      end, function(p)
        self:_refreshed(p and { p } or nil)
      end)
    end
    return
  end
  for i = 1, #ids, M.MAX_IDS do
    local batch = vim.list_slice(ids, i, i + M.MAX_IDS - 1)
    self.queue:push("refresh:" .. table.concat(batch, ","), function()
      return gg.pipelines.list(vim.tbl_extend("force", args, { ids = batch }), { per_page = #batch })
    end, function(page, err)
      if err and (err.kind == "graphql" or err.kind == "validation") then
        self.no_ids = true -- this GitLab cannot filter by ids: one request each
      end
      self:_refreshed(page and page.items or nil)
    end)
  end
end

-- Fresh copies of loaded pipelines arrived: every screen that shows them
-- hears of it, this one too.
---@private
function View:_refreshed(items)
  for _, p in ipairs(items or {}) do
    self.store:put("pipeline", self.host, p, "row")
  end
end

-- What the user does --------------------------------------------------------------

--- Load the next page of pipelines and append it. The rows shown stay
--- where they are (newer pipelines come first, the new page goes below).
function View:next_page()
  if self.status ~= "ready" or not self.next_cursor or self.loading_more then
    return
  end
  self.loading_more = true
  self:chrome()
  local more = gg.pipelines.list(self:_list_args(), { per_page = M.PER_PAGE, cursor = self.next_cursor })
  self.scope:run("more", more, function(page, err)
    self.loading_more = false
    if err then
      vim.notify("gg.ui: loading more pipelines failed: " .. (err.message or tostring(err)), vim.log.levels.WARN)
      return self:chrome()
    end
    self:_append(page.items)
    self.next_cursor = page.next_cursor
    self.scope:invalidate()
  end)
end

--- Open the detail view of the pipeline under the cursor.
function View:inspect()
  local p = self:selected()
  if p then
    require("gg.ui.detail").pipeline(self.surface.ctx(), p)
  end
end

return M
