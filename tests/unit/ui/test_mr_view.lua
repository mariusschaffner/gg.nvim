-- The merge requests view end to end: real windows, fake backend.
local D = require("tests.support.mr_data")
local DI = require("tests.support.ui_data")
local H = require("tests.helpers")
local config = require("gg.ui.config")
local mr_view = require("gg.ui.merge_requests.view")
local eq = MiniTest.expect.equality

local current -- the view under test (its picker is closed after each case)
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify, batch = mr_view.BATCH }
      vim.o.columns, vim.o.lines = 170, 40
    end,
    post_case = function()
      if current then
        current:close()
        current = nil
      end
      vim.notify = saved.notify
      mr_view.BATCH = saved.batch
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      config.setup()
      H.reset()
    end,
  },
})

local function open(cfg, responses)
  local fake = H.fake()
  fake:add(responses or D.all())
  local c = vim.tbl_deep_extend("force", config.get(), cfg or {})
  current = mr_view.open({ host = D.HOST, project = D.PROJECT, config = c })
  return current, fake
end

local function ready(v)
  H.wait_for(function()
    return v.status == "ready" and not v.pending.opened and not v.pending.merged and not v.pending.closed
  end)
  return v
end

-- every visible row has its summary
local function filled(v)
  H.wait_for(function()
    local page = v.pages[v.page]
    for _, mr in ipairs(page.rows) do
      if not v.cache[mr.iid] then
        return false
      end
    end
    return v.queue.running == 0
  end)
  return v
end

local function lines(v)
  return vim.api.nvim_buf_get_lines(v.table_float.buf, 0, -1, false)
end

local function cursor(v)
  return vim.api.nvim_win_get_cursor(v.table_float.win)[1]
end

local function keys(s)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(s, true, false, true), "x", false)
end

local function footer_text(v)
  local f = vim.api.nvim_win_get_config(v.table_float.win).footer
  return table.concat(vim.tbl_map(function(c)
    return c[1]
  end, f))
end

local function summary_requests(fake)
  return vim.tbl_filter(function(r)
    return r.operation == "MergeRequestSummaries"
  end, fake:requests())
end

