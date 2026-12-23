--- The issues picker: a filter prompt above a table of one project's issues,
--- grouped by milestone, with Open/Closed/All tabs and client-side pages.
---
--- Open and closed issues load in two parallel streams of pages
--- (`gg.issues.list`, see `gg.ui.components.streams`). The table is drawn
--- as soon as the first page arrives and grows while the rest loads; tabs
--- still loading show "…" after their count. Tab, filter and paging then
--- work locally without requests. `R` reloads and keeps the current rows
--- until each stream has finished.
---
--- What every picker view does (selection, redraws, keys) is
--- `gg.ui.runtime.list_view`; here is what only the issues have.
local gg = require("gg.gitlab")
local date = require("gg.ui.lib.date")
local detail = require("gg.ui.detail")
local highlights = require("gg.ui.highlights")
local keymap = require("gg.ui.lib.keymap")
local list_view = require("gg.ui.runtime.list_view")
local model = require("gg.ui.issues.model")
local paginate = require("gg.ui.issues.paginate")
local render = require("gg.ui.issues.render")

local M = {}

---@class gg.ui.IssuesViewOpts : gg.ui.OpenOpts
---@field today? gg.ui.Date for tests; default: the local date

---@class gg.ui.IssuesView : gg.ui.ListView
---@field items gg.Issue[]|nil every loaded issue (both states)
---@field model gg.ui.IssueModel|nil
---@field today gg.ui.Date|nil
local View = list_view.define({
  name = "issues",
  noun = "Issues",
  kind = "issue",
  reload_on = { "issue", "milestone" },
  row = "issue",
  states = { "opened", "closed" },
  tabs = model.TABS,
  actions = {
    {
      key = "inspect_milestone",
      desc = "Inspect milestone",
      -- like the Milestone column: only when some loaded issue has a milestone
      hint = function(v)
        return v.model and v.model.has_milestones and "Milestone" or nil
      end,
      run = function(v)
        v:inspect_milestone()
      end,
    },
    {
      key = "inspect_issue",
      desc = "Inspect issue",
      hint = "Issue",
      run = function(v)
        v:inspect_issue()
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
      key = "create",
      desc = "Create issue",
      hint = "Create Issue",
      when = function(v)
        return v.project
      end,
      run = function(v)
        v:create_issue()
      end,
    },
    {
      key = "create_milestone",
      desc = "Create milestone",
      hint = "Create Milestone",
      when = function(v)
        return v.project
      end,
      run = function(v)
        require("gg.ui.create").milestone(v.surface.ctx())
      end,
    },
    {
      key = "next_milestone",
      desc = "Next milestone",
      run = function(v)
        v:jump_milestone(1)
      end,
    },
    {
      key = "prev_milestone",
      desc = "Previous milestone",
      run = function(v)
        v:jump_milestone(-1)
      end,
    },
  },
})

--- Create the issues view inside an open picker (not activated).
---@param shell gg.ui.Picker
---@param opts? gg.ui.IssuesViewOpts
---@return gg.ui.IssuesView
function M.attach(shell, opts)
  return list_view.attach(View, shell, { today = opts and opts.today })
end

--- Open a picker on the issues view.
---@param opts? gg.ui.IssuesViewOpts
---@return gg.ui.IssuesView
function M.open(opts)
  return list_view.open(View, opts, { today = opts and opts.today })
end

--- (Re)load every issue of the project from the API: open and closed issues
--- in two parallel streams, up to `limit` each.
function View:load()
  self:load_streams(function(state, page)
    return gg.issues.list({
      host = self.host,
      project = self.project,
      state = state,
      -- recently updated first: the first pages are the most relevant ones,
      -- and a limit cuts the stalest issues (the table sorts on its own)
      order_by = "updated_at",
      sort = "desc",
    }, page)
  end)
end

--- The table for the current state.
---@return gg.ui.Rendered
function View:output()
  local mdl
  if self.items and self.status ~= "error" then
    mdl = model.build(self.items, {
      tab = self.tab,
      query = self.query,
      today = self.today or date.today(),
      order = self.cfg.order,
    })
    self.pages = paginate.paginate(mdl.blocks, self.cfg.page_size)
    self.page = paginate.page_of(self.pages, self.selected_id) or self.page
    self.page = math.max(1, math.min(#self.pages, self.page))
  end
  self.model = mdl
  return render.render({
    width = self.surface.width(),
    status = self.status == "idle" and "loading" or self.status,
    pending = (self.status == "ready" and not self.refreshing) and self.pending or nil,
    tab = self.tab,
    model = mdl,
    page = self.pages and self.pages[self.page] or nil,
    error = self.err_msg,
    loaded = self.loaded,
    truncated = self.truncated and self.cfg.limit or nil,
    retry_key = keymap.first(self.keys.refresh) or false,
    label_hl = highlights.label,
  })
end

--- "3 / 12" while the filter is set.
---@return string|nil
function View:counter()
  local m = self.model
  return m and m.filtered and ("%d / %d"):format(m.matching, m.total) or nil
end

--- The cursor mark and row highlight, plus the edge of the milestone block
--- the cursor is in.
---@param lnum integer|nil
function View:overlay(lnum)
  local r = self.rendered
  local row = r and lnum and r.rows[lnum]
  self.surface.overlay(lnum, function(set)
    local block = r.blocks[row.block]
    if block and block.kind == "milestone" then
      for l = block.first, block.last do
        local edge = r.rows[l].edge
        if edge then
          set(l - 1, edge.col, { end_col = edge.end_col, hl_group = "GitlabMilestoneEdgeActive", priority = 5000 })
        end
      end
    end
  end)
end

--- Jump to the next (1) or previous (-1) milestone block on this page.
---@param dir integer
function View:jump_milestone(dir)
  local r = self.rendered
  if not r then
    return
  end
  local row = self:current()
  local i = (row and row.block or (dir > 0 and 0 or #r.blocks + 1)) + dir
  while r.blocks[i] do
    if r.blocks[i].kind == "milestone" then
      self.list:select(r.blocks[i].first)
      return
    end
    i = i + dir
  end
end

--- Open the detail view of the issue under the cursor.
function View:inspect_issue()
  local issue = self:selected()
  if issue then
    detail.issue(self.surface.ctx(), issue)
  end
end

--- Open the detail view of the milestone of the issue under the cursor.
function View:inspect_milestone()
  local issue = self:selected()
  if not issue then
    return
  end
  if not issue.milestone then
    vim.notify("No milestone", vim.log.levels.INFO)
    return
  end
  detail.milestone(self.surface.ctx(), issue.milestone)
end

--- `c`: the new issue popup. Inside a milestone block the issue gets that
--- milestone (set in the background, not shown in the popup).
function View:create_issue()
  local row = self:current()
  local block = row and self.rendered.blocks[row.block]
  local milestone = block and block.kind == "milestone" and row.issue and row.issue.milestone or nil
  require("gg.ui.create").issue(self.surface.ctx(), { milestone_id = milestone and milestone.id or nil })
end

return M
