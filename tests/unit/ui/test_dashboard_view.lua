-- The dashboard's screen on real repositories and a fake GitLab: loading,
-- moving, the filter, opening a project, an item or the git status and coming
-- back, marking a to-do as done; and when `:Gitlab` opens it.
local D = require("tests.support.dashboard_data")
local H = require("tests.helpers")
local MR = require("tests.support.mr_data")
local UI = require("tests.support.ui_data")
local X = require("tests.support.detail_data")
local config = require("gg.ui.config")
local dashboard = require("gg.ui.dashboard")
local frame = require("gg.ui.components.frame")
local stack = require("gg.ui.runtime.stack")
local view = require("gg.ui.dashboard.view")
local eq = MiniTest.expect.equality

local folder, roots, s, fake, notices, cwd
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify, open = vim.ui.open, guicursor = vim.o.guicursor }
      cwd = vim.fn.getcwd()
      vim.o.columns, vim.o.lines = 150, 40
      notices = {}
      vim.notify = function(msg)
        table.insert(notices, msg)
      end
      folder, roots = D.folder()
      fake = H.fake()
      fake:add(D.responses())
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      vim.cmd.cd(vim.fn.fnameescape(cwd))
      vim.cmd("silent! %bwipeout!")
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      vim.notify, vim.ui.open, vim.o.guicursor = saved.notify, saved.open, saved.guicursor
      H.rmrf(folder)
      config.setup()
      H.reset()
    end,
  },
})

local function keys(k)
  vim.api.nvim_feedkeys(vim.keycode(k), "x", false)
end

local function text(v)
  return table.concat(vim.api.nvim_buf_get_lines(v.wall_float.buf, 0, -1, false), "\n")
end

local function names(v)
  return vim.tbl_map(function(t)
    return t.name
  end, v.wall.tiles)
end

local function has_notice(pat)
  return vim.iter(notices):any(function(n)
    return n:find(pat, 1, true) ~= nil
  end)
end

-- everything has been read and drawn
local function ready(v)
  H.wait_for(function()
    if v.status ~= "ready" or v.queue.running > 0 or v.queue:waiting() > 0 or v.scope:busy("scan") then
      return false
    end
    for host in pairs(v.hosts) do
      if v.scope:busy("inbox:" .. host) or v.scope:busy("pipelines:" .. host) then
        return false
      end
    end
    return true
  end, 10000)
  return v
end

local function open(over)
  s = stack.new()
  local v
  s:push(function(st)
    v = view.open(vim.tbl_extend("force", {
      stack = st,
      cfg = config.get(),
      dirs = { folder },
      now = function()
        return D.NOW
      end,
    }, over or {}))
    return v.screen
  end)
  return ready(v)
end

local ORDER = { "ops", "docs", "api", "notes", "Other projects" }

T["the projects of a folder, with git's and GitLab's part"] = function()
  local v = open()
  eq(names(v), ORDER)
  local all = text(v)
  for _, want in ipairs({ "feat/oci-edge-lb", "2 changed", "last commit 1h", "failed   !86", "assigned #7", "no GitLab project", "charts  #64" }) do
    eq({ want, all:find(want, 1, true) ~= nil }, { want, true })
  end
  eq(v:project().root, roots.ops)
  -- each host once, each project's branch once
  local count = {}
  for _, r in ipairs(fake:requests()) do
    count[r.operation] = (count[r.operation] or 0) + 1
  end
  eq(count, { TodosList = 1, MergeRequestsListMine = 1, MergeRequestSummaries = 1, PipelinesListProject = 3 })
end

T["moving: tiles, a tile's items, the cursor's own way"] = function()
  local v = open()
  keys("l")
  eq(v:tile().name, "docs")
  keys("2l")
  eq(v:tile().name, "notes")
  keys("kj")
  eq(v:tile().name, "notes")
  keys("G")
  eq({ v:tile().name, v:project() }, { "Other projects", nil })
  keys("gg<Tab>")
  eq(v:current_item().ref, "!86")
  keys("jj")
  eq(v:current_item().ref, "#211")
  eq(vim.api.nvim_get_current_line():find("▌mention", 1, true) ~= nil, true)
  keys("10j")
  eq(v:current_item().ref, "!87") -- (the fourth: the tile scrolls)
  keys("l")
  eq({ v:tile().name, v:current_item().ref }, { "docs", "#7" })
  keys("<Esc>")
  eq(v:current_item(), nil)
  -- a click on another tile
  vim.api.nvim_win_set_cursor(0, { v.spots[3].top + 1, 0 })
  vim.fn.cursor(v.spots[3].top + 1, vim.fn.virtcol2col(0, v.spots[3].top + 1, v.spots[3].from + 5))
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  eq(v:tile().name, "api")
end

T["a small window: one column, the selected tile is in view"] = function()
  vim.o.columns, vim.o.lines = 60, 16
  local v = open()
  eq(v.wall.tiles[5].col, 1)
  keys("jjj")
  local top, bottom = vim.fn.line("w0"), vim.fn.line("w$")
  eq({ top <= v.spots[4].top, bottom >= v.spots[4].bottom }, { true, true })
  keys("gg")
  eq(vim.fn.line("w0"), 1)
