--- The merge request detail view: header with the readiness strip,
--- Description, Activity, Changes, Commits and Pipelines tabs, sidebar.
---
--- Opens at once with what the caller already has, then loads the merge
--- request, its merge checks, reviewers, changes and commits in parallel.
--- The Activity and Pipelines tabs load when first shown; the Pipelines tab
--- is the pipelines table (`gg.ui.pipelines.view`) filtered to this merge
--- request, live while it is visible. Edits: `i` the description, `x` a
--- task, `et` the title, `ea` / `er` assignees / reviewers, `el` labels, `em`
--- milestone, `eb` target branch, `ex` delete the source branch on merge, `a`
--- approve / merge / draft / close / check out locally.
---
--- When GitLab says the merge request has conflicts, the Changes tab asks
--- the local repository which files they are in (`gg.ui.git.gitlab`, when the
--- tab is shown); `i` on such a file resolves them instead of opening the
--- review.
local activity = require("gg.ui.detail.activity.view")
local confirm = require("gg.ui.components.confirm")
local edit = require("gg.ui.runtime.edit")
local editing = require("gg.ui.runtime.editing")
local edits = require("gg.ui.detail.edits")
local fields = require("gg.ui.detail.fields")
local changes = require("gg.ui.detail.merge_request.changes")
local closing_refs = require("gg.ui.detail.merge_request.closing_refs")
local commits = require("gg.ui.detail.merge_request.commits")
local date = require("gg.ui.lib.date")
local doc = require("gg.ui.lib.doc")
local gg = require("gg.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.runtime.host")
local list_buffer = require("gg.ui.components.list_buffer")
local loadable = require("gg.ui.lib.loadable")
local keymap = require("gg.ui.lib.keymap")
local pipelines = require("gg.ui.pipelines.view")
local render = require("gg.ui.detail.merge_request.render")

local M = {}

M.TABS = {
  { key = "description", label = "Description" },
  { key = "activity", label = "Activity" },
  { key = "changes", label = "Changes" },
  { key = "commits", label = "Commits" },
  { key = "pipelines", label = "Pipelines" },
}

-- what can be changed after it was closed
local ALWAYS = { labels = true, milestone = true }

local function editor(key, field)
  local label = field:sub(1, 1):upper() .. field:sub(2):gsub("_", " ")
  return {
    key = key,
    menu = "Edit",
    desc = label,
    hint = function(v)
      return (ALWAYS[field] or v:_open()) and label or nil
    end,
    run = function(v)
      v:edit_field(field)
    end,
  }
end

---@type gg.ui.Action[]
M.ACTIONS = {
  -- in the description `<CR>` opens a card; `i` (mapped after it) edits
  {
    key = "open_item",
    tab = "description",
    desc = "Open issue",
    run = function(v)
      v:open_card()
    end,
  },
  {
    key = "edit",
    menu = "Edit",
    tab = "description",
    desc = "Edit the description",
    hint = function(v)
      return v:_open() and "Description" or nil
    end,
    run = function(v)
      v:edit_description()
    end,
  },
  {
    key = "toggle_task",
    tab = "description",
    desc = "Toggle the task",
    run = function(v)
      v:toggle_task()
    end,
  },
  editor("edit_title", "title"),
  editor("edit_assignees", "assignees"),
  editor("edit_reviewers", "reviewers"),
  editor("edit_labels", "labels"),
  editor("edit_milestone", "milestone"),
  editor("edit_target_branch", "target_branch"),
  {
    key = "toggle_delete_branch",
    menu = "Edit",
    desc = "Toggle deleting the source branch",
    run = function(v)
      v:toggle_delete_branch()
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
    key = "goto_pipeline",
    desc = "Pipeline",
    run = function(v)
      v:goto_pipeline()
    end,
  },
  {
    key = "open_item",
    tab = "changes",
    desc = "Open the file, or resolve its conflicts",
    hint = function(_, conflict)
      return conflict and "Resolve conflicts" or "File"
    end,
    run = function(v)
      local info = v.h:current()
      local path = info and info.kind == "file" and info.path or nil
      if path and info.conflict then
        return v:resolve(path)
      end
      v:review(path)
    end,
  },
  {
    key = "review",
    desc = "Review",
    run = function(v)
      v:review()
    end,
  },
  { key = "review", tab = "changes", desc = "Review", hint = "Review" },
  {
    key = "open_item",
    tab = "pipelines",
    desc = "Open pipeline",
    hint = "Pipeline",
    run = function(v)
      v.pipelines:inspect()
    end,
  },
  {
    key = "next_page",
    tab = "pipelines",
    desc = "Load more",
    run = function(v)
      v.pipelines:next_page()
    end,
  },
}

