--- The merge requests view of the picker: one line per merge request of the
--- project, with Open/Merged/Closed/All tabs and client-side pages.
---
--- Loading:
---   * The list loads in three parallel streams of pages (`gg.merge_requests.list`,
---     one per state, see `gg.ui.components.streams`); rows show at once.
---   * The Pipeline, Diff and State cells of the rows on the visible page then fill
---     in asynchronously: after every draw `drawn` asks for what the page
---     still lacks (`gg.merge_requests.summaries` in batches of `BATCH` IIDs,
---     at most `CONCURRENCY` requests at a time).
---   * Summaries are cached per merge request for this picker, valid while
---     the MR's `updated_at` is unchanged. Every load also asks again for
---     what changes without it: open MRs (approvals, threads) and those with
---     an active pipeline (running, pending, ...), which show what is cached
---     until the answer is there, and failed ones.
---   * GitLab answers `diffStatsSummary` with 0 / 0 and 0 files when it has
---     no line counts for an MR. Those diff cells fall back to
---     `gg.mr_changes.diffstat` (counts from GitLab's stored diffs; one REST
---     request per 100 files, up to `FALLBACK_FILES`), through the same queue.
---   * The signed-in user (`gg.users.current`) is drawn bold.
---
--- What every picker view does (selection, redraws, keys) is
--- `gg.ui.runtime.list_view`; here is what only the merge requests have.
local cells = require("gg.ui.merge_requests.cells")
local gg = require("gg.gitlab")
local keymap = require("gg.ui.lib.keymap")
local list_view = require("gg.ui.runtime.list_view")
local model = require("gg.ui.merge_requests.model")
local queue = require("gg.ui.components.queue")
local render = require("gg.ui.merge_requests.render")

local M = {}

M.BATCH = 10
M.CONCURRENCY = 4
M.FALLBACK_FILES = 300

-- pipeline statuses that can still change without the MR's updated_at changing
local ACTIVE = {
  created = true,
  waiting_for_resource = true,
  preparing = true,
  waiting_for_callback = true,
  pending = true,
  running = true,
  canceling = true,
  scheduled = true,
  manual = true,
}

---@class gg.ui.MrCacheEntry
---@field updated_at string|nil the MR's updated_at the entry was fetched for
---@field summary? gg.MergeRequestSummary nil when GitLab did not return the MR
---@field error? boolean the request failed
---@field diff? { additions: integer, deletions: integer } from the diffstat fallback
---@field diff_loading? boolean the summary had no line counts; the fallback is pending
---@field diff_error? boolean the fallback failed
---@field stale? boolean shown, but asked for again

---@class gg.ui.MrView : gg.ui.ListView
---@field items gg.MergeRequest[]|nil every loaded merge request (all states)
---@field pages gg.ui.MrPage[]
---@field model gg.ui.MrModel|nil
---@field cache table<integer, gg.ui.MrCacheEntry>
---@field queue gg.ui.Queue
---@field inflight table<integer, boolean> IIDs being fetched
---@field me string|nil the signed-in user's username
local View = list_view.define({
  name = "merge_requests",
  noun = "Merge Requests",
  kind = "merge_request",
  reload_on = { "merge_request" },
  row = "mr",
  states = model.STATES,
  tabs = model.TABS,
  actions = {
    {
      key = "inspect_mr",
      desc = "Inspect merge request",
      hint = "Merge Request",
      run = function(v)
        local mr = v:selected()
        if mr then
          require("gg.ui.detail").merge_request(v.surface.ctx(), mr)
        end
      end,
    },
    {
      key = "next_page",
      desc = "Next page",
      hint = function(v)
        return v:page_hint()
      end,
      run = function(v)
        v:next_page()
      end,
    },
    {
      -- the source is the current git branch
      key = "create",
      desc = "Create merge request",
      hint = "Create Merge Request",
      when = function(v)
        return v.project
      end,
      run = function(v)
        local target = v.shell.target_opts
        require("gg.ui.create").merge_request(v.surface.ctx(), { cwd = target and target.cwd or nil })
      end,
    },
  },
})

local function fields()
  return {
    cache = {},
    inflight = {},
    inflight_diff = {},
    pages = { { rows = {}, count = 0 } },
    queue = queue.new({ concurrency = M.CONCURRENCY }),
  }
end

-- the queued requests end with the view
local function owned(self)
  self.scope:defer(function()
    self.queue:cancel_all()
  end)
  return self
end

--- Create the merge requests view inside an open picker (not activated).
---@param shell gg.ui.Picker
---@return gg.ui.MrView
function M.attach(shell)
  return owned(list_view.attach(View, shell, fields()))
end

--- Open a picker on the merge requests view.
---@param opts? gg.ui.OpenOpts
---@return gg.ui.MrView
function M.open(opts)
  return owned(list_view.open(View, opts, fields()))
end

---@private
function View:_fetch_me()
  if self.me or self.scope:busy("me") then
    return
  end
  self.scope:run("me", gg.users.current({ host = self.host }), function(u)
    if u and u.username then
      self.me = u.username
      self.scope:invalidate()
    end
  end)