end

T["filter: by name; the keys go to the projects and clear it"] = function()
  config.setup({ filter_debounce_ms = 0 })
  local v = open()
  local function footer()
    local chunks = vim.api.nvim_win_get_config(v.filter_float.win).footer or {}
    return table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks))
  end
  eq(footer(), "") -- its keys only while it has the focus
  keys("/")
  eq(vim.api.nvim_get_current_win(), v.filter_float.win)
  eq(footer():find("To the projects", 1, true) ~= nil, true)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "ops" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
  eq(names(v), { "ops" })
  keys("<CR>")
  eq({ vim.api.nvim_get_current_win() == v.wall_float.win, v.query }, { true, "ops" })
  eq(footer(), "")
  keys("/")
  keys("<Esc><Esc>")
  eq({ v.query, names(v) }, { "", ORDER })
  v:set_query("nope")
  eq(text(v):find('No project matches "nope"', 1, true) ~= nil, true)
  keys("jli<Tab>x") -- nothing to do anything with
  eq(#s.screens, 1)
end

T["i: the project's tables, in its own clone; q comes back"] = function()
  local v = open()
  fake:add(UI.responses(nil, { ["repeat"] = true }))
  keys("i")
  eq(#s.screens, 2)
  local picker = s:top()
  eq(vim.bo.filetype, "gg_ui_issues")
  H.wait_for(function()
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("Rotate Terraform", 1, true) ~= nil
  end)
  -- a new merge request is one of this clone's branch, not of the directory
  -- Neovim is in
  fake:add(MR.list_responses(nil, { ["repeat"] = true }))
  fake:add({ MR.me_response(), X.replay("graphql/projects/get.json", { operation = "ProjectGet" }, { ["repeat"] = true }) })
  keys("<Tab>")
  keys("c")
  eq(#s.screens, 3)
  H.wait_for(function()
    for _, m in pairs(s:top().group.members) do
      if table.concat(vim.api.nvim_buf_get_lines(m.buf, 0, -1, false), "\n"):find("feat/oci-edge-lb", 1, true) then
        return true
      end
    end
    return false
  end, 5000)
  s:pop()
  eq(s:top(), picker)
  keys("q")
  eq({ #s.screens, vim.api.nvim_get_current_win() == v.wall_float.win, v:tile().name }, { 1, true, "ops" })
  ready(v)
  eq(names(v), ORDER)
end

T["Q in a project's tables closes everything"] = function()
  local v = open()
  fake:add(UI.responses(nil, { ["repeat"] = true }))
  keys("i")
  keys("Q")
  eq({ s:is_closed(), v.closed, vim.o.guicursor }, { true, true, saved.guicursor })
end

T["s: the git status of the project; back here git is read again"] = function()
  local v = open()
  keys("2l")
  eq(v:tile().name, "api")
  keys("s")
  eq(#s.screens, 2)
  H.wait_for(function()
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("new1.txt", 1, true) ~= nil
  end, 5000)
  H.commit_all(roots.api, "second")
  keys("q")
  eq(#s.screens, 1)
  H.wait_for(function()
    return not text(v):find("2 changed", 1, true)
  end, 5000)
  -- GitLab was asked a moment ago: not again
  ready(v)
  local n = #vim.tbl_filter(function(r)
    return r.operation == "TodosList"
  end, fake:requests())
  eq(n, 1)
  -- a repository that is not on GitLab only has a status
  keys("Gh")
  eq(v:tile().name, "notes")
  keys("i")
  eq(#s.screens, 2)
end

T["an item: its detail view, with the clone it belongs to; others in the browser"] = function()
  local v = open()
  local detail = require("gg.ui.detail")
  local real, seen = { detail.issue, detail.merge_request }, {}
  detail.issue = function(ctx, it)
    table.insert(seen, { "issue", ctx.project, it.iid, ctx.root })
  end
  detail.merge_request = function(ctx, it)
    table.insert(seen, { "mr", ctx.project, it.iid, ctx.root })
  end
  keys("<Tab>jijiG")
  keys("i") -- into the items of the other projects
  keys("i")
  detail.issue, detail.merge_request = real[1], real[2]
  eq(seen, { { "mr", "infra/ops", 88, roots.ops }, { "issue", "infra/ops", 211, roots.ops }, { "issue", "platform/charts", 64, false } })
  local url
  vim.ui.open = function(u)
    url = u
  end
  v:open_item({ kind = "commit", host = D.HOST, project = "a/b", url = "https://x/y" })
  eq(url, "https://x/y")
end

T["x: every to-do of the item is done; it comes back when GitLab refuses"] = function()
  local v = open()
  local function done(id, status)
    return {
      request = { method = "POST", path = ("/api/v4/todos/%d/mark_as_done"):format(id) },
      response = { status = status or 200, body = status and { message = "boom" } or { id = id, action_name = "assigned", state = "done", target_type = "Issue", target = {} } },
    }
  end
  keys("<Tab>")
  keys("x") -- !86 is only theirs: no to-do to be done with
  eq(#notices, 0)
  fake:add({ done(1), done(2) })
  keys("jx")
  eq(v:current_item().ref, "#211") -- gone at once
  H.wait_for(function()
    return has_notice("Marked as done")
  end)
  fake:add({ done(3, 500) })
  keys("x")
  eq(text(v):find("#211", 1, true), nil)
  H.wait_for(function()
    return has_notice("boom")
  end)
  H.wait_for(function()
    return text(v):find("#211", 1, true) ~= nil
  end)
end

T["GitLab does not answer: git's part stays, the error says so"] = function()
  fake:reset()
  fake:add({ ["repeat"] = true, request = { operation = "TodosList" }, response = { status = 401, body = { message = "401 Unauthorized" } } })
  local v = open()
  eq(vim.api.nvim_buf_get_lines(v.wall_float.buf, 0, 1, false)[1]:find("gitlab.example.com: .*401.*%[R%] Reload") ~= nil, true)
  eq(#v.wall.tiles, 4)
  eq(text(v):find("feat/cache", 1, true) ~= nil, true)
  -- R asks again
  fake:reset()
  fake:add(D.responses())
  keys("R")
  H.wait_for(function()
    return #v.wall.tiles == 5
  end, 5000)
  eq(text(v):find("401", 1, true), nil)
end

T["no repositories: it says what to do; the option's folders are next"] = function()
  local empty = folder .. "/tools/none"
  vim.fn.mkdir(empty, "p")
  local v = open({ dirs = { empty } })
  eq(text(v):find("No git repositories in", 1, true) ~= nil and text(v):find("projects = {", 1, true) ~= nil, true)
  s:close()
  v = open({ dirs = { empty }, otherwise = { folder } })
  eq(#v.projects, 4)
end

-- Where it opens from ------------------------------------------------------------

-- what `:Gitlab` opens in `dir`: the stack's first screen
local function gitlab(dir, opts)
  vim.cmd.cd(vim.fn.fnameescape(dir))
  local v = require("gg.ui").open(opts)
  s = v and (v.stack or v.shell.stack)
  return v
end

T[":Gitlab: in a repository its tables, as ever"] = function()
  fake:add(UI.responses(nil, { ["repeat"] = true }))
  vim.fn.mkdir(roots.ops .. "/sub", "p")
  local v = gitlab(roots.ops .. "/sub")
  eq(v.name, "issues")
  H.wait_for(function()
    return v.project ~= nil
  end, 5000)
  eq({ v.project, v.shell.root }, { "infra/ops", roots.ops })
  -- another project by name: this repository is not its clone
  s:close()
  v = gitlab(roots.ops, { project = "web/api" })
  H.wait_for(function()
    return v.project ~= nil
  end, 5000)
  eq({ v.project, v.shell.root }, { "web/api", false })
end

T[":Gitlab: outside one the file's project, else the dashboard"] = function()
  fake:add(UI.responses(nil, { ["repeat"] = true }))
  local v = gitlab(folder)
  eq({ v.name, v.dirs }, { nil, { folder } })
  ready(v)
  eq(#v.projects, 4)
  s:close()
  vim.cmd.edit(vim.fn.fnameescape(roots.ops .. "/a.txt"))
  v = gitlab(folder)
  eq(v.name, "issues")
  H.wait_for(function()
    return v.project ~= nil
  end, 5000)
  eq({ v.project, v.shell.root }, { "infra/ops", roots.ops })
end

T[":GG dashboard: in a repository the folders of the option, else a word about it"] = function()
  vim.cmd.cd(vim.fn.fnameescape(roots.ops))
  eq(dashboard.open(), nil)
  eq(has_notice("projects = {"), true)
  config.setup({ projects = { folder } })
  require("gg.ui.git").command({ "dashboard" })
  local win = vim.api.nvim_get_current_win()
  eq(vim.bo.filetype, "gg_ui_dashboard")
  s = nil
  vim.api.nvim_win_close(win, true)
  H.flush()
  eq(vim.bo.filetype ~= "gg_ui_dashboard", true)
end

T["in a window of its own: opened again it is the same one; :GG there is about the project"] = function()
  config.setup({ window = "tab", projects = { folder } })
  local v = ready(dashboard.open({ dirs = { folder } }))
  s = v.stack
  local name = "gg://dashboard/" .. folder
  eq({ frame.find(name) ~= nil, frame.find(name).root }, { true, roots.ops })
  vim.cmd("tabfirst")
  H.flush()
  eq(dashboard.open({ dirs = { folder } }) == v, true)
  ready(v)
  eq(vim.api.nvim_get_current_win(), v.wall_float.win)
  -- the wall fills the window below the filter, and no more
  local a, c = s:area(), vim.api.nvim_win_get_config(v.wall_float.win)
  eq({ c.width, c.row + c.height, c.border == nil or c.border == "none" or #c.border == 0 }, { a.columns, a.row + a.lines, true })
  vim.o.columns = 100
  vim.api.nvim_exec_autocmds("VimResized", {})
  H.flush(50)
  c = vim.api.nvim_win_get_config(v.wall_float.win)
  eq({ c.width, v.wall.tiles[3].row }, { 100, 2 })
end

return T