---@class gg.ui.MrDetail
---@field ctx gg.ui.DetailCtx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field project string
---@field iid integer
---@field mr gg.MergeRequest
---@field full boolean
---@field checks gg.ui.Loadable
---@field reviewers gg.ui.Loadable
---@field stats gg.ui.Loadable
---@field commits gg.ui.Loadable
---@field conflicts gg.ui.Loadable|nil the files in conflict, by path (nil: none, or not asked yet)
---@field refs gg.ui.ClosingRef[]
---@field issues table<string, gg.Issue|false>
---@field pipelines gg.ui.PipelinesView
local View = {}
View.__index = View

--- Open the merge request detail view (called through
--- `gg.ui.detail.merge_request`).
---@param ctx gg.ui.DetailCtx
---@param item gg.MergeRequest|{ iid: integer, project?: string }
---@param opts? gg.ui.DetailViewOpts
---@return gg.ui.MrDetail
function M.open(ctx, item, opts)
  opts = opts or {}
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    project = item.project or ctx.project,
    iid = item.iid,
    mr = vim.deepcopy(item),
    full = false,
    refs = {},
    issues = {},
    on_data = opts.on_data,
    in_split = opts.in_split,
  }, View)
  self.mr.labels = self.mr.labels or {}
  self.mr.assignees = self.mr.assignees or {}
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "merge_request",
    sidebar = true,
    area = opts.area,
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
      self:_on_tab(key)
    end,
  })
  self.screen = self.h.screen
  self.activity = activity.new(self.h, {
    tab = "activity",
    noteable = "merge_request",
    host = ctx.host,
    project = self.project,
    iid = self.iid,
    today = ctx.today,
    can_comment = function()
      return self:_open()
    end,
    item = function()
      return self.mr
    end,
    changed = function()
      self.ctx.stack:changed("merge_request", self.h.scope)
    end,
  })
  self:_mount_pipelines()
  self.sources = fields.sources(ctx.host, self.project)
  self.h:actions(M.ACTIONS, self, {
    -- is the cursor on a file in conflict?
    where = function()
      local info = self.h.active == "changes" and self.h:current()
      return info and info.conflict ~= nil or false
    end,
  })
  editing.cursor_hint(self.h, "description", function(info)
    local key = keymap.first(self.h.keys.toggle_task)
    if key and info.kind == "task" and self:_open() then
      return { { "[" .. key .. "]", "GitlabHintKey" }, { " toggle", "GitlabHintText" } }
    end
  end)
  -- another screen (or the list below) got a newer version
  self.h:follow("merge_request", self:_args(), function(mr)
    if self:_show(mr) then
      self:_load_issues()
    end
  end)
  -- opened before: shown at once, and loaded again behind it
  local known, full = ctx.stack.store:get("merge_request", ctx.host, self:_args())
  if full then
    self:_show(known)
    self.issues = ctx.stack.store:recall("merge_request", ctx.host, self:_args(), "issues") or {}
  end
  self:load(full)
  return self
end

---@private
function View:_open()
  return self.mr.state == "opened" or self.mr.state == "locked"
end

---@private
function View:_not_open()
  return edit.refuse("The merge request is " .. tostring(self.mr.state))
end

---@private
function View:_changed()
  self.ctx.stack:changed("merge_request", self.h.scope)
  -- the change shows up as an event in the activity
  if self.activity.status ~= "idle" then
    self.activity:load()
  end
end

---@private
function View:_update(fields_)
  return gg.merge_requests.update(vim.tbl_extend("force", self:_args(), fields_))
