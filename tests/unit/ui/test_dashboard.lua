-- The dashboard's pure parts and its scan of the disk: the inbox, the order
-- of the projects, the filter, the places of the tiles, what they look like.
local D = require("tests.support.dashboard_data")
local H = require("tests.helpers")
local MR = require("tests.support.mr_data")
local model = require("gg.ui.dashboard.model")
local mr_model = require("gg.gitlab.models.merge_request")
local render = require("gg.ui.dashboard.render")
local scan = require("gg.ui.dashboard.scan")
local todo_model = require("gg.gitlab.models.todo")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function todos(nodes)
  return vim.tbl_map(function(n)
    return todo_model.from_graphql(n)
  end, nodes or D.todos())
end

local function mrs(...)
  return vim.tbl_map(function(i)
    return mr_model.from_graphql(MR.nodes()[i])
  end, { ... })
end

local FAILED = { ["infra/ops!86"] = { status = "failed" } }

local function brief(items)
  return vim.tbl_map(function(it)
    return ("%s %s%s"):format(it.why, it.project, it.ref)
  end, items)
end

local function project(name, opts)
  opts = opts or {}
  return vim.tbl_extend("force", {
    root = "/w/" .. name,
    folder = name,
    target = { host = D.HOST, project = name },
    git = { branch = "main", changed = 0, ahead = 0, behind = 0, last = opts.last or 0, activity = model.activity({}, D.NOW) },
  }, opts)
end

local function names(wall)
  return vim.tbl_map(function(t)
    return t.name
  end, wall.tiles)
end