T["opens, loads three states, rows first, cells fill in later"] = function()
  local v, fake = open(nil, D.all({ delay = 300 }))
  eq(lines(v)[6], "  Loading merge requests…")
  ready(v)
  local states = {}
  for _, rec in ipairs(fake:requests()) do
    if rec.operation == "MergeRequestsListProject" then
      eq({ rec.variables.fullPath, rec.variables.sort, rec.variables.first }, { D.PROJECT, "UPDATED_DESC", 20 })
      states[rec.variables.state] = true
    end
  end
  eq(states, { opened = true, merged = true, closed = true })
  local l = lines(v)
  eq(l[2], "    Open 6     Merged 2     Closed 1     All 9  ")
  eq(vim.startswith(l[6], "  !88   Rotate Terraform state backend credentials"), true)
  -- rows are there, the cells are still placeholders
  eq(l[6]:find("✓", 1, true), nil)
  eq(l[6]:find("·", 1, true) ~= nil, true)
  eq(cursor(v), 6)
  eq(v.selected_id, 88)
  -- chrome
  eq(footer_text(v), " [i] Merge Request • [c] Create Merge Request • [?] Help ")
  eq(vim.api.nvim_win_get_config(v.table_float.win).title[1][1], " Table ")
  local title = table.concat(vim.tbl_map(function(c)
    return c[1]
  end, vim.api.nvim_win_get_config(v.filter_float.win).title))
  eq(title, " [/] Filter Merge Requests ")
  eq(vim.bo[v.table_float.buf].filetype, "gg_ui_merge_requests")
  -- one batch for the six open rows, asked for in page order
  filled(v)
  local reqs = summary_requests(fake)
  eq(#reqs, 1)
  eq(reqs[1].variables.iids, { "88", "87", "86", "85", "84", "83" })
  l = lines(v)
  eq(l[6]:find("✓ ✓ ✓ ▸", 1, true) ~= nil, true)
  eq(l[6]:find("+120   −34", 1, true) ~= nil, true)
  eq(l[8]:find("✓ ✗ ○ ○", 1, true) ~= nil, true)
end

T["filling cells never moves the cursor"] = function()
  local v = ready(open(nil, D.all({ delay = 300 })))
  keys("jj") -- !86
  eq(v.selected_id, 86)
  local before = vim.api.nvim_win_get_cursor(v.table_float.win)
  filled(v)
  eq(vim.api.nvim_win_get_cursor(v.table_float.win), before)
  eq(v.selected_id, 86)
  -- the overlay is still on the selected row
  local marks = vim.api.nvim_buf_get_extmarks(v.table_float.buf, v.shell.ns, 0, -1, { details = true })
  eq(#marks, 2)
  eq(marks[1][2], 7)
end

T["at most four summary requests run at a time"] = function()
  mr_view.BATCH = 1
  local v, fake = open(nil, D.all({ delay = 200 }))
  ready(v)
  H.wait_for(function()
    return v.queue.running == 4
  end)
  eq(v.queue:waiting(), 2)
  filled(v)
  eq(#summary_requests(fake), 6)
end

T["the cache avoids refetching; R asks for the open merge requests again"] = function()
  local v, fake = open()
  filled(ready(v))
  eq(#summary_requests(fake), 1)
  keys("L") -- Merged: its two rows are fetched
  filled(v)
  eq(#summary_requests(fake), 2)
  keys("H") -- back to Open: cached
  H.flush(30)
  eq(#summary_requests(fake), 2)
  v.prompt:set_text("rotate")
  v.prompt:set_text("")
  H.flush(30)
  eq(#summary_requests(fake), 2)
  -- refresh: approvals and threads change without the updated_at, so the
  -- open ones are asked for again; what is cached stays until then
  keys("R")
  ready(v)
  eq(lines(v)[6]:find(" Approved ", 1, true) ~= nil, true)
  H.wait_for(function()
    return #summary_requests(fake) == 3 and next(v.inflight) == nil
  end)
  local asked = summary_requests(fake)[3].variables.iids
  eq(asked, { "88", "87", "86", "85", "84", "83" })
  -- a merged one is not asked for again
  keys("L")
  H.flush(30)
  eq(#summary_requests(fake), 3)
end

T["a refresh of the cells that fails keeps what is shown, and does not loop"] = function()
  local v, fake = open()
  filled(ready(v))
  fake:reset()
  fake:add(D.list_responses(nil, { ["repeat"] = true }))
  fake:add({ ["repeat"] = true, request = { operation = "MergeRequestSummaries" }, response = { status = 500, body = { message = "boom" } } })
  fake:add(D.me_response())
  keys("R")
  ready(v)
  H.wait_for(function()
    return #summary_requests(fake) > 0 and next(v.inflight) == nil
  end)
  H.flush(30)
  eq(#summary_requests(fake), 1)
  eq(lines(v)[6]:find("✓ ✓ ✓ ▸", 1, true) ~= nil, true)
  eq(lines(v)[6]:find(" Approved ", 1, true) ~= nil, true)
end

T["a changed updated_at refetches that merge request"] = function()
  local v, fake = open()
  filled(ready(v))
  local nodes = D.nodes()
  nodes[5].updatedAt = "2026-11-09T00:00:00Z" -- !84 changed (and moves to the top)
  fake:reset()
  fake:add(D.list_responses(nodes, { ["repeat"] = true }))
  fake:add(D.summaries_response(nodes))
  fake:add(D.me_response())
  keys("R")
  ready(v)
  filled(v)
  -- !84 changed: its old cells are not shown for the new version
  eq(v.cache[84].updated_at, "2026-11-09T00:00:00Z")
  local asked = {}
  for _, rec in ipairs(summary_requests(fake)) do
    vim.list_extend(asked, rec.variables.iids)
  end
  eq(vim.tbl_contains(asked, "84"), true)
  eq(vim.startswith(lines(v)[6], "  !84"), true)
end

T["GitLab's 0 / 0 'no stats' falls back to counting the stored diffs"] = function()
  local fake = H.fake()
  fake:add(D.list_responses(nil, { ["repeat"] = true }))
  fake:add(D.summaries_response(nil, { nil_stats = { [85] = true, [84] = true } }))
  fake:add(D.me_response())
  fake:add(D.diffs_response(85))
  fake:add(D.diffs_response(84, { status = 500 }))
  current = mr_view.open({ host = D.HOST, project = D.PROJECT, config = config.get() })
  local v = filled(ready(current))
  H.wait_for(function()
    return not v.cache[85].diff_loading and not v.cache[84].diff_loading
  end)
  eq(v.cache[85].diff, { additions = 3, deletions = 1 })
  local l = lines(v)
  eq(l[9]:find("   +3    −1", 1, true) ~= nil, true) -- !85 from the diffs
  eq(l[9]:find("✓ ✓ ✓ ▸", 1, true) ~= nil, true) -- its pipeline from the summary
  eq(l[10]:find("+0", 1, true), nil) -- !84: the fallback failed, placeholders
  eq(v.cache[84].diff_error, true)
  -- R retries the failed fallback; a cached one is not fetched again
  fake:add(D.diffs_response(84))
  keys("R")
  ready(v)
  H.wait_for(function()
    return v.cache[84] and v.cache[84].diff ~= nil
  end)
  local diffs = vim.tbl_filter(function(r)
    return r.path and r.path:find("/diffs$")
  end, fake:requests())
  eq(#diffs, 3)
end

T["the signed-in user is bold"] = function()
  local v = filled(ready(open()))
  H.wait_for(function()
    return v.me == D.ME
  end)
  local bold = 0
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(v.table_float.buf, v.list.ns, 0, -1, { details = true })) do
    if m[4].hl_group == "GitlabCurrentUser" then
      bold = bold + 1
    end
  end
  eq(bold, 5) -- assignee of !88, !87, !86; reviewer of !85, !84
end

T["i and <CR> open the merge request detail view"] = function()
  local detail = require("gg.ui.detail")
  local real = detail.merge_request
  local got = {}
  detail.merge_request = function(ctx, mr)
    table.insert(got, { mr.iid, ctx.host, ctx.project })
  end
  local ok, err = pcall(function()
    ready(open())
    keys("i")
    keys("j")
    keys("<CR>")
  end)
  detail.merge_request = real
  assert(ok, err)
  eq(got, { { 88, D.HOST, D.PROJECT }, { 87, D.HOST, D.PROJECT } })
end

T["tabs, filter, paging"] = function()
  local v = filled(ready(open({ page_size = 4 })))
  eq(#v.pages, 2)
  eq(footer_text(v), " [i] Merge Request • [P] Page 1/2 • [c] Create Merge Request • [?] Help ")
  keys("P")
  eq(v.page, 2)
  eq(v.selected_id, 84)
  keys("L")
  eq(v.tab, "merged")
  keys("LL")
  eq(v.tab, "all")
  eq(lines(v)[2]:find("All 9", 1, true) ~= nil, true)
  keys("L")
  eq(v.tab, "opened")
  v.prompt:set_text("draft")
  eq(v.model.matching, 1)
  eq(v.selected_id, 87)
  -- no match counter in this view
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(v.filter_float.buf, -1, 0, -1, { details = true })) do
    eq(m[4].virt_text_pos ~= "right_align", true)
  end
end

T["error state with retry, then R reloads"] = function()
  local fake = H.fake()
  fake:add({ request = { operation = "MergeRequestsListProject" }, response = { status = 500, body = { message = "boom" } } })
  fake:add(D.me_response())
  current = mr_view.open({ host = D.HOST, project = D.PROJECT, config = config.get() })
  local v = current
  H.wait_for(function()
    return v.status == "error"
  end)
  eq(vim.startswith(lines(v)[6], "  Failed to load merge requests:"), true)
  eq(lines(v)[7], "  [R] Retry")
  fake:reset():add(D.all())
  keys("R")
  ready(v)
  eq(v.model.counts.all, 9)
end

T["a failed summary request leaves placeholders until R"] = function()
  local fake = H.fake()
  fake:add(D.list_responses(nil, { ["repeat"] = true }))
  fake:add({ request = { operation = "MergeRequestSummaries" }, response = { status = 500, body = { message = "boom" } } })
  fake:add(D.me_response())
  current = mr_view.open({ host = D.HOST, project = D.PROJECT, config = config.get() })
  local v = filled(ready(current))
  eq(v.cache[88].error, true)
  eq(lines(v)[6]:find("✓", 1, true), nil)
  -- re-rendering does not retry
  v.prompt:set_text("x")
  v.prompt:set_text("")
  H.flush(30)
  eq(#summary_requests(fake), 1)
  fake:add(D.summaries_response())
  keys("R")
  ready(v)
  filled(v)
  eq(lines(v)[6]:find("✓", 1, true) ~= nil, true)
end

T["<Tab> cycles issues <-> merge requests in the same windows, keeping each view's state"] = function()
  local fake = H.fake()
  fake:add(DI.responses(nil, { ["repeat"] = true }))
  fake:add(D.all())
  current = require("gg.ui.issues.view").open({ host = D.HOST, project = D.PROJECT, today = DI.TODAY, config = config.get() })
  local issues = current
  H.wait_for(function()
    return issues.status == "ready" and not issues.pending.opened and not issues.pending.closed
  end)
  local win = issues.table_float.win
  keys("L") -- issues: Closed tab
  issues.prompt:set_text("rotate")
  eq(issues.tab, "closed")
  -- no MR request before the view is first shown
  eq(#vim.tbl_filter(function(r)
    return r.operation == "MergeRequestsListProject"
  end, fake:requests()), 0)

  keys("<Tab>")
  local mrs = issues.shell.views.merge_requests
  eq(issues.shell.active, mrs)
  eq(mrs.table_float.win, win) -- same windows
  ready(mrs)
  eq(issues.prompt:text(), "") -- the MR view's own (empty) filter
  local function filter_title()
    return table.concat(vim.tbl_map(function(c)
      return c[1]
    end, vim.api.nvim_win_get_config(issues.filter_float.win).title))
  end
  eq(filter_title(), " [/] Filter Merge Requests ")
  eq(lines(mrs)[2], "    Open 6     Merged 2     Closed 1     All 9  ")
  eq(vim.bo[mrs.table_float.buf].filetype, "gg_ui_merge_requests")
  keys("jj")
  eq(mrs.selected_id, 86)
  -- MR-specific keys are mapped; the issues' milestone jump is not
  eq(vim.fn.maparg("<CR>", "n", false, true).buffer, 1)
  eq(vim.fn.maparg("]m", "n", false, true).buffer, nil)

  keys("<S-Tab>") -- back: merge requests -> issues (<Tab> goes on to pipelines)
  eq(issues.shell.active, issues)
  eq(issues.tab, "closed")
  eq(issues.query, "rotate")
  eq(issues.prompt:text(), "rotate")
  eq(filter_title(), " [/] Filter Issues ")
  eq(vim.bo[issues.table_float.buf].filetype, "gg_ui_issues")
  eq(lines(issues)[2], "    Open 9     Closed 3     All 12  ")
  eq(vim.fn.maparg("]m", "n", false, true).buffer, 1)

  local list_requests = #vim.tbl_filter(function(r)
    return r.operation == "MergeRequestsListProject"
  end, fake:requests())
  keys("<Tab>")
  eq(issues.shell.active, mrs)
  eq(mrs.selected_id, 86)
  eq(lines(mrs)[cursor(mrs)]:find("!86", 1, true) ~= nil, true)
  -- shown again from memory: no new list requests
  eq(#vim.tbl_filter(function(r)
    return r.operation == "MergeRequestsListProject"
  end, fake:requests()), list_requests)
  -- closing cancels both views
  issues:close()
  current = nil
  eq({ issues.closed, mrs.closed }, { true, true })
end

T["gg.ui.open can start on the merge requests view"] = function()
  H.fake():add(D.all())
  current = require("gg.ui").open({ host = D.HOST, project = D.PROJECT, view = "merge_requests" })
  ready(current)
  eq(current.name, "merge_requests")
  eq(current.model.counts.all, 9)
end

return T
