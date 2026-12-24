--- The milestone detail view: header with the date strip, Description,
--- Work items and Merge requests tabs, and a progress sidebar.
---
--- The work items and merge requests are drawn by the issues and merge
--- requests tables' own renderers (without the milestone grouping); `i` /
--- `<CR>` opens the row under the cursor. Edits: `i` the description, `gt`
--- the title, `gs` / `gd` the dates (over the header strip), `A` close /
--- reopen.
local confirm = require("gg.ui.components.confirm")
local date = require("gg.ui.lib.date")
local edit = require("gg.ui.runtime.edit")
local editing = require("gg.ui.runtime.editing")
local fields = require("gg.ui.detail.fields")
local detail_table = require("gg.ui.components.detail_table")
local doc = require("gg.ui.lib.doc")
local gg = require("gg.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.runtime.host")
local issues_model = require("gg.ui.issues.model")
local issues_render = require("gg.ui.issues.render")
local loadable = require("gg.ui.lib.loadable")
local markdown = require("gg.ui.lib.markdown")
local mr_model = require("gg.ui.merge_requests.model")
local mr_render = require("gg.ui.merge_requests.render")
local keymap = require("gg.ui.lib.keymap")
local render = require("gg.ui.detail.milestone.render")

local M = {}

M.TABS = {
  { key = "description", label = "Description" },
  { key = "work_items", label = "Work items" },
  { key = "merge_requests", label = "Merge requests" },
}

---@type gg.ui.Action[]
M.ACTIONS = {
  {
    key = "edit",
    menu = "Edit",
    tab = "description",
    desc = "Edit the description",
    hint = function(v)
      return v:_editable() and "Description" or nil
    end,
    run = function(v)
      v:edit_description()
    end,
  },
  {
    key = "edit_title",
    menu = "Edit",
    desc = "Title",
    hint = "Title",
    run = function(v)
      v:edit_field("title")
    end,
  },
  {
    key = "edit_start_date",
    menu = "Edit",
    desc = "Start date",
    hint = "Start date",
    run = function(v)
      v:edit_field("start_date")
    end,
  },
  {
    key = "edit_due_date",
    menu = "Edit",
    desc = "Due date",
    hint = "Due date",
    run = function(v)
      v:edit_field("due_date")
    end,
  },
  {
    key = "actions",
    hint = "Actions…",
    desc = "Actions",
    run = function(v)
      v:actions()
    end,
  },
  {
    key = "open_item",
    tab = "work_items",
    desc = "Open issue",
    hint = "Issue",
    run = function(v)
      v.tables.work_items:open()
    end,
  },
  {
    key = "open_item",
    tab = "merge_requests",
    desc = "Open merge request",
    hint = "Merge request",
    run = function(v)
      v.tables.merge_requests:open()
    end,
  },
}

---@class gg.ui.MilestoneDetail
---@field ctx gg.ui.DetailCtx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field milestone gg.Milestone
---@field full boolean
---@field issues gg.ui.Loadable
---@field mrs gg.ui.Loadable
---@field summaries table<integer, gg.ui.MrSummaryEntry>
local View = {}
View.__index = View

--- Open the milestone detail view (called through `gg.ui.detail.milestone`).
---@param ctx gg.ui.DetailCtx
---@param item gg.MilestoneRef|gg.Milestone
---@return gg.ui.MilestoneDetail
function M.open(ctx, item)
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    project = item.project or ctx.project,
    milestone = vim.deepcopy(item),
    full = false,
    summaries = {},
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "milestone",
    sidebar = true,
    tabs = vim.deepcopy(M.TABS),
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
    on_change = function()
      self:load(true)
    end,
    on_tab = function(key)
      if self.tables[key] then
        self.tables[key]:restore()
      end
    end,
  })
  self.screen = self.h.screen
  self.tables = {
    work_items = detail_table.new(self.h, "work_items", {
      key_of = function(row)
        return row.issue and row.issue.iid or nil
      end,
      on_open = function(row)
        if row.issue then
          require("gg.ui.detail").issue(self:_ctx(row.issue.project), row.issue)
        end
      end,
    }),
    merge_requests = detail_table.new(self.h, "merge_requests", {
      key_of = function(row)
        return row.mr and row.mr.iid or nil
      end,
      on_open = function(row)
        if row.mr then
          require("gg.ui.detail").merge_request(self:_ctx(row.mr.project), row.mr)
        end
      end,
    }),
  }
  self.h:actions(M.ACTIONS, self)
  local id = { host = ctx.host, id = item.id }
  self.h:follow("milestone", id, function(m)
    self.milestone = m
  end)
  -- opened before: shown at once, and loaded again behind it
  local known, full = ctx.stack.store:get("milestone", ctx.host, id)
  if full then
    self.milestone, self.full = known, true
  end
  self:load(full)
  return self