end

-- ask again for the cells that may have changed with the same updated_at
---@private
function View:_expire()
  local open = {}
  for _, mr in ipairs(self.items or {}) do
    open[mr.iid] = model.state_of(mr) == "opened"
  end
  for iid, e in pairs(self.cache) do
    local p = e.summary and e.summary.head_pipeline
    if e.error or e.diff_error then
      self.cache[iid] = nil
    elseif open[iid] or (p and ACTIVE[p.status]) then
      e.stale = true
    end
  end
end

--- (Re)load the merge requests: three parallel streams (opened, merged,
--- closed), up to `limit` each. Cached cells stay unless they may be stale.
function View:load()
  self:_fetch_me()
  self:_expire()
  self.queue:clear()
  self:load_streams(function(state, page)
    return gg.merge_requests.list({
      host = self.host,
      project = self.project,
      state = state,
      order_by = "updated_at",
      sort = "desc",
    }, page)
  end)
end

-- the cached cells of `mr` while they are for its current version
---@private
function View:_cells(mr)
  local e = self.cache[mr.iid]
  return e and e.updated_at == mr.updated_at and e or nil
end

--- The table for the current state (cells not loaded yet show "·").
---@return gg.ui.Rendered
function View:output()
  local mdl
  if self.items and self.status ~= "error" then
    mdl = model.build(self.items, { tab = self.tab, query = self.query })
    self.pages = model.pages(mdl.rows, self.cfg.page_size)
    self.page = model.page_of(self.pages, self.selected_id) or self.page
    self.page = math.max(1, math.min(#self.pages, self.page))
  end
  self.model = mdl
  local summaries = {}
  for _, mr in ipairs(self.items or {}) do
    summaries[mr.iid] = self:_cells(mr)
  end
  return render.render({
    width = self.surface.width(),
    status = self.status == "idle" and "loading" or self.status,
    pending = (self.status == "ready" and not self.refreshing) and self.pending or nil,
    tab = self.tab,
    model = mdl,
    page = self.pages[self.page],
    error = self.err_msg,
    loaded = self.loaded,
    truncated = self.truncated and self.cfg.limit or nil,
    retry_key = keymap.first(self.keys.refresh) or false,
    summaries = summaries,
    user_colors = self.cfg.user_colors,
    me = self.me,
  })
end

--- Ask for the cells the visible page still lacks. What was queued for
--- another page is dropped; what is under way is not asked for twice.
function View:drawn()
  local page = self.status == "ready" and self.pages[self.page]
  if not page then
    return
  end
  self.queue:clear()
  local missing, fallbacks = {}, {}
  for _, mr in ipairs(page.rows) do
    local e = self:_cells(mr)
    if (not e or e.stale) and not self.inflight[mr.iid] then
      table.insert(missing, mr)
    elseif e and e.diff_loading and not self.inflight_diff[mr.iid] then
      table.insert(fallbacks, mr.iid)
    end
  end
  for i = 1, #missing, M.BATCH do
    self:_push_summaries(vim.list_slice(missing, i, i + M.BATCH - 1))
  end
  for _, iid in ipairs(fallbacks) do
    self:_push_fallback(iid)
  end
end

---@private
function View:_push_summaries(mrs)
  local iids = vim.tbl_map(function(mr)
    return mr.iid
  end, mrs)
  self.queue:push(table.concat(iids, ","), function()
    for _, iid in ipairs(iids) do
      self.inflight[iid] = true
    end
    return gg.merge_requests.summaries({ host = self.host, project = self.project, iids = iids })
  end, function(res, err)
    local by_iid = {}
    for _, s in ipairs(res or {}) do
      by_iid[s.iid] = s
    end
    for _, mr in ipairs(mrs) do
      self.inflight[mr.iid] = nil
      local s, old = by_iid[mr.iid], self:_cells(mr)
      if err and old then
        old.stale = nil -- what is shown stays, until the next load
      else
        -- the counts of the stored diffs hold for the same head commit
        local diff = s and old and old.summary and old.summary.sha == s.sha and old.diff or nil
        -- keyed to the list version it was asked for, so a newer MR refetches
        self.cache[mr.iid] = {
          updated_at = mr.updated_at,
          summary = s,
          error = err ~= nil or nil,
          diff = diff,
          diff_loading = s and not diff and cells.is_nil_stats(s.diff_stats) or nil,
        }
      end
    end
    self.scope:invalidate()
  end)
end

-- The summary had no line counts: count them from the stored diffs.
---@private
function View:_push_fallback(iid)
  local entry = self.cache[iid]
  self.queue:push("diff:" .. iid, function()
    self.inflight_diff[iid] = true
    return gg.mr_changes.diffstat({ host = self.host, project = self.project, iid = iid }, { limit = M.FALLBACK_FILES })
  end, function(res, err)
    self.inflight_diff[iid] = nil
    entry.diff_loading = nil
    if err then
      entry.diff_error = true
    else
      entry.diff = cells.sum_stats(res.items or {})
    end
    self.scope:invalidate()
  end)
end

return M