T["scan: repositories at any depth, none inside another, no hidden folders"] = function()
  local dir = vim.fs.normalize(vim.fn.tempname())
  local function mkdir(p)
    vim.fn.mkdir(dir .. "/" .. p, "p")
  end
  for _, p in ipairs({ "web/api/.git", "web/api/vendor/lib/.git", "infra/a/b/ops/.git", ".cache/x/.git", "node_modules/y/.git", "empty/z", "1/2/3/4/5/6/.git" }) do
    mkdir(p)
  end
  -- a worktree has a file, not a folder
  H.write(dir, "tree/.git", "gitdir: elsewhere")
  local found = H.await(scan.find({ dir }), 5000)
  eq(found, { repos = { dir .. "/infra/a/b/ops", dir .. "/tree", dir .. "/web/api" }, truncated = false })
  -- twice the same, a repository itself, one that is not there
  eq(H.await(scan.find({ dir .. "/web", dir .. "/web/api", dir .. "/nope" }), 5000).repos, { dir .. "/web/api" })
  eq(H.await(scan.find({ dir }, { max_dirs = 2 }), 5000).truncated, true)
  eq(H.await(scan.find({}), 5000).repos, {})
  -- a link to a project is found, one back up does not go round
  vim.uv.fs_symlink(dir .. "/web/api", dir .. "/empty/link")
  vim.uv.fs_symlink(dir, dir .. "/empty/up")
  eq(#H.await(scan.find({ dir }), 5000).repos, 4)
  H.rmrf(dir)
  eq(scan.normalize("~/x/"), vim.fs.normalize(vim.fn.expand("~")) .. "/x")
end

T["inbox: one item for all there is about it, the most urgent reason first"] = function()
  local items = model.inbox(D.HOST, todos(), mrs(3, 2), FAILED)
  eq(brief(items), {
    "failed infra/ops!86",
    "review infra/ops!88", -- a review and a mention
    "mention infra/ops#211",
    "mention platform/charts#64",
    "assigned tools/sub/docs#7",
    "yours infra/ops!87",
  })
  eq({ items[2].todos, items[2].from, items[2].at }, { { 1, 2 }, "user-2", D.NOW - 3600 })
  eq({ items[1].todos, items[1].waiting, items[6].waiting }, { {}, true, false })
  -- the user's own merge request somebody wants something of
  local own = { D.todo(9, "build_failed", "MERGEREQUEST", "infra/ops", 87, "WinRM", "2026-11-10T10:00:00Z") }
  eq(brief(model.inbox(D.HOST, todos(own), mrs(2), {})), { "failed infra/ops!87" })
  -- what reviewers said of it: the verdict that needs the user first
  local said = {
    D.todo(9, "review_approved", "MERGEREQUEST", "infra/ops", 87, "WinRM", "2026-11-10T10:00:00Z"),
    D.todo(10, "review_changes_requested", "MERGEREQUEST", "infra/ops", 87, "WinRM", "2026-11-10T09:00:00Z"),
    D.todo(11, "review_approved", "MERGEREQUEST", "infra/ops", 86, "OCI", "2026-11-10T09:00:00Z"),
  }
  eq(brief(model.inbox(D.HOST, todos(said), mrs(2), {})), { "changes infra/ops!87", "approved infra/ops!86" })
  -- no number, an action gg has no word for
  local odd = { D.todo(9, "member_access_requested", "COMMIT", "infra/ops", nil, "33e2ee85", "2026-11-10T10:00:00Z") }
  local it = model.inbox(D.HOST, todos(odd), {}, {})[1]
  eq({ it.why, it.ref, it.title, it.kind }, { "to-do", "", "33e2ee85", "commit" })
end

T["wall: failed first, then what waits, then the newest commit; the rest apart"] = function()
  local items = model.inbox(D.HOST, todos(), mrs(3, 2), FAILED)
  local list = {
    project("web/api", { last = 50 }),
    project("web/portal", { last = 90 }),
    project("tools/sub/docs", { last = 10 }),
    project("INFRA/ops", { last = 20 }),
    project("notes", { last = 99, target = false }),
  }
  local wall = model.wall(list, items, "")
  eq(names(wall), { "ops", "docs", "notes", "portal", "api", "Other projects" })
  eq({ wall.shown, wall.total, #wall.tiles[1].items, wall.tiles[1].level, wall.tiles[2].level }, { 5, 5, 4, "failed", "waiting" })
  -- the branch's own pipeline failed
  list[1].pipeline = { status = "failed" }
  eq(vim.list_slice(names(model.wall(list, items, "")), 1, 2), { "api", "ops" })
  -- only their own merge request: no reason to be ahead of the others
  local own = model.wall({ project("a", { last = 5 }), project("infra/ops", { last = 1 }) }, model.inbox(D.HOST, {}, mrs(2), {}), "")
  eq({ names(own), own.tiles[2].level }, { { "a", "ops" }, "own" })
  -- while a project is not known, nothing is said to be elsewhere
  list[2].target = nil
  eq(vim.tbl_contains(names(model.wall(list, items, "")), "Other projects"), false)
end

T["wall: the filter looks at names, every word of it; a second clone is told apart"] = function()
  local items = model.inbox(D.HOST, todos(), {}, {})
  local list = { project("web/api"), project("web/portal"), project("infra/ops") }
  eq(names(model.wall(list, items, "P")), { "ops", "api", "portal" })
  eq(names(model.wall(list, items, "tal port")), { "portal" })
  eq(names(model.wall(list, items, "web")), {}) -- (the groups are not shown)
  eq(names(model.wall(list, items, "charts")), { "Other projects" })
  eq(model.wall(list, items, "charts").shown, 0)
  eq(names(model.wall(list, items, "nope")), {})
  local again = project("web/api", { root = "/w/api-2", folder = "api-2" })
  local wall = model.wall({ list[1], again }, {}, "")
  eq({ wall.tiles[1].note, wall.tiles[2].note }, { "api-2", "web/api" })
  eq({ wall.tiles[1].name, wall.tiles[2].name }, { "api", "api" })
  -- two projects of the same name: by their group, one without a group has none
  wall = model.wall({ project("a/web/API"), project("b/api"), project("api"), project("a/web/ui") }, {}, "")
  eq(
    vim.tbl_map(function(t)
      return { t.name, t.note or false }
    end, wall.tiles),
    { { "API", "a/web" }, { "ui", false }, { "api", false }, { "api", "b" } }
  )
end

T["places: columns by width, the other projects take what is left; moving"] = function()
  eq({ model.columns(30), model.columns(88), model.columns(89), model.columns(150), model.columns(400) }, { 1, 1, 2, 3, 3 })
  local function wall(n, columns)
    local tiles = {}
    for i = 1, n do
      tiles[i] = { id = tostring(i), kind = "project" }
    end
    table.insert(tiles, { id = "others", kind = "others" })
    model.place(tiles, columns)
    return tiles
  end
  local t = wall(4, 3)
  eq({ t[4].row, t[4].col, t[5].row, t[5].col, t[5].span }, { 2, 1, 2, 2, 2 })
  t = wall(3, 3)
  eq({ t[4].row, t[4].col, t[4].span }, { 2, 1, 3 })
  -- 1 2 3 / 4 o o
  t = wall(4, 3)
  eq({ model.move(t, 1, "left"), model.move(t, 3, "right"), model.move(t, 5, "right") }, { 1, 4, 5 })
  eq({ model.move(t, 1, "down"), model.move(t, 3, "down"), model.move(t, 5, "up"), model.move(t, 1, "up"), model.move(t, 4, "down") }, { 4, 5, 2, 1, 4 })
end

T["activity: commits per day, the bars"] = function()
  local day = 86400
  local days = model.activity({ D.NOW, D.NOW - 60, D.NOW - day, D.NOW - 13 * day, D.NOW - 14 * day }, D.NOW)
  eq({ #days, days[14], days[13], days[1] }, { 14, 2, 1, 1 })
  eq(render.bars({ 0, 1, 4 }), "▁▂█")
  eq(render.bars({ 0, 1, 16 }), "▁▂█")
end

local function draw(projects, items, over)
  local width = over and over.width or 94
  local wall = model.wall(projects, items, over and over.query)
  local columns = model.columns(width)
  model.place(wall.tiles, columns)
  return render.render(vim.tbl_extend("force", {
    width = width,
    wall = wall,
    columns = columns,
    status = "ready",
    selected = wall.tiles[1] and wall.tiles[1].id,
    now = D.NOW,
    dirs = "~/w",
    help = { "help" },
    notices = {},
    inbox = true,
    hints = { { key = "i", desc = "Open" }, { key = "s", desc = "Git status" } },
  }, over or {}))
end

T["render: a tile per project, every line as wide as the wall"] = function()
  local items = model.inbox(D.HOST, todos(), mrs(3, 2), FAILED)
  local ops = project("infra/ops", { last = D.NOW - 7200, pipeline = { status = "failed", stages = { { status = "success" }, { status = "failed" } } } })
  ops.git.branch, ops.git.changed, ops.git.ahead, ops.git.behind = "feat/x", 2, 1, 3
  local d, spots = draw({ ops, project("web/api", { pipeline = false, last = D.NOW - 15 * 86400 }) }, items)
  eq(vim.list_slice(d.lines, 1, 8), {
    "╭─ ops ────────────────────────────────  4  ─╮ ╭─ api ───────────────────────────────────────╮",
    "│ feat/x                     2 changed ↑1 ↓3 │ │ main                                  clean │",
    "│ ▁▁▁▁▁▁▁▁▁▁▁▁▁▁  last commit 2h         ✓ ✗ │ │ ▁▁▁▁▁▁▁▁▁▁▁▁▁▁  last commit 2w            — │",
    "│                                            │ │                                             │",
    "│ failed   !86   OCI load balancer module f… │ │ nothing waiting                             │",
    "│ review   !88   Rotate Terraform state bac… │ │                                             │",
    "│ mention  #211  WinRM over HTTPS for newly… │ │                                             │",
    "╰─ [i] Open • [s] Git status ────── +1 more ─╯ ╰─────────────────────────────────────────────╯",
  })
  for _, l in ipairs(d.lines) do
    eq(vim.fn.strdisplaywidth(l), 94)
  end
  eq({ spots[1].top, spots[1].bottom, spots[2].from, spots[2].to }, { 1, 8, spots[1].to + 1, 94 })
  eq({ vim.tbl_count(spots[1].items), spots[1].items[1].lnum }, { 3, 5 })
end

T["render: what does not fit is counted; the selected item is always shown"] = function()
  local items = model.inbox(D.HOST, todos(), mrs(3, 2), FAILED)
  local ops = project("infra/ops")
  local d = draw({ ops }, items, { selected = "nothing" })
  eq(d.lines[8]:find("+1 more", 1, true) ~= nil, true)
  local spots
  d, spots = draw({ ops }, items, { item = 4 })
  eq({ spots[1].items[1], spots[1].items[4].lnum }, { nil, 7 })
  eq(d.lines[7]:find("▌yours    !87", 1, true) ~= nil, true)
  local lit = vim.tbl_filter(function(m)
    return m.hl == "GitlabCursorLine"
  end, d.marks)
  eq({ #lit, lit[1].row }, { 1, 6 })
end

T["render: wide characters, a long branch, an error, one that is still read"] = function()
  local it = { D.todo(1, "assigned", "ISSUE", "a/b", 1, "日本語のタイトルはとても長いので切り取られる必要があります", "2026-11-10T10:00:00Z") }
  local p = project("a/b")
  p.git.branch = string.rep("very-long-branch-name/", 5)
  local broken = project("e/f")
  broken.git, broken.git_err = nil, "fatal: bad object"
  local reading = { root = "/w/g", folder = "g" }
  local d = draw({ p, broken, reading }, model.inbox(D.HOST, todos(it), {}, {}), { width = 60 })
  for _, l in ipairs(d.lines) do
    eq(vim.fn.strdisplaywidth(l), 60)
  end
  local all = table.concat(d.lines, "\n")
  eq(all:find("fatal: bad object", 1, true) ~= nil and all:find("reading…", 1, true) ~= nil, true)
end

T["render: nothing to show, and why"] = function()
  local function text(over)
    return table.concat(draw(over.projects or {}, {}, over).lines, "\n")
  end
  eq(text({ status = "loading" }):find("Looking for projects in ~/w…", 1, true) ~= nil, true)
  eq(text({}):find("No git repositories in ~/w\n help", 1, true) ~= nil, true)
  eq(text({ projects = { project("a") }, query = "zz" }):find('No project matches "zz"', 1, true) ~= nil, true)
  local d = draw({ project("a") }, {}, { notices = { { "gitlab.example.com: 401", "GitlabDetailError" } } })
  eq(d.lines[1], " gitlab.example.com: 401")
end

return T
