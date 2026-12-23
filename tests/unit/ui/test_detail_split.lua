-- The split detail view: an issue above its merge request. The pure rules
-- that find the partner, the layout, and the screen end to end (real
-- windows, fake backend).
local H = require("tests.helpers")
local X = require("tests.support.detail_data")
local config = require("gg.ui.config")
local date = require("gg.ui.lib.date")
local detail = require("gg.ui.detail")
local layout = require("gg.ui.components.layout")
local resolve = require("gg.ui.detail.split.resolve")
local sel = require("tests.support.select")
local scope = require("gg.ui.runtime.scope")
local stack = require("gg.ui.runtime.stack")
local eq = MiniTest.expect.equality

local s -- the stack under test
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify, utc = date.utc_offset }
      vim.o.columns, vim.o.lines = 170, 50
      date.utc_offset = function()
        return 0
      end
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      vim.notify = saved.notify
      date.utc_offset = saved.utc
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      config.setup()
      H.reset()
    end,
  },
})

-- pure ----------------------------------------------------------------------

local function mr(iid, branch, state, extra)
  local m = { iid = iid, source_branch = branch, state = state or "opened", project = "infra/ops", updated_at = "2026-11-01T00:00:00Z" }
  for k, v in pairs(extra or {}) do
    m[k] = v
  end
  return m
end

T["resolve: the issue a branch is named after"] = function()
  eq(resolve.issue_iid("214-rotate-credentials"), 214)
  eq(resolve.issue_iid("7-x"), 7)
  eq(resolve.issue_iid("12-3-stable"), nil) -- a release branch
  eq(resolve.issue_iid("feature/214-x"), nil)
  eq(resolve.issue_iid("214"), nil)
  eq(resolve.issue_iid(nil), nil)
end

T["resolve: the merge request of an issue"] = function()
  local list = {
    mr(1, "214-old", "closed", { updated_at = "2026-12-01T00:00:00Z" }),
    mr(2, "214-new", "merged"),
    mr(3, "214-fork", "opened", { source_project_id = 9, target_project_id = 7 }),
    mr(4, "214-elsewhere", "opened", { project = "other/proj" }),
    mr(5, "feature-x", "opened"),
  }
  -- merged before closed; a fork and another project do not count
  eq(resolve.mr_for_issue(214, "infra/ops", list).iid, 2)
  table.insert(list, mr(6, "214-again", "opened"))
  eq(resolve.mr_for_issue(214, "INFRA/ops", list).iid, 6) -- paths ignore case
  eq(resolve.mr_for_issue(215, "infra/ops", list), nil)
end

T["resolve: an issue's partner, loading, found, chosen or none"] = function()
  local base = { iid = 214, project = "infra/ops" }
  local function with(mrs)
    return vim.tbl_extend("force", base, { mrs = mrs })
  end
  eq(resolve.for_issue(with({ status = "loading" })).status, "loading")
  eq(resolve.for_issue(with(nil)).status, "loading")
  eq(resolve.for_issue(with({ status = "error", error = "x" })).status, "none")
  eq(resolve.for_issue(with({ status = "ready", value = {} })).status, "none")
  local found = resolve.for_issue(with({ status = "ready", value = { mr(5, "feature-x"), mr(88, "214-rotate") } }))
  eq({ found.status, found.item.iid }, { "found", 88 })
  -- no branch says: every related merge request is a candidate, open first
  local choose = resolve.for_issue(with({ status = "ready", value = { mr(5, "feature-x", "merged"), mr(6, "other", "opened") } }))
  eq(choose.status, "choose")
  eq(vim.tbl_map(function(m)
    return m.iid
  end, choose.candidates), { 6, 5 })
end

T["resolve: a merge request's partner, by branch or from the issues it closes"] = function()
  local refs = { { iid = 214, key = "#214" }, { iid = 9, key = "#9" }, { iid = 3, project = "a/b", key = "a/b#3" } }
  -- the branch says it at once, before the merge request has loaded
  local m = resolve.for_mr({ mr = mr(88, "214-rotate"), project = "infra/ops", full = false, refs = {}, issues = {} })
  eq({ m.status, m.item }, { "found", { iid = 214, project = "infra/ops" } })
  -- not from a fork's branch
  local fork = mr(88, "214-rotate", "opened", { source_project_id = 9, target_project_id = 7 })
  eq(resolve.for_mr({ mr = fork, project = "infra/ops", full = true, refs = {}, issues = {} }).status, "none")
  local other = mr(88, "feature-x")
  eq(resolve.for_mr({ mr = other, project = "infra/ops", full = false, refs = refs, issues = {} }).status, "loading")
  eq(resolve.for_mr({ mr = other, project = "infra/ops", full = true, refs = refs, issues = { ["#214"] = { title = "A" } } }).status, "loading")
  local c = resolve.for_mr({
    mr = other,
    project = "infra/ops",
    full = true,
    refs = refs,
    issues = { ["#214"] = { title = "A", state = "opened" }, ["#9"] = false, ["a/b#3"] = { title = "C", state = "closed" } },
  })
  eq(c, {
    status = "choose",
    candidates = {
      { iid = 214, project = "infra/ops", title = "A", state = "opened" },
      { iid = 3, project = "a/b", title = "C", state = "closed" },
    },
  })
  eq(resolve.for_mr({ mr = other, project = "infra/ops", full = true, refs = {}, issues = {} }).status, "none")
