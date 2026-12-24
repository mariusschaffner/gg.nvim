-- The merge request detail view: readiness, closing refs, changes,
-- commits, the strip (pure), and the view end to end.
local H = require("tests.helpers")
local X = require("tests.support.detail_data")
local changes = require("gg.ui.detail.merge_request.changes")
local closing_refs = require("gg.ui.detail.merge_request.closing_refs")
local commits = require("gg.ui.detail.merge_request.commits")
local config = require("gg.ui.config")
local date = require("gg.ui.lib.date")
local detail = require("gg.ui.detail")
local readiness = require("gg.ui.detail.merge_request.readiness")
local stack = require("gg.ui.runtime.stack")
local strip = require("gg.ui.lib.strip")
local text = require("gg.ui.lib.text")
local eq = MiniTest.expect.equality

local s
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      -- the single views; the split is tested in test_detail_split.lua
      require("gg.ui.config").setup({ detail_split = false })
      saved = { columns = vim.o.columns, lines = vim.o.lines, utc = date.utc_offset }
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
      date.utc_offset = saved.utc
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      config.setup()
      H.reset()
    end,
  },
})

local function footer_of(win)
  return table.concat(vim.tbl_map(function(c)
    return c[1]
  end, vim.api.nvim_win_get_config(win).footer or {}))
end

local function gate_states(r)
  return vim.tbl_map(function(g)
    return g.key .. ":" .. g.state
  end, r.gates)
end

local mr = { state = "opened", target_branch = "main", draft = false }
local reviewer = function(name, state, approved, role)
  return { user = { username = name }, review_state = state, approved = approved or false, role = role or "reviewer" }
end

T["readiness: gates and the blocking one"] = function()
  local r = readiness.compute({
    mr = mr,
    checks = { detailed_merge_status = "ci_must_pass", head_pipeline_status = "running", resolvable_discussions = 2, resolved_discussions = 2, discussions_resolved = true },
    reviewers = { reviewer("ann", "unreviewed") },
  })
  eq(gate_states(r), { "pipeline:pending", "conflicts:passed", "review:pending", "threads:passed" })
  eq(r.blocking, "pipeline")
  eq(r.merge, { state = "blocked", label = "Merge into main" })
  eq(r.gates[3].label, "Review · ann")
  -- changes requested, conflicts, unresolved threads, draft
  r = readiness.compute({
    mr = { state = "opened", target_branch = "main", draft = true },
    checks = { detailed_merge_status = "discussions_not_resolved", has_conflicts = true, resolvable_discussions = 3, resolved_discussions = 1, discussions_resolved = false },
    reviewers = { reviewer("ann", "requested_changes"), reviewer("bob", "approved", true) },
  })
  eq(gate_states(r), { "conflicts:failed", "review:failed", "threads:failed", "draft:failed" })
  eq(r.blocking, "threads")
  eq(r.gates[1].label, "Conflicts with main")
  eq(r.gates[2].label, "Changes requested · ann")
  eq(r.gates[3].label, "2 unresolved threads")
  -- mergeable
  r = readiness.compute({
    mr = mr,
    checks = { detailed_merge_status = "mergeable", head_pipeline_status = "success", approved = true },
    reviewers = { reviewer("ann", "approved", true) },
  })
  eq(r.merge, { state = "ready", label = "Ready to merge" })
  eq(r.blocking, nil)
  eq(r.gates[3].label, "Approved · ann")
  -- blocked by something that is not a gate
  r = readiness.compute({ mr = mr, checks = { detailed_merge_status = "need_rebase" } })
  eq(r.merge.reason, "needs rebase")
  -- merged: green with neutral labels
  r = readiness.compute({ mr = { state = "merged", target_branch = "main" }, checks = { head_pipeline_status = "failed" } })
  eq(gate_states(r), { "pipeline:passed", "conflicts:passed" })
  eq({ r.gates[1].label, r.merge.label }, { "", "Merged into main" }) -- the hint names the pipeline