end

-- show this version of the merge request; true when it closes other issues
-- than before (or for the first time)
---@private
function View:_show(mr)
  local same = self.full and mr.description == self.mr.description
  self.mr, self.full, self.err = mr, true, nil
  if not same then
    self.refs = closing_refs.parse(mr.description)
  end
  return not same
end

-- GitLab answered with the merge request: show it, and tell the screens
-- below
---@private
function View:_take(mr, from)
  mr.project = mr.project or self.mr.project or self.project
  local other_refs = self:_show(self.ctx.stack.store:put("merge_request", self.ctx.host, mr, from, self.h.scope))
  self.fresh = true
  self:_load_conflicts()
  return other_refs
end

-- ask the local repository which files are in conflict, once per load and
-- version of the merge request, while the Changes tab is shown
---@private
function View:_load_conflicts()
  local mr = self.mr
  if not self.fresh then
    return
  end
  if not (self:_open() and mr.sha and mr.target_branch and (mr.has_conflicts or mr.detailed_merge_status == "conflict")) then
    self.conflicts, self.conflicts_of = nil, nil
    return
  end
  local version = mr.sha .. " " .. mr.target_branch
  if self.h.active ~= "changes" or self.conflicts_of == version then
    return
  end
  self.conflicts_of = version
  self.conflicts = self.conflicts or loadable.loading()
  self:_run("conflicts", require("gg.ui.git.gitlab").conflicts(mr, self.ctx.host, mr.project or self.project, { cwd = self.ctx.root }), function(res, err)
    if self.conflicts_of == version then
      self.conflicts = loadable.of(res, err)
    end
  end)
  self.h.scope:invalidate()
end

-- take an update's answer
---@private
function View:_updated(mr)
  if self:_take(mr, "write") then
    self:_load_issues()
  end
end

---@private
function View:_base()
  return {
    h = self.h,
    changed = function()
      self:_changed()
    end,
    render = function()
      self:render()
    end,
    apply = function(mr)
      self:_updated(mr)
    end,
  }
end

--- `i`: edit the description in place (fetched again first).
function View:edit_description()
  if not self:_open() then
    return self:_not_open()
  end
  local info = self.h:current()
  editing.text(self.h, vim.tbl_extend("force", self:_base(), {
    what = "description",
    cursor = info and info.src,
    load = function(cb)
      gg.merge_requests.get(self:_args()):on_done(function(mr, err)
        cb(mr and mr.description or nil, err)
      end)
    end,
    save = function(text)
      return self:_update({ description = text })
    end,
  }))
end

--- `x`: toggle the task under the cursor (shown at once, undone on error).
function View:toggle_task()
  local info = self.h:current()
  if not (info and info.kind == "task" and info.src) then
    return
  end
  if not self:_open() then
    return self:_not_open()
  end
  local old = self.mr.description or ""
  local new = edits.toggle_task(old, info.src)
  if not new then
    return
  end
  -- a copy: the other screens share this one
  self.mr = vim.tbl_extend("force", self.mr, { description = new })
  self:render()
  edit.run(vim.tbl_extend("force", self:_base(), {
    what = "task",
    task = function()
      return self:_update({ description = new })
    end,
    rollback = function()
      self.mr = vim.tbl_extend("force", self.mr, { description = old })
    end,
    alive = self.h.alive,
  }))
end

-- the requested reviewers (not approvers who were not asked)
---@private
function View:_reviewer_users()
  if self.reviewers.status ~= "ready" then
    return self.mr.reviewers or {}
  end
  local users = {}
  for _, r in ipairs(self.reviewers.value) do
    if r.role ~= "participant" then
      table.insert(users, r.user)
    end
  end
  return users
end