end

T["resolve: picker labels"] = function()
  eq(resolve.label("merge_request", { iid = 88, title = "Rotate", state = "merged" }), "!88 Rotate (merged)")
  eq(resolve.label("issue", { iid = 214, title = "Rotate", state = "opened" }), "#214 Rotate")
end

T["layout: two halves of the editor, or none when it is too low"] = function()
  local up, low = layout.halves({ columns = 120, lines = 51 })
  eq(up, { row = 0, col = 0, columns = 120, lines = 26 })
  eq(low, { row = 26, col = 0, columns = 120, lines = 25 })
  eq({ layout.halves({ columns = 120, lines = layout.HALVES_MIN - 1 }) }, {})
  eq(layout.offset({ a = { row = 1, col = 2, width = 3, height = 4 } }, 10, 0), { a = { row = 11, col = 2, width = 3, height = 4 } })
end

T["stack: every screen but the one that made the change hears of it"] = function()
  local st = stack.new()
  local heard = {}
  local fake_group = {
    hide = function() end,
    show = function() end,
    close = function() end,
    on_close = function() end,
  }
  local function screen(name)
    local sc = scope.new()
    st.store:subscribe(sc, {
      on_change = function(kinds)
        table.insert(heard, { name, kinds })
      end,
    })
    st:adopt({ group = fake_group, scope = sc })
    return sc
  end
  local below, half, top = screen("below"), scope.new(), screen("top")
  below:suspend()
  -- one half of the top screen made the change: the other half hears it now,
  -- the covered screen when it is shown again
  st:changed("issue", half)
  eq(heard, { { "top", { issue = true } } })
  -- the top screen itself did
  st:changed("milestone")
  eq(#heard, 1)
  below:resume()
  eq(heard[2], { "below", { issue = true, milestone = true } })
  eq(top.closed, false)
end

-- the screen ----------------------------------------------------------------

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function ctx()
  return {
    stack = s,
    cfg = config.get(),
    host = X.HOST,
    project = X.PROJECT,
    today = X.TODAY,
    now = function()
      return date.parse_time(X.NOW)
    end,
  }
end

-- the issue's responses with `mrs` related, and everything !88 loads
local function responses(mrs, mr_over)
  local out = X.issue_responses({ mrs = mrs })
  vim.list_extend(out, X.mr_responses())
  if mr_over then
    out[#X.issue_responses() + 1] = X.mr_get(mr_over)
  end
  -- the split may load the issue a second time (the merge request's half)
  vim.list_extend(out, X.issue_responses({ mrs = mrs }))
  return out
end

local function open_issue(mrs)
  local fake = H.fake()
  fake:add(responses(mrs))
  s = stack.new()
  detail.issue(ctx(), { iid = 214, title = "Rotate Terraform state backend credentials", state = "opened" })
  return s:top()
end

-- the detail views on the screen: filetype of the content buffer -> its float
local function views()
  local out = {}
  for _, g in ipairs(s:top().group.groups) do
    local c = g.members.content
    out[vim.bo[c.buf].filetype:gsub("^gg_ui_detail_", "")] = c
  end
  return out
end

local function count()
  return #s:top().group.groups
end

local function row(f)
  return vim.api.nvim_win_get_position(f.win)[1]
end

T["issue: its merge request (branch named after it) opens below; gS toggles"] = function()
  open_issue()
  H.wait_for(function()
    return count() == 2
  end)
  local v = views()
  eq(row(v.issue) < row(v.merge_request), true)
  -- the focus stays in the issue
  eq(vim.api.nvim_get_current_win(), v.issue.win)
  -- the merge request's half shows !88
  H.wait_for(function()
    local hd = vim.api.nvim_buf_get_lines(s:top().group.groups[2].members.header.buf, 0, -1, false)
    return table.concat(hd, "\n"):find("!88", 1, true) ~= nil
  end)
  -- the halves share the editor: the issue's header starts at the top, the
  -- merge request's below the middle
  eq(row(s:top().group.groups[1].members.header), 0)
  eq(row(s:top().group.groups[2].members.header), 25)
  -- the merge request's header is its title alone: no readiness strip
  local mr_header = s:top().group.groups[2].members.header
  H.flush(100)
  local hd = vim.api.nvim_buf_get_lines(mr_header.buf, 0, -1, false)
  eq(#hd, 3)
  eq(hd[2]:find("!88", 1, true) ~= nil, true)
  eq(vim.api.nvim_win_get_height(mr_header.win), 3)
  -- <C-w>w / <C-w>k move between the halves; both stay open
  keys("<C-w>w")
  H.flush(30)
  eq(vim.api.nvim_get_current_win(), v.merge_request.win)
  keys("<C-w>k")
  H.flush(30)
  eq(vim.api.nvim_get_current_win(), v.issue.win)
  keys("<C-w>j")
  H.flush(30)
  eq(vim.api.nvim_get_current_win(), v.merge_request.win)
  eq(count(), 2)
  eq(s:is_closed(), false)
  -- gS from the merge request's half: back to the issue alone, full height
  keys("gS")
  eq(count(), 1)
  eq(vim.api.nvim_get_current_win(), views().issue.win)
  eq(vim.api.nvim_win_get_height(views().issue.win) > 30, true)
  keys("gS")
  H.wait_for(function()
    return count() == 2
  end)
  -- q in either half goes back: here, the last screen, closes all
  keys("q")
  eq(s:is_closed(), true)
end

T["issue: no branch named after it: pick the merge request, <Esc> keeps one view"] = function()
  local mrs = {
    X.rest_mr(88, "Rotate Terraform state backend credentials", "opened", { source_branch = "feature-rotate" }),
    X.rest_mr(90, "Older attempt", "closed", { source_branch = "rotate-old" }),
  }
  open_issue(mrs)
  eq(sel.offered(), { "!88 Rotate Terraform state backend credentials", "!90 Older attempt (closed)" })
  sel.cancel()
  H.flush(50)
  eq(count(), 1)
  eq(s:is_closed(), false)
  -- not asked again by itself; gS asks
  keys("gS")
  sel.choose("!88 Rotate Terraform state backend credentials")
  H.wait_for(function()
    return count() == 2
  end)
  eq(row(views().issue) < row(views().merge_request), true)
end

T["issue: no related merge request: one view; gS says so"] = function()
  open_issue({})
  H.wait_for(function()
    local c = vim.api.nvim_buf_get_lines(views().issue.buf, 0, -1, false)
    return #c > 2 and c[2]:find("Rotate the credentials", 1, true) ~= nil
  end)
  H.flush(30)
  local said
  vim.notify = function(msg)
    said = msg
  end
  keys("gS")
  eq(said, "No linked merge request")
  eq(count(), 1)
end

T["issue: detail_split = false opens one view; gS splits"] = function()
  config.setup({ detail_split = false })
  open_issue()
  H.wait_for(function()
    local c = vim.api.nvim_buf_get_lines(views().issue.buf, 0, -1, false)
    return #c > 2 and c[2]:find("Rotate the credentials", 1, true) ~= nil
  end)
  H.flush(30)
  eq(count(), 1)
  keys("gS")
  H.wait_for(function()
    return count() == 2
  end)
end

T["issue: a screen opened from a half covers both; q brings both back"] = function()
  open_issue()
  H.wait_for(function()
    return count() == 2
  end)
  local split = s:top()
  -- the milestone view's own data is not checked: it may fail to load
  keys("gm")
  H.wait_for(function()
    return s:top() ~= split
  end)
  eq(split.group:is_hidden(), true)
  keys("q")
  eq(s:top(), split)
  eq(split.group:is_hidden(), false)
  eq(count(), 2)
end

T["merge request: its issue (the branch's) opens above; the focus stays below"] = function()
  local fake = H.fake()
  local out = X.mr_responses()
  out[1] = X.mr_get({ sourceBranch = "214-rotate", sourceProjectId = 7, targetProjectId = 7 })
  vim.list_extend(out, X.issue_responses())
  fake:add(out)
  s = stack.new()
  detail.merge_request(ctx(), { iid = X.MR_IID })
  H.wait_for(function()
    return count() == 2
  end)
  local v = views()
  eq(row(v.issue) < row(v.merge_request), true)
  eq(vim.api.nvim_get_current_win(), v.merge_request.win)
  H.wait_for(function()
    local c = vim.api.nvim_buf_get_lines(v.issue.buf, 0, -1, false)
    return #c > 2 and c[2]:find("Rotate the credentials", 1, true) ~= nil
  end)
  -- sharing the screen, its header has no readiness strip
  H.flush(100)
  local function header_text()
    return table.concat(vim.api.nvim_buf_get_lines(s:top().group.members.header.buf, 0, -1, false), "\n")
  end
  eq(#vim.api.nvim_buf_get_lines(s:top().group.members.header.buf, 0, -1, false), 3)
  -- gS: the merge request alone again, over the whole editor, with its strip
  keys("gS")
  eq(count(), 1)
  eq(row(s:top().group.members.header), 0)
  H.wait_for(function()
    return header_text():find("No conflicts", 1, true) ~= nil
  end)
end

T["merge request: no branch: pick among the issues it closes"] = function()
  local fake = H.fake()
  local out = X.mr_responses() -- a fork's branch: the branch says nothing
  vim.list_extend(out, X.issue_responses())
  fake:add(out)
  s = stack.new()
  detail.merge_request(ctx(), { iid = X.MR_IID })
  local offered = sel.offered()
  eq(#offered, 2)
  eq(vim.startswith(offered[1], "#214 "), true)
  eq(vim.startswith(offered[2], "#211 "), true)
  sel.choose(offered[1])
  H.wait_for(function()
    return count() == 2
  end)
  eq(row(views().issue) < row(views().merge_request), true)
end

return T