end

T["readiness nodes and the strip"] = function()
  local r = readiness.compute({ mr = mr, checks = { detailed_merge_status = "not_approved", head_pipeline_status = "success" }, reviewers = { reviewer("ann", "unreviewed") } })
  local nodes = readiness.nodes(r, { pipeline_key = "gp" })
  eq(#nodes, 4)
  local d = strip.render(nodes, 120)
  eq(#d.lines, 3)
  eq(vim.startswith(d.lines[1], " (✓)━"), true)
  eq(vim.endswith(d.lines[1], "(⇣)"), true)
  eq(text.width(d.lines[1]), 121)
  eq(vim.startswith(d.lines[2], " Pipeline passed"), true)
  eq(vim.endswith(d.lines[2], "Merge into main"), true)
  eq(d.lines[3]:find("[gp] pipeline", 1, true) ~= nil, true)
  eq(d.lines[3]:find("waiting for approval", 1, true) ~= nil, true)
  eq(vim.endswith(d.lines[3], "blocked"), true)
  local compact = table.concat(vim.tbl_map(function(sg)
    return sg[1]
  end, strip.compact(nodes, "blocked")))
  eq(compact, "✓ pipeline · ✓ no conflicts · ◷ review · ⇣ merge · blocked")
end

T["closing refs"] = function()
  local refs = closing_refs.parse(table.concat({
    "Closes #12",
    "fixes: group/sub/proj#3 and #4, #5",
    "Resolves issue #12",
    "mentions #99 only",
    "```",
    "closes #77",
    "```",
    "Implemented #6",
  }, string.char(10)))
  eq(vim.tbl_map(function(r)
    return r.key .. "@" .. r.line
  end, refs), { "#12@1", "group/sub/proj#3@2", "#4@2", "#5@2", "#6@8" })
  eq(refs[2].project, "group/sub/proj")
end

T["changes: bars, paths, table"] = function()
  eq({ changes.bar_cells(100, 30, 130) }, { 8, 2 })
  eq({ changes.bar_cells(20, 4, 130) }, { 1, 1 })
  eq({ changes.bar_cells(1, 0, 1000) }, { 1, 0 })
  eq({ changes.bar_cells(0, 0, 10) }, { 0, 0 })
  eq({ changes.split_path("a/b/c.lua", 20) }, { "a/b/", "c.lua" })
  eq({ changes.split_path("roles/webaccess/tasks/main.yml", 20) }, { "…/tasks/", "main.yml" })
  eq({ changes.split_path("averyveryverylongfilename.lua", 10) }, { "", "averyvery…" })
  local d = changes.render({ width = 60, status = "ready", files = { { path = "a.lua", additions = 3, deletions = 1 } } })
  eq(#d.lines, 4)
  eq(vim.endswith(d.lines[2], "+3     −1  ■■■■■■■■■■"), true)
  eq(vim.startswith(d.lines[4], "   1 file changed"), true)
  eq(changes.render({ width = 60, status = "ready", files = {} }).lines, { " No changes." })
end

T["changes: the files in conflict"] = function()
  local files = { { path = "roles/web/tasks/main.yml", additions = 3, deletions = 1 }, { path = "b.lua", additions = 1, deletions = 0 } }
  local function render(conflicts, width)
    return changes.render({ width = width or 80, status = "ready", files = files, conflicts = conflicts })
  end
  local d = render({ status = "ready", value = { ["roles/web/tasks/main.yml"] = "both_modified" } })
  eq(vim.startswith(d.lines[2], "   roles/web/tasks/main.yml  Conflict  "), true)
  eq({ d.rows[2].conflict, d.rows[3].conflict }, { "both_modified", nil })
  eq(vim.startswith(d.lines[5], "   2 files changed · 1 in conflict "), true)
  -- the numbers stay where they are, also when the path has to shrink
  local plain = render(nil)
  eq(text.width(d.lines[2]), text.width(plain.lines[2]))
  eq(vim.startswith(plain.lines[5], "   2 files changed  "), true)
  local narrow = render({ status = "ready", value = { ["roles/web/tasks/main.yml"] = "both_modified" } }, 60)
  eq(narrow.lines[2]:find("main.yml  Conflict ", 1, true) ~= nil, true)
  eq(text.width(narrow.lines[2]), text.width(narrow.lines[3]))
  eq(render({ status = "loading" }).lines[5]:find("looking for the conflicts…", 1, true) ~= nil, true)
  eq(render({ status = "error", error = "no clone" }, 120).lines[5]:find("conflicts in unknown files: no clone", 1, true) ~= nil, true)
end

T["commits: parse, render, separators"] = function()
  eq(commits.parse("feat(ui): add things"), { type = "feat", scope = "ui", breaking = false, subject = "add things" })
  eq(commits.parse("fix!: urgent"), { type = "fix", breaking = true, subject = "urgent" })
  eq(commits.parse("Merge branch 'feature-x' into 'main'"), { type = "merge", subject = "feature-x → main", breaking = false })
  eq(commits.parse("plain title"), { subject = "plain title", breaking = false })
  local list = {
    { sha = "a1", short_sha = "a1a1a1a1", title = "feat: one", authored_date = "2026-11-10T08:00:00Z", author = { username = "ann", name = "Ann" } },
    { sha = "b2", short_sha = "b2b2b2b2", title = "fix: two", authored_date = "2026-11-09T08:00:00Z", author_name = "Bob" },
    { sha = "c3", short_sha = "c3c3c3c3", title = "feat: three", authored_date = "2026-11-09T07:00:00Z" },
  }
  local d = commits.render({ width = 60, status = "ready", commits = list, today = X.TODAY, utc_offset = 0 })
  eq(vim.startswith(d.lines[1], "──── TODAY · 10.11.2026 ─"), true)
  eq(vim.startswith(d.lines[2], " ○   feat "), true)
  eq(vim.endswith(d.lines[2], "08:00  Ann  a1a1a1a1"), true)
  eq(d.lines[3], " │   one")
  eq(d.lines[4], "") -- no rule before the next day
  eq(vim.startswith(d.lines[5], "──── YESTERDAY · 09.11.2026"), true)
  eq(d.lines[7], " │   two")
  -- a rule between commits of a day; the graph line runs through it
  eq(d.lines[8], " │") -- an empty line, only the graph line runs through it
  eq(d.rows[8], { kind = "gap" })
  eq(vim.startswith(d.lines[9], " ○   feat "), true)
  eq(d.lines[10], " │   three")
  eq(#d.lines, 10)
end

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function open(responses)
  local fake = H.fake()
  fake:add(responses or X.mr_responses())
  s = stack.new()
  detail.merge_request({
    stack = s,
    cfg = config.get(),
    host = X.HOST,
    project = X.PROJECT,
    today = X.TODAY,
    now = function()
      return date.parse_time(X.NOW)
    end,
  }, { iid = X.MR_IID })
  local g = s:top().group
  H.wait_for(function()
    local c = lines(g.members.content.buf)
    local hd = lines(g.members.header.buf)
    return #c > 4 and c[5]:find("#214", 1, true) ~= nil and hd[4] ~= nil and hd[4]:find("(✓)", 1, true) ~= nil
  end)
  return g, fake
end

T["view: header strip, sidebar, description cards"] = function()
  local g = open()
  local hl = lines(g.members.header.buf)
  eq(hl[1], "")
  eq(vim.startswith(hl[2], "  ● Merged  Rotate Terraform state backend credentials !88"), true)
  eq(hl[5]:find("Pipeline", 1, true), nil) -- only the hint below says pipeline
  eq(hl[6]:find("[gp] pipeline", 1, true) ~= nil, true)
  eq(vim.endswith(hl[5], "Merged into main"), true)
  eq(hl[#hl], "")
  local side = table.concat(lines(g.members.sidebar.buf), "\n")
  eq(side:find("⎇ 8568-share-local-config", 1, true) ~= nil, true)
  eq(side:find("(T1) user-1         ✓ approved", 1, true) ~= nil, true)
  eq(side:find("● Close #214", 1, true) ~= nil, true)
  local c = lines(g.members.content.buf)
  eq(c[1], "")
  eq(c[4], " Closes #214 and #211")
  eq(vim.startswith(c[5], "  ● #214  Rotate Terraform state backend credentials"), true)
  eq(vim.endswith(c[5], "WF:Review "), true)
  eq(vim.startswith(c[6], "  ● #211  WinRM over HTTPS"), true)
  -- a merged merge request cannot be edited: no [i] Edit, no field keys
  eq(footer_of(g.members.content.win), " [e] Edit… • [a] Actions… • [?] Help ")
  eq(side:find("[ea]", 1, true), nil)
  eq(side:find("[el]", 1, true) ~= nil, true) -- labels and milestone stay editable
  -- <CR> on a card opens the issue
  local got
  local real = detail.issue
  detail.issue = function(ctx, issue)
    got = { issue.iid, ctx.project }
  end
  vim.api.nvim_win_set_cursor(g.members.content.win, { 6, 0 })
  local notify = vim.notify
  vim.notify = function() end
  local ok, err = pcall(keys, "i") -- `i` is the edit key here, not open
  vim.notify = notify
  assert(ok, err)
  eq(got, nil)
  ok, err = pcall(keys, "<CR>")
  detail.issue = real
  assert(ok, err)
  eq(got, { 211, X.PROJECT })
end

T["view: Changes, Commits, Activity tabs"] = function()
  local g = open()
  local win = g.members.content.win
  keys("<Tab>")
  H.wait_for(function()
    return (lines(vim.api.nvim_win_get_buf(win))[2] or ""):find("04.03.2018", 1, true) ~= nil
  end)
  local a = lines(vim.api.nvim_win_get_buf(win))
  eq(a[7]:find("⎇ package.json:27  ✓ resolved thread", 1, true) ~= nil, true)
  -- the activity shows its own keys; the footer only what every tab has
  eq(footer_of(win), " [e] Edit… • [a] Actions… • [?] Help ")
  keys("<Tab>")
  local c = lines(vim.api.nvim_win_get_buf(win))
  eq(c[3]:find("internal/commands/mr/view.go", 1, true) ~= nil, true)
  eq(vim.startswith(c[6], "   2 files changed"), true)
  local cfoot = table.concat(vim.tbl_map(function(ch)
    return ch[1]
  end, vim.api.nvim_win_get_config(win).footer))
  eq(cfoot, " [i] File • [gd] Review • [e] Edit… • [a] Actions… • [?] Help ")
  -- a file opens the review with it alone; gd opens it with every file
  local opened = {}
  local real = detail.review
  detail.review = function(_, mr_, opts)
    table.insert(opened, { mr_.iid, opts.path or false, opts.only == true })
  end
  vim.api.nvim_win_set_cursor(win, { 3, 0 })
  local ok, err = pcall(function()
    keys("i")
    keys("gd")
  end)
  detail.review = real
  assert(ok, err)
  eq(opened, { { 88, "internal/commands/mr/view.go", true }, { 88, false, false } })
  keys("<Tab>")
  local m = lines(vim.api.nvim_win_get_buf(win))
  eq(m[4], " │   return false on any stat error, not just missing")
  -- no hints and no type counts under the commits
  eq(footer_of(win), " [e] Edit… • [a] Actions… • [?] Help ")
  local title = table.concat(vim.tbl_map(function(ch)
    return ch[1]
  end, vim.api.nvim_win_get_config(win).title))
  eq(title, " Description · Activity · Changes · Commits · Pipelines ") -- no counts
end

T["view: a file in conflict has a badge and opens the conflicts, the others the review"] = function()
  local gitlab = require("gg.ui.git.gitlab")
  local real = { conflicts = gitlab.conflicts, resolve = gitlab.resolve_conflicts, review = detail.review }
  local asked, opened = {}, {}
  gitlab.conflicts = function(m, host, project)
    table.insert(asked, { m.iid, host, project })
    return require("gg.git").task.resolved({ ["internal/commands/mr/view.go"] = "both_modified" })
  end
  gitlab.resolve_conflicts = function(m, _, _, o)
    table.insert(opened, { "resolve", m.iid, o.path, o.stack == s })
  end
  detail.review = function(_, m, o)
    table.insert(opened, { "review", m.iid, o.path })
  end
  local ok, err = pcall(function()
    local responses = X.open_mr_responses()
    responses[1] = X.mr_get({ state = "opened", mergedAt = vim.NIL, conflicts = true }, { ["repeat"] = true })
    local g = open(responses)
    local win = g.members.content.win
    eq(#asked, 0) -- not before the tab is shown
    keys("<Tab><Tab>")
    H.wait_for(function()
      return (lines(vim.api.nvim_win_get_buf(win))[3] or ""):find("view.go  Conflict ", 1, true) ~= nil
    end)
    eq(asked, { { 88, X.HOST, X.PROJECT } })
    vim.api.nvim_win_set_cursor(win, { 3, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(win) })
    eq(footer_of(win):find("[i] Resolve conflicts", 1, true) ~= nil, true)
    keys("<CR>")
    vim.api.nvim_win_set_cursor(win, { 4, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(win) })
    eq(footer_of(win):find("[i] File", 1, true) ~= nil, true)
    keys("i")
    eq(opened, { { "resolve", 88, "internal/commands/mr/view.go", true }, { "review", 88, "docs/source/mr/view.md" } })
    -- back on the tab: not asked again; a reload asks again
    keys("<Tab><S-Tab>")
    eq(#asked, 1)
    keys("R")
    H.wait_for(function()
      return #asked == 2
    end)
  end)
  gitlab.conflicts, gitlab.resolve_conflicts, detail.review = real.conflicts, real.resolve, real.review
  assert(ok, err)
end

T["view: Pipelines tab is the pipelines table of this MR; i opens one; q stops it"] = function()
  local g, fake = open()
  local win = g.members.content.win
  keys("<Tab><Tab><Tab><Tab>")
  H.wait_for(function()
    return (lines(vim.api.nvim_win_get_buf(win))[4] or ""):find("✗ failed", 1, true) ~= nil
  end)
  local l = lines(vim.api.nvim_win_get_buf(win))
  -- one table of every pipeline: no All / Running / Failed / Passed line
  eq(l[2]:find("Status", 1, true) ~= nil, true)
  eq(table.concat(l, " "):find("Running", 1, true), nil)
  local footer = table.concat(vim.tbl_map(function(ch)
    return ch[1]
  end, vim.api.nvim_win_get_config(win).footer))
  eq(footer, " [i] Pipeline • [e] Edit… • [a] Actions… • [?] Help ")
  for _, r in ipairs(fake:requests()) do
    if r.operation == "PipelinesListMr" then
      eq(r.variables.iid, tostring(X.MR_IID))
    end
  end
  eq(vim.api.nvim_win_get_cursor(win)[1], 4)
  local got
  local real = detail.pipeline
  detail.pipeline = function(ctx, p)
    got = { p.id, ctx.project }
  end
  local ok, err = pcall(keys, "j<CR>")
  detail.pipeline = real
  assert(ok, err)
  eq(got, { 3037518193, X.PROJECT })
  keys("q")
  eq(s:is_closed(), true)
end

T["view: gp opens the newest pipeline"] = function()
  open()
  local got
  local real = detail.pipeline
  detail.pipeline = function(_, p)
    got = p.id
  end
  local ok, err = pcall(function()
    keys("gp")
    H.wait_for(function()
      return got ~= nil
    end)
  end)
  detail.pipeline = real
  assert(ok, err)
  eq(got, 3037601527)
end

return T
