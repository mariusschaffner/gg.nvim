--- The split detail view: an issue and its merge request on one screen, the
--- issue above, the merge request below.
---
--- Opening an issue or a merge request opens its detail view over the whole
--- editor, as before, and looks for its partner (`gg.ui.detail.split.resolve`):
--- the merge request whose source branch is named after the issue, or the
--- issue the merge request's branch is named after. When there is one, the
--- screen splits and the partner's view opens in the other half. When no
--- branch says, the user picks among the candidates (the merge requests
--- related to the issue, the issues the merge request closes); `<Esc>`
--- keeps the single view. Without candidates the view stays single.
---
--- `gS` (keymap `toggle_detail_split`) closes the partner's half or opens
--- it again (asking again when nothing was picked); `<C-w>w` / `<C-w>j` /
--- `<C-w>k` (`focus_detail_split`) move to the other half. Option `detail_split =
--- false` starts every view single; `gS` still splits it.
---
--- Both halves are full detail views: their own keys, tabs and edits; the
--- merge request's header is its title alone (no readiness strip). `q`
--- in either goes back to the screen below, and what either opens is
--- stacked over both. A change made in one half (the one with the focus)
--- reloads the other.
local confirm = require("gg.ui.components.confirm")
local picker = require("gg.ui.components.picker")
local group_set = require("gg.ui.components.group_set")
local layout = require("gg.ui.components.layout")
local resolve = require("gg.ui.detail.split.resolve")

local M = {}

local MODULES = {
  issue = "gg.ui.detail.issue.view",
  merge_request = "gg.ui.detail.merge_request.view",
}

local OTHER = { issue = "merge_request", merge_request = "issue" }

local NAMES = { issue = "issue", merge_request = "merge request" }

---@class gg.ui.DetailViewOpts
---@field area? fun(): gg.ui.Area the part of the editor the view takes
---@field on_data? fun() some of the view's data arrived (after it redrew)
---@field in_split? fun(): boolean the view shares the screen (a merge request's header drops its readiness strip)

---@class gg.ui.SplitDetail
---@field ctx gg.ui.DetailCtx
---@field kind "issue"|"merge_request" the view that was opened
---@field primary gg.ui.IssueDetail|gg.ui.MrDetail
---@field partner gg.ui.IssueDetail|gg.ui.MrDetail|nil the other half, while shown
---@field split boolean the editor is cut in two (set just before the partner opens)
---@field item table|nil the partner, once known (found or picked)
---@field dismissed boolean the pick was cancelled
---@field asked boolean the pick was offered
---@field want boolean the split is wanted (option, then `gS`)
---@field group gg.ui.GroupSet
---@field screen gg.ui.Screen
local View = {}
View.__index = View

--- Open the detail view of an issue or a merge request, split with its
--- partner when there is one (called through `gg.ui.detail`).
---@param ctx gg.ui.DetailCtx
---@param kind "issue"|"merge_request"
---@param item table
---@return gg.ui.SplitDetail
function M.open(ctx, kind, item)
  local self = setmetatable({
    ctx = ctx,
    kind = kind,
    dismissed = false,
    asked = false,
    split = false,
    want = ctx.cfg.detail_split ~= false,
  }, View)
  self.primary = require(MODULES[kind]).open(ctx, item, {
    area = function()
      return self:_area(kind)
    end,
    in_split = function()
      return self.split
    end,
    on_data = function()
      self:_resolve()
    end,
  })
  self.group = group_set.new(self.primary.h.group)
  self:_map(self.primary)
  local p = self.primary.screen
  self.screen = {
    group = self.group,
    suspend = function()
      self:_each("suspend")
    end,
    resume = function()
      self:_each("resume")
      self:_resolve()
    end,
    teardown = function()
      self:_each("teardown")
    end,
    refresh = function(_, kinds)
      self:_each("refresh", kinds)
    end,
    on_change = function()
      self:_changed()
    end,
  }
  -- the views' own screens are not on the stack: their hooks run from here
  self._screens = { primary = p }
  self:_resolve()
  return self
end

-- call `method` of both halves' own screens
---@private
function View:_each(method, arg)
  for _, which in ipairs({ "primary", "partner" }) do
    local s = self._screens[which]
    if s and s[method] then
      local ok, err = pcall(s[method], s, arg)
      if not ok then
        vim.notify(("gg.ui: %s: %s"):format(method, tostring(err)), vim.log.levels.ERROR)
      end
    end
  end
end

-- the area of the half showing `kind`: the issue above, the merge request
-- below; the whole editor while there is one half
---@private
function View:_area(kind)
  local e = layout.editor()
  local whole = { row = 0, col = 0, columns = e.columns, lines = e.lines }
  if not self.split then
    return whole
  end
  local upper, lower = layout.halves(e)
  if not upper then
    return whole
  end
  return kind == "issue" and upper or lower
end

-- `gS` and `<C-w>w` in a half
---@private
function View:_map(view)
  local keys = view.h.keys
  view.h:map_all(keys.toggle_detail_split, function()
    self:toggle()
  end, "Toggle the split")
  for _, lhs in ipairs(picker.lhs_list(keys.focus_detail_split)) do
    view.h:map_all(lhs, function()
      if not self:focus_other() then
        -- one view: the key does what it does anywhere else
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(lhs, true, false, true), "n", false)
      end
    end, "The other half")
  end