--- Edit "title", "assignees", "reviewers", "labels", "milestone" or
--- "target_branch".
---@param name string
function View:edit_field(name)
  if not self.full then
    return edit.refuse("Still loading the merge request")
  end
  if not ALWAYS[name] and not self:_open() then
    return self:_not_open()
  end
  local function with(extra)
    return vim.tbl_extend("force", self:_base(), extra)
  end
  if name == "title" then
    fields.title(with({
      text = self.mr.title or "",
      save = function(t)
        return self:_update({ title = t })
      end,
    }))
  elseif name == "assignees" or name == "reviewers" then
    fields.people(with({
      what = name,
      id = name,
      users = name == "assignees" and self.mr.assignees or self:_reviewer_users(),
      source = self.sources.members,
      save = function(ids)
        return self:_update(name == "assignees" and { assignee_ids = ids } or { reviewer_ids = ids })
      end,
      apply = function(mr)
        self:_updated(mr)
        if name == "reviewers" then
          self:_reload_reviews()
        end
      end,
    }))
  elseif name == "labels" then
    fields.labels(with({
      labels = self.mr.labels,
      source = self.sources.labels,
      save = function(p)
        return self:_update({ add_labels = p.add, remove_labels = p.remove })
      end,
    }))
  elseif name == "milestone" then
    fields.milestone(with({
      milestone = self.mr.milestone,
      source = self.sources.milestones,
      save = function(id)
        return self:_update({ milestone_id = id })
      end,
    }))
  elseif name == "target_branch" then
    fields.target_branch(with({
      branch = self.mr.target_branch,
      host = self.ctx.host,
      project = self.project,
      save = function(b)
        return self:_update({ target_branch = b })
      end,
      apply = function(mr)
        self:_updated(mr)
        self:_reload_reviews()
      end,
    }))
  end
end

-- reviewers and merge checks again (after reviewers, approvals, merges)
---@private
function View:_reload_reviews()
  self:_part("checks", gg.mr_checks.get(self:_args()))
  self:_part("reviewers", gg.reviews.reviewers(self:_args()), function(res)
    return res.reviewers or {}
  end)
end

--- `ex`: toggle deleting the source branch when merging.
function View:toggle_delete_branch()
  if not self.full then
    return edit.refuse("Still loading the merge request")
  end
  if not self:_open() then
    return self:_not_open()
  end
  local on = not (self.mr.force_remove_source_branch or self.mr.should_remove_source_branch)
  edit.run(vim.tbl_extend("force", self:_base(), {
    what = "delete source branch",
    success = on and "The source branch will be deleted on merge" or "The source branch will be kept",
    task = function()
      return self:_update({ remove_source_branch = on })
    end,
    alive = self.h.alive,
  }))
end

-- did the signed-in user approve?
---@private
function View:_approved_by_me()
  local me = self.me or self.activity.me
  for _, r in ipairs(self.reviewers.status == "ready" and self.reviewers.value or {}) do
    if r.approved and r.user and r.user.username == me then
      return true
    end
  end
  return false
end

---@private
function View:_action(what, busy, success, task, after)
  edit.run(vim.tbl_extend("force", self:_base(), {
    what = what,
    busy = busy,
    success = success,
    task = task,
    apply = function(res)
      if after then
        after(res)
      end
    end,
    alive = self.h.alive,
  }))
end

-- the merge options: config first, else the merge request's own
---@private
function View:_merge_options()
  local cfg, mr = self.ctx.cfg, self.mr
  local squash = cfg.merge_squash
  if squash == nil then
    squash = mr.squash == true
  end
  local delete = cfg.merge_delete_source_branch
  if delete == nil then
    delete = (mr.force_remove_source_branch or mr.should_remove_source_branch) == true
  end
  return squash, delete
end