end

-- the project a milestone can be changed in (group milestones cannot)
---@private
function View:_editable()
  if not self.full then
    return nil, "Still loading the milestone"
  end
  if self.milestone.group and not self.milestone.project then
    return nil, "Group milestones are changed in their group"
  end
  return self.milestone.project or self.project
end

---@private
function View:_update(project, fields_)
  return gg.milestones.update(vim.tbl_extend("force", { host = self.ctx.host, project = project, id = self.milestone.id }, fields_))
end

-- take an update's answer (REST: fewer fields) into the milestone
---@private
function View:_take(result, sent)
  -- a copy: the other screens share this one
  local m = vim.tbl_extend("force", {}, self.milestone)
  for k, v in pairs(result or {}) do
    if k ~= "project" and k ~= "group" then
      m[k] = v
    end
  end
  for k, v in pairs(sent or {}) do
    if k ~= "state_event" then
      m[k] = v ~= false and v or nil
    end
  end
  self.milestone = self.ctx.stack.store:put("milestone", self.ctx.host, m, "write", self.h.scope)
end

---@private
function View:_changed()
  self.ctx.stack:changed("milestone", self.h.scope)
end

--- `i`: edit the description in place (fetched again first).
function View:edit_description()
  local project, why = self:_editable()
  if not project then
    return edit.refuse(why)
  end
  local info = self.h:current()
  editing.text(self.h, {
    what = "description",
    cursor = info and info.src,
    load = function(cb)
      gg.milestones.get({ host = self.ctx.host, id = self.milestone.id }):on_done(function(m, err)
        cb(m and m.description or nil, err)
      end)
    end,
    save = function(text)
      return self:_update(project, { description = text })
    end,
    apply = function(m)
      self:_take(m)
    end,
    changed = function()
      self:_changed()
    end,
    render = function()
      self:render()
    end,
  })
end

--- Edit "title", "start_date" or "due_date".
---@param name string
function View:edit_field(name)
  local project, why = self:_editable()
  if not project then
    return edit.refuse(why)
  end
  local base = {
    h = self.h,
    changed = function()
      self:_changed()
    end,
    render = function()
      self:render()
    end,
  }
  if name == "title" then
    fields.title(vim.tbl_extend("force", base, {
      text = self.milestone.title or "",
      required = true,
      save = function(t)
        return self:_update(project, { title = t })
      end,
      apply = function(m)
        self:_take(m)
      end,
    }))
  else
    fields.date(vim.tbl_extend("force", base, {
      id = name,
      label = name == "start_date" and "start date" or "due date",
      pane = "header",
      date = self.milestone[name],
      save = function(value)
        self._sent = { [name] = value }
        return self:_update(project, { [name] = value })
      end,
      apply = function(m)
        self:_take(m, self._sent)
      end,
    }))
  end
end

--- `A`: close or reopen the milestone.
function View:actions()
  local project, why = self:_editable()
  if not project then
    return edit.refuse(why)
  end
  local closed = self.milestone.state == "closed"
  local event = closed and "activate" or "close"
  confirm.menu("Milestone %" .. tostring(self.milestone.id), {
    {
      key = closed and "o" or "c",
      label = closed and "Reopen milestone" or "Close milestone",
      run = function()
        edit.run({
          what = "milestone",
          busy = closed and "Reopening milestone…" or "Closing milestone…",
          success = closed and "Milestone reopened" or "Milestone closed",
          task = function()
            return self:_update(project, { state_event = event })
          end,
          apply = function(m)
            self:_take(m)
          end,
          alive = function()
            return not self.h.closed
          end,
          changed = function()
            self:_changed()
          end,
          render = function()
            self:render()
          end,
        })
      end,
    },
  })
end

---@private
function View:_ctx(project)
  return vim.tbl_extend("force", {}, self.ctx, { project = project or self.project })
end

-- a request of this view; `done` takes its answer in, then all is redrawn
---@private
function View:_run(name, t, done)
  self.h.scope:run(name, t, function(v, err)
    done(v, err)
    self.h.scope:invalidate()
  end)
end

-- load the part `name` ("issues", "mrs") of the view, kept for the next time
-- the milestone is opened
---@private
function View:_part(name, t, after)
  self:_run(name, t, function(res, err)
    self[name] = loadable.of(res, err, function(r)
      return r.items
    end)
    if not err then
      self.ctx.stack.store:remember("milestone", self.ctx.host, self.milestone, name, self[name])
      if after then
        after(res.items)
      end
    end
  end)
end