end

--- `<C-w>w`: move to the other half's content. False without a split.
---@return boolean
function View:focus_other()
  local partner = self.partner
  if not partner then
    return false
  end
  local in_partner = partner.h.group:name_of(vim.api.nvim_get_current_win()) ~= nil
  local to = in_partner and self.primary or partner
  to.h.group:focus("content")
  return true
end

-- something changed on GitLab while the split is on top: the half with the
-- focus made the change (and shows it), the other one reloads
---@private
function View:_changed()
  local view = self.partner
  if not view then
    return
  end
  local cur = vim.api.nvim_get_current_win()
  local other = view.h.group:name_of(cur) and self.primary or view
  if not other.h.closed then
    other:load()
  end
end

-- may a pick be offered now? (on top, the focus in this screen, no edit)
---@private
function View:_can_ask()
  if self.group:is_closed() or self.group:is_hidden() or self.ctx.stack:top() ~= self.screen then
    return false
  end
  if self.primary.h.editing or (self.partner and self.partner.h.editing) then
    return false
  end
  local cur = vim.api.nvim_get_current_win()
  for _, g in ipairs(self.group.groups) do
    if g:name_of(cur) then
      return true
    end
  end
  return false
end

-- look for the partner in the primary view's data; split when it is found
-- (or picked) and the split is wanted
---@private
function View:_resolve()
  if self.group:is_closed() or self.dismissed then
    return
  end
  if self.item then
    -- known, but not opened yet (the screen was covered, too little room)
    if self.want and not self.partner then
      self:_open_partner()
    end
    return
  end
  local m = self:_match()
  if m.status == "found" then
    self.item = m.item
    if self.want then
      self:_open_partner()
    end
  elseif m.status == "choose" and self.want and not self.asked and self:_can_ask() then
    self:_choose(m.candidates)
  end
end

---@private
---@return gg.ui.SplitMatch
function View:_match()
  local v = self.primary
  if self.kind == "issue" then
    return resolve.for_issue({ iid = v.iid, project = v.issue.project or v.project, mrs = v.mrs })
  end
  return resolve.for_mr({ mr = v.mr, project = v.project, full = v.full, refs = v.refs, issues = v.issues })
end

-- offer the candidates; `<Esc>`: no split
---@private
function View:_choose(candidates)
  self.asked = true
  local other = OTHER[self.kind]
  confirm.select(candidates, {
    prompt = ("%s for the split"):format(other == "issue" and "Issue" or "Merge request"),
    format_item = function(c)
      return resolve.label(other, c)
    end,
  }, function(c)
    if self.group:is_closed() then
      return
    end
    if not c then
      self.dismissed = true
      return
    end
    self.item = c
    self.dismissed = false
    self:_open_partner()
  end)
end

-- open the partner's view in the other half; the focus stays where it is
---@private
function View:_open_partner(explicit)
  if self.partner or not self.item or self.group:is_closed() then
    return
  end
  if not layout.halves(layout.editor()) then
    if explicit then
      vim.notify("gg.ui: not enough room to split", vim.log.levels.INFO)
    end
    return
  end
  if self.group:is_hidden() then
    return -- on top again: `resume` resolves again
  end
  local other = OTHER[self.kind]
  local item = self.item
  local cur = vim.api.nvim_get_current_win()
  local ctx = vim.tbl_extend("force", {}, self.ctx, { project = item.project or self.ctx.project })
  -- the halves' areas follow `self.split`: set it before the windows open
  self.split = true
  self.primary.h:relayout()
  local ok, view = pcall(require(MODULES[other]).open, ctx, item, {
    area = function()
      return self:_area(other)
    end,
    in_split = function()
      return self.split
    end,
  })
  if not ok then
    self.split = false
    self.primary.h:relayout()
    vim.notify("gg.ui: " .. tostring(view), vim.log.levels.ERROR)
    return
  end
  self.partner = view
  self._screens.partner = view.screen
  self.group:add(view.h.group)
  self:_map(view)
  if vim.api.nvim_win_is_valid(cur) then
    vim.api.nvim_set_current_win(cur)
  end
end

-- close the partner's half; the primary view takes the whole editor
---@private
function View:_close_partner()
  local view = self.partner
  if not view then
    return
  end
  local in_partner = view.h.group:name_of(vim.api.nvim_get_current_win()) ~= nil
  local s = self._screens.partner
  self.partner, self._screens.partner, self.split = nil, nil, false
  self.group:remove(view.h.group)
  if s and s.teardown then
    pcall(s.teardown, s)
  end
  self.primary.h:relayout()
  if in_partner then
    self.primary.h.group:focus("content")
  end
end

--- `gS`: close the partner's half, or open it (look for it, or pick it).
function View:toggle()
  if self.partner then
    self.want = false
    return self:_close_partner()
  end
  self.want = true
  if self.item then
    return self:_open_partner(true)
  end
  local m = self:_match()
  local other = NAMES[OTHER[self.kind]]
  if m.status == "loading" then
    vim.notify(("Still looking for the linked %s"):format(other), vim.log.levels.INFO)
  elseif m.status == "none" then
    vim.notify(("No linked %s"):format(other), vim.log.levels.INFO)
  elseif m.status == "found" then
    self.item = m.item
    self:_open_partner(true)
  else
    self.dismissed = false
    self:_choose(m.candidates)
  end
end

return M