--- `a`: approve / revoke the approval, merge, ready / draft, close / reopen.
function View:actions()
  if not self.full then
    return edit.refuse("Still loading the merge request")
  end
  local mr = self.mr
  local avail = edits.actions("merge_request", vim.tbl_extend("force", {}, mr, { approved_by_me = self:_approved_by_me() }))
  local ref = "!" .. tostring(mr.iid)
  local function take(m)
    self:_updated(m)
    self:_reload_reviews()
  end
  local items = {}
  for _, a in ipairs(avail.actions) do
    if a == "approve" then
      table.insert(items, { key = "a", label = "Approve", run = function()
        self:_action("approval", "Approving…", "Approved", function()
          return gg.reviews.approve(self:_args())
        end, function()
          self:_reload_reviews()
        end)
      end })
    elseif a == "unapprove" then
      table.insert(items, { key = "u", label = "Revoke approval", run = function()
        self:_action("approval", "Revoking the approval…", "Approval revoked", function()
          return gg.reviews.unapprove(self:_args())
        end, function()
          self:_reload_reviews()
        end)
      end })
    elseif a == "merge" then
      local squash, delete = self:_merge_options()
      table.insert(items, {
        key = "m", label = ("Merge%s%s"):format(squash and " (squash)" or "", delete and ", delete the source branch" or ""),
        confirm = ("Merge %s into %s?"):format(ref, mr.target_branch or "the target branch"),
        run = function()
          self:_action("merge", "Merging…", "Merged", function()
            return gg.merge_requests.merge(vim.tbl_extend("force", self:_args(), {
              squash = squash,
              should_remove_source_branch = delete,
            }))
          end, take)
        end,
      })
    elseif a == "ready" or a == "draft" then
      local draft = a == "draft"
      table.insert(items, { key = draft and "d" or "r", label = draft and "Mark as draft" or "Mark as ready", run = function()
        self:_action("draft", draft and "Marking as draft…" or "Marking as ready…", draft and "Marked as draft" or "Marked as ready", function()
          return self:_update({ draft = draft })
        end, take)
      end })
    elseif a == "close" then
      table.insert(items, { key = "c", label = "Close", confirm = ("Close %s?"):format(ref), run = function()
        self:_action("state", "Closing…", "Closed", function()
          return self:_update({ state_event = "close" })
        end, take)
      end })
    elseif a == "reopen" then
      table.insert(items, { key = "o", label = "Reopen", run = function()
        self:_action("state", "Reopening…", "Reopened", function()
          return self:_update({ state_event = "reopen" })
        end, take)
      end })
    end
  end
  -- a merge request of the same project (a fork's branch is rebased there)
  if mr.state == "opened" and mr.target_branch and require("gg.ui.git.gitlab").checkout_plan(mr, "origin").track then
    local rebase_item = {
      key = "b", label = ("Rebase locally onto %s"):format(mr.target_branch),
      run = function()
        require("gg.ui.git.gitlab").rebase_locally(mr, self.ctx.host, mr.project or self.project, {
          cwd = self.ctx.root,
          stack = self.ctx.stack,
          cfg = self.ctx.cfg,
          alive = self.h.alive,
        })
      end,
    }
    -- first when GitLab says the merge request needs one
    if mr.detailed_merge_status == "need_rebase" then
      table.insert(items, 1, rebase_item)
    else
      table.insert(items, rebase_item)
    end
  end
  if mr.state == "opened" then
    table.insert(items, {
      key = "k", label = ("Check out locally (%s)"):format(require("gg.ui.git.gitlab").checkout_plan(mr, "origin").branch),
      run = function()
        require("gg.ui.git.gitlab").checkout(mr, self.ctx.host, mr.project or self.project, {
          cwd = self.ctx.root,
          alive = self.h.alive,
        })
      end,
    })
  end
  confirm.menu("Merge request " .. ref, items, self.h:area())
end

-- the pipelines table in the Pipelines tab
---@private
function View:_mount_pipelines()
  local h = self.h
  local tab = "pipelines"
  local ctrl
  local list = list_buffer.new({
    buf = h:buf(tab),
    win = h.content_float.win,
    on_select = function(lnum)
      if ctrl and h.active == tab then
        ctrl:on_select(lnum)
      end
    end,
    cursor_col = function(lnum)
      local r = ctrl and ctrl.rendered
      local row = r and r.rows[lnum]
      return row and row.mark_col or 0
    end,
  })
  list:attach_navigation()
  ctrl = pipelines.mount({
    cfg = self.ctx.cfg,
    host = self.ctx.host,
    project = self.project,
    mr_iid = self.iid,
    no_tabs = true, -- one table of every pipeline of the merge request
    surface = {
      list = list,
      active = function()
        return h:visible() and h.active == tab
      end,
      width = function()
        return h:content_width()
      end,
      scope = h.scope,
      store = h.stack.store,
      chrome = function()
        self:_tabs()
      end,
      overlay = function() end,
      counter = function() end,
      ctx = function()
        return self:_ctx()
      end,
      close = function()
        h:close()
      end,
    },
  })
  self.pipelines = ctrl
end

---@private
function View:_on_tab(key)
  if key == "activity" and self.activity.status == "idle" then
    self.activity:load()
  elseif key == "changes" then
    self:_load_conflicts()
  elseif key == "pipelines" then
    self.pipelines:activate()
  end
end

---@private
function View:_ctx()
  return vim.tbl_extend("force", {}, self.ctx, { project = self.mr.project or self.project })
end

-- a request of this view; `done` takes its answer in, then all is redrawn
---@private
function View:_run(name, t, done)
  self.h.scope:run(name, t, function(v, err)
    done(v, err)
    self.h.scope:invalidate()
    if self.on_data then
      self.on_data()
    end
  end)
end

-- load the part `name` ("checks", …) of the view, kept for the next time
-- the merge request is opened
---@private
function View:_part(name, t, map)
  self:_run(name, t, function(v, err)
    self[name] = loadable.of(v, err, map)
    if not err then
      self.ctx.stack.store:remember("merge_request", self.ctx.host, self:_args(), name, self[name])
    end
  end)
end

---@private
function View:_args()
  return { host = self.ctx.host, project = self.project, iid = self.iid }
end

--- (Re)load everything; loaded Activity and Pipelines tabs reload too.
---@param keep? boolean show what is known of the parts until they arrive
function View:load(keep)
  local scope, store = self.h.scope, self.ctx.stack.store
  scope:cancel()
  for _, name in ipairs({ "checks", "reviewers", "stats", "commits" }) do
    self[name] = keep and store:recall("merge_request", self.ctx.host, self:_args(), name) or loadable.loading()
  end
  self.fresh, self.conflicts_of = false, nil
  if not keep then
    self.conflicts = nil
  end
  self:_run("mr", gg.merge_requests.get(self:_args()), function(mr, err)
    if err then
      self.err = err.message or tostring(err)
      return
    end
    self:_take(mr, "full")
    -- they may have changed, whether or not the description did
    self:_load_issues()
  end)
  if not self.me then
    self:_run("me", gg.users.current({ host = self.ctx.host }), function(u)
      self.me = u and u.username or nil
    end)
  end
  self:_reload_reviews()
  self:_part("stats", gg.mr_changes.stats(self:_args()), function(res)
    return res.files or {}
  end)
  self:_part("commits", gg.mr_changes.commits_all(self:_args(), { limit = self.ctx.cfg.limit }), function(res)
    return res.items or {}
  end)
  if self.activity.status ~= "idle" then
    self.activity:load()
  end
  if self.pipelines.status ~= "idle" then
    self.pipelines:load()
  end
  self:render()
end

-- the issues the description closes, per project
---@private
function View:_load_issues()
  local known = self.issues
  self.issues = {}
  for _, r in ipairs(self.refs) do
    self.issues[r.key] = known[r.key] or nil
  end
  local by_project = {}
  for _, r in ipairs(self.refs) do
    local p = r.project or self.mr.project or self.project
    by_project[p] = by_project[p] or {}
    table.insert(by_project[p], r)
  end
  for p, refs in pairs(by_project) do
    local iids = vim.tbl_map(function(r)
      return r.iid
    end, refs)
    self:_run("issues:" .. p, gg.issues.by_iids({ host = self.ctx.host, project = p, iids = iids }), function(list)
      local found = {}
      for _, i in ipairs(list or {}) do
        found[i.iid] = i
      end
      for _, r in ipairs(refs) do
        self.issues[r.key] = found[r.iid] or false
      end
      self.ctx.stack.store:remember("merge_request", self.ctx.host, self:_args(), "issues", self.issues)
    end)
  end
end

---@private
function View:_data()
  return {
    mr = self.mr,
    project = self.project,
    checks = self.checks,
    reviewers = self.reviewers,
    refs = self.refs,
    issues = self.issues,
    now = self.ctx.now and self.ctx.now() or os.time(),
    chip_hl = highlights.chip,
    user_colors = self.ctx.cfg.user_colors,
    me = self.me or self.activity.me,
    pipeline_key = keymap.first(self.h.keys.goto_pipeline) or nil,
    keys = self:_hint_keys(),
    editing = self.h.editing and self.h.editing.id or nil,
    split = self.in_split ~= nil and self.in_split() or false,
  }
end

---@private
function View:_hint_keys()
  local out = {}
  for name, v in pairs(self.h.keys) do
    out[name] = keymap.first(v)
  end
  return out
end

---@private
function View:_tabs()
  local tabs = vim.deepcopy(M.TABS)
  if self.pipelines.status == "ready" then
    tabs[5].count = #self.pipelines.items .. (self.pipelines.next_cursor and "+" or "")
  end
  self.h:set_tabs(tabs)
end

--- Redraw the header, sidebar and the static tabs.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  local data = self:_data()
  local narrow = not h:has_sidebar()
  local body, title = render.header(data, h:header_width(), narrow)
  h:set_header(body, title)
  if not narrow then
    h:set_sidebar(render.sidebar(data, h:sidebar_width()))
  end
  local width = h:content_width()
  local d
  if self.err and not self.full then
    d = doc.new()
    d:text(" " .. self.err, "GitlabDetailError")
  elseif not self.full then
    d = doc.new()
    d:text(" Loading…", "GitlabDetailMuted")
  else
    d = render.description(data, width - 1)
  end
  h:set_content("description", d)
  h:set_content("changes", changes.render({ width = width, status = self.stats.status, files = self.stats.value, error = self.stats.error, conflicts = self.conflicts }))
  h:set_content("commits", commits.render({
    width = width,
    status = self.commits.status,
    commits = self.commits.value,
    error = self.commits.error,
    today = self.ctx.today or date.today(),
    utc_offset = date.utc_offset(),
    user_colors = self.ctx.cfg.user_colors,
  }))
  h:sync_hints(true)
  self:_tabs()
  if self.activity.status ~= "idle" then
    self.activity:render()
  end
  if self.pipelines.status ~= "idle" then
    self.pipelines:render()
  end
end

--- `i` / `<CR>` on an issue card: open the issue.
function View:open_card()
  local info = self.h:current()
  if info and info.kind == "card" then
    local r = info.ref
    local project = r.project or self.mr.project or self.project
    require("gg.ui.detail").issue(vim.tbl_extend("force", {}, self.ctx, { project = project }), info.issue or { iid = r.iid, project = project })
  end
end

--- `i` / `<CR>` on a file in conflict: resolve the conflicts in the local
--- repository, on file `path`.
---@param path string
function View:resolve(path)
  local mr = self.mr
  require("gg.ui.git.gitlab").resolve_conflicts(mr, self.ctx.host, mr.project or self.project, {
    path = path,
    cwd = self.ctx.root,
    stack = self.ctx.stack,
    cfg = self.ctx.cfg,
    area = self.h:area(),
  })
end

--- `gd`: open the review (the diff with its threads); `<CR>` on a file of
--- the Changes tab: of that file alone.
---@param path? string the one file to show (nil: every file)
function View:review(path)
  require("gg.ui.detail").review(self:_ctx(), self.mr, { path = path, only = path ~= nil })
end

--- `gp`: open the newest pipeline of this merge request.
function View:goto_pipeline()
  local loaded = self.pipelines.items
  if loaded and loaded[1] then
    return require("gg.ui.detail").pipeline(self:_ctx(), loaded[1])
  end
  local latest = gg.pipelines.list({ host = self.ctx.host, project = self.project, mr_iid = self.iid }, { per_page = 1 })
  self.h.scope:run("latest", latest, function(page, err)
    if not self.h:visible() then
      return
    end
    local p = page and page.items[1]
    if not p then
      vim.notify(err and ("gg.ui: " .. (err.message or tostring(err))) or "No pipelines", vim.log.levels.INFO)
      return
    end
    require("gg.ui.detail").pipeline(self:_ctx(), p)
  end)
end

return M