--- (Re)load the milestone, its issues and merge requests.
---@param keep? boolean show what is known of the parts until they arrive
function View:load(keep)
  local store, limit = self.ctx.stack.store, self.ctx.cfg.limit
  self.h.scope:cancel()
  for _, name in ipairs({ "issues", "mrs" }) do
    self[name] = keep and store:recall("milestone", self.ctx.host, self.milestone, name) or loadable.loading()
  end
  self:_run("milestone", gg.milestones.get({ host = self.ctx.host, id = self.milestone.id }), function(m, err)
    if err then
      self.err = err.message or tostring(err)
      return
    end
    self.milestone, self.full, self.err = store:put("milestone", self.ctx.host, m, "full", self.h.scope), true, nil
  end)
  local items = { host = self.ctx.host, project = self.project, title = self.milestone.title }
  self:_part("issues", gg.milestones.issues_all(items, { limit = limit }))
  self:_part("mrs", gg.milestones.merge_requests_all(items, { limit = limit }), function(mrs)
    self:_load_summaries(mrs)
  end)
  self:render()
end

-- head pipelines and diff stats for the merge requests table
---@private
function View:_load_summaries(mrs)
  local max = gg.merge_requests.SUMMARIES_MAX or 20
  for i = 1, #mrs, max do
    local iids = {}
    for j = i, math.min(#mrs, i + max - 1) do
      table.insert(iids, mrs[j].iid)
    end
    self:_run("summaries:" .. i, gg.merge_requests.summaries({ host = self.ctx.host, project = self.project, iids = iids }), function(list, err)
      local by = {}
      for _, s in ipairs(list or {}) do
        by[s.iid] = s
      end
      for _, iid in ipairs(iids) do
        self.summaries[iid] = { summary = by[iid], error = err ~= nil or nil }
      end
    end)
  end
end

---@private
function View:_data()
  return {
    milestone = self.milestone,
    project = self.project,
    issues = self.issues,
    mrs = self.mrs,
    today = self.ctx.today or date.today(),
    now = self.ctx.now and self.ctx.now() or os.time(),
  }
end

-- the loadable as the table renderers' status
local function status_of(l)
  return l.status == "ready" and "ready" or l.status
end

--- Redraw everything.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  local data = self:_data()
  local body, title = render.header(data, h:header_width(), not h:has_sidebar())
  local k = h.keys
  local editable = self:_editable() ~= nil
  local date_hints = editable and vim.tbl_filter(function(x)
    return x.key ~= nil
  end, {
    { key = keymap.first(k.edit_start_date), desc = "Start" },
    { key = keymap.first(k.edit_due_date), desc = "Due" },
  }) or {}
  h:set_header(body, title, #date_hints > 0 and require("gg.ui.lib.hint").chunks(date_hints) or nil)
  if h:has_sidebar() then
    h:set_sidebar(render.sidebar(data, h:sidebar_width()))
  end

  local d
  if self.err and not self.full then
    d = doc.new()
    d:text(" " .. self.err, "GitlabDetailError")
  elseif not self.full then
    d = doc.new()
    d:text(" Loading…", "GitlabDetailMuted")
  else
    d = markdown.render(self.milestone.description, { width = h:content_width() - 1 })
  end
  h:set_content("description", d)

  local width = h:content_width()
  -- work items: the issues table without the milestone column
  local issues_mdl
  if self.issues.status == "ready" then
    local list = vim.tbl_map(function(i)
      local c = vim.tbl_extend("force", {}, i)
      c.milestone = nil
      return c
    end, self.issues.value)
    issues_mdl = issues_model.build(list, { tab = "all", today = data.today, order = self.ctx.cfg.order })
  end
  self.tables.work_items:set(issues_render.render({
    width = width,
    status = status_of(self.issues),
    tab = "all",
    model = issues_mdl,
    page = issues_mdl and { blocks = issues_mdl.blocks, count = issues_mdl.matching } or nil,
    error = self.issues.error,
    no_tabs = true,
    label_hl = highlights.label,
    retry_key = keymap.first(h.keys.refresh) or false,
  }))

  local mr_mdl
  if self.mrs.status == "ready" then
    mr_mdl = mr_model.build(self.mrs.value, { tab = "all" })
  end
  self.tables.merge_requests:set(mr_render.render({
    width = width,
    status = status_of(self.mrs),
    tab = "all",
    model = mr_mdl,
    page = mr_mdl and { rows = mr_mdl.rows, count = #mr_mdl.rows } or nil,
    error = self.mrs.error,
    summaries = self.summaries,
    user_colors = self.ctx.cfg.user_colors,
    no_tabs = true,
    retry_key = keymap.first(h.keys.refresh) or false,
  }))

  h:sync_hints(true)
end

return M
