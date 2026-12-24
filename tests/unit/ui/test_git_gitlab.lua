-- The git screens with GitLab: the branch's merge request and pipeline in
-- the status header (gm, gp), a merge request offered after the first push,
-- the merge request of a commit (gm in the log), the log's pipelines, and
-- checking a merge request out (the merge request view's actions).
local H = require("tests.helpers")
local MR = require("tests.support.mr_data")
local X = require("tests.support.detail_data")
local config = require("gg.ui.config")
local gitlab = require("gg.ui.git.gitlab")
local menu = require("gg.ui.components.menu")
local stack = require("gg.ui.runtime.stack")
local eq = MiniTest.expect.equality

local URL = ("https://%s/%s.git"):format(X.HOST, X.PROJECT)
local BRANCH = "feat/rotate-tf-creds"

local root, s
local extra = {}
local saved = {}
local notices

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify, input = vim.ui.input, open = vim.ui.open, progress = require("gg.ui.git.remote").PROGRESS_MS }
      -- no progress echoes in the test output
      require("gg.ui.git.remote").PROGRESS_MS = math.huge
      vim.o.columns, vim.o.lines = 140, 40
      notices = {}
      vim.notify = function(msg, level)
        table.insert(notices, { msg = msg, level = level })
      end
      root = H.git_repo()
      H.write(root, "a.txt", { "one" })
      H.commit_all(root, "first commit")
      H.git(root, { "remote", "add", "origin", URL })
      H.git(root, { "switch", "-q", "-c", BRANCH })
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      vim.notify, vim.ui.input, vim.ui.open = saved.notify, saved.input, saved.open
      require("gg.ui.git.remote").PROGRESS_MS = saved.progress
      H.rmrf(root)
      for _, p in ipairs(extra) do
        H.rmrf(p)
      end
      extra = {}
      config.setup()
    end,
  },
})

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function header(view)
  return table.concat(lines(view.h.header_float.buf), "\n")
end

local function open(module, ...)
  local args = { ... }
  s = stack.new()
  local view
  s:push(function(st)
    view = require(module).open({ stack = st, cfg = config.get(), root = root }, unpack(args))
    return view.screen
  end)
  return view
end

local function has_notice(pat)
  for _, n in ipairs(notices) do
    if n.msg:find(pat, 1, true) then
      return true
    end
  end
  return false
end

-- the branch's open merge request (!88), or none
local function mr_list(nodes)
  return {
    ["repeat"] = true,
    request = { operation = "MergeRequestsListProject", variables = { sourceBranches = { BRANCH }, state = "opened" } },
    response = { body = MR.body(nodes) },
  }
end

-- the project's pipelines: the recorded first page, the first one for `sha`
local function pipelines(sha, status, vars)
  local e = X.replay("graphql/pipelines/list_project.json", { operation = "PipelinesListProject", variables = vars }, { ["repeat"] = true })
  local nodes = e.response.body.data.project.pipelines.nodes
  if sha then
    nodes[1].sha = sha
    nodes[1].shortSha = sha:sub(1, 8)
  end
  if status then
    nodes[1].status = status
  end
  return e
end

local function head_sha()
  return vim.trim((H.git(root, { "rev-parse", "HEAD" })))
end

T["target: the remote on a configured host, origin first; none without one"] = function()
  H.fake()
  eq(H.await(gitlab.target(root)), { host = X.HOST, project = X.PROJECT, remote = "origin" })
  eq(H.await(gitlab.remote_for(root, X.HOST, "INFRA/ops")), "origin")
  eq(H.await(gitlab.remote_for(root, X.HOST, "other/project")), false)
  H.git(root, { "remote", "set-url", "origin", "https://github.example.net/a/b.git" })
  eq(H.await(gitlab.target(root)), false)
  H.git(root, { "remote", "add", "upstream", URL })
  eq(H.await(gitlab.target(root)), { host = X.HOST, project = X.PROJECT, remote = "upstream" })
end

T["status: the branch's merge request and its pipeline; gm opens it, gx in the browser"] = function()
  local fake = H.fake()
  fake:add({ mr_list({ MR.nodes()[1] }), MR.summaries_response({ MR.nodes()[1] }) })
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return header(v):find("!88", 1, true) ~= nil
  end, 4000)
  local hl = lines(v.h.header_float.buf)
  eq(hl[#hl]:find("^ GitLab    !88 Rotate Terraform state backend credentials +pipeline ✓ passed$") ~= nil, true)
  -- the merge request in the browser
  local opened
  vim.ui.open = function(url)
    opened = url
  end
  keys("mb")
  eq(opened, ("https://%s/%s/-/merge_requests/88"):format(X.HOST, X.PROJECT))
  -- and in its detail view, on the git stack
  fake:add(X.mr_responses())
  keys("mm")
  eq(#s.screens, 2)
  eq(s:top().group.members.header ~= nil, true)
end

T["status: no merge request, the branch's pipeline; gp opens it, gm creates a merge request"] = function()
  local fake = H.fake()
  fake:add({ mr_list({}), pipelines(nil, nil, { ref = BRANCH }) })
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return header(v):find("no merge request", 1, true) ~= nil
  end, 4000)
  local hl = lines(v.h.header_float.buf)
  -- the pipeline ran for another commit than HEAD: its sha shows
  eq(hl[#hl]:find("^ GitLab    no merge request +pipeline ✓ passed %(c298159b%)$") ~= nil, true)
  keys("mb")
  eq(has_notice("No merge request for " .. BRANCH), true)
  keys("mp")
  eq(#s.screens, 2)
  s:pop()
  H.wait_for(function()
    return #s.screens == 1
  end)
  keys("mm")
  eq(#s.screens, 2)
end

T["status: silent without a GitLab project; gm says why"] = function()
  H.fake()
  H.git(root, { "remote", "set-url", "origin", "https://github.example.net/a/b.git" })
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return v.target == false
  end, 4000)
  eq(header(v):find("GitLab", 1, true), nil)
  eq(header(v):find("merge request", 1, true), nil)
  keys("mm")
  eq(has_notice("No GitLab project for this repository"), true)
end

T["status: a GitLab error shows in the header, dimmed"] = function()
  local fake = H.fake()
  fake:add({ ["repeat"] = true, request = { operation = "MergeRequestsListProject" }, response = { status = 401, body = { message = "401 Unauthorized" } } })
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return header(v):find("401", 1, true) ~= nil
  end, 4000)
  local hl = lines(v.h.header_float.buf)
  eq(hl[#hl]:find("^ GitLab    .*401") ~= nil, true)
end

T["push: the first push of a branch offers a merge request; the popup opens on yes"] = function()
  local up = H.git_repo({ bare = true })
  table.insert(extra, up)
  -- fetch from GitLab (the fake), push to the bare repository
  H.git(root, { "config", "url." .. up .. ".pushInsteadOf", URL })
  local fake = H.fake()
  local project = X.replay("graphql/projects/get.json", { operation = "ProjectGet" }, { ["repeat"] = true })
  fake:add({ mr_list({}), pipelines(nil, nil, { ref = BRANCH }), project })
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return header(v):find("no merge request", 1, true) ~= nil
  end, 4000)
  local asked
  vim.ui.input = function(opts, cb)
    asked = opts.prompt
    cb("y")
  end
  keys("P")
  H.wait_for(function()
    return asked ~= nil
  end, 5000)
  eq(asked, "Create a merge request for " .. BRANCH .. "? [y/N]: ")
  H.wait_for(function()
    return #s.screens == 2
  end)
  eq(vim.trim((H.git(up, { "rev-parse", BRANCH }))), head_sha())
  -- a second push (the branch has an upstream now) does not ask again
  s:pop()
  H.wait_for(function()
    return #s.screens == 1 and not v.h.scope:busy("load")
  end, 4000)
  asked = nil
  H.write(root, "a.txt", { "two" })
  H.commit_all(root, "second")
  v:load()
  H.wait_for(function()
    return not v.h.scope:busy("load") and v.data.status.branch.upstream ~= nil
  end, 4000)
  keys("P")
  H.wait_for(function()
    return has_notice("Pushed " .. BRANCH)
  end, 5000)
  H.flush(100)
  eq(asked, nil)
end

T["push: no offer on the default branch"] = function()
  local up = H.git_repo({ bare = true })
  table.insert(extra, up)
  H.git(root, { "config", "url." .. up .. ".pushInsteadOf", URL })
  H.git(root, { "switch", "-q", "main" })
  local fake = H.fake()
  local project = X.replay("graphql/projects/get.json", { operation = "ProjectGet" }, { ["repeat"] = true })
  fake:add({
    { ["repeat"] = true, request = { operation = "MergeRequestsListProject" }, response = { body = MR.body({}) } },
    pipelines(nil, nil, { ref = "main" }),
    project,
  })
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return header(v):find("no merge request", 1, true) ~= nil
  end, 4000)
  local asked
  vim.ui.input = function(opts, cb)
    asked = opts.prompt
    cb("y")
  end
  keys("P")
  H.wait_for(function()
    return has_notice("Pushed main")
  end, 5000)
  H.wait_for(function()
    for _, r in ipairs(fake:requests()) do
      if r.operation == "ProjectGet" then
        return true
      end
    end
    return false
  end, 4000)
  H.flush(100)
  eq(asked, nil)
end

T["log: each commit's pipeline (opt-in); gm opens the merge request of the commit"] = function()
  config.setup({ git = { log_pipelines = true } })
  local sha = head_sha()
  local fake = H.fake()
  fake:add({
    pipelines(sha, "FAILED", { ref = BRANCH }),
    {
      request = { method = "GET", path = ("/api/v4/projects/%s/repository/commits/%s/merge_requests"):format(X.ENC, sha) },
      response = { headers = { ["x-next-page"] = "" }, body = { X.rest_mr(88, "Rotate Terraform state backend credentials") } },
    },
  })
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.pipelines ~= nil and #v.data.commits == 1
  end, 4000)
  local row = lines(v.h:buf("main"))[2]
  eq(row:find("^ ●── feat/rotate%-tf%-creds  " .. sha:sub(1, 7) .. "  ✗ "), 1)
  fake:add(X.mr_responses())
  v.h:set_cursor(2)
  keys("mm")
  H.wait_for(function()
    return #s.screens == 2
  end, 4000)
end

T["log: gm on a commit without a merge request says so; no column without the option"] = function()
  local sha = head_sha()
  local fake = H.fake()
  fake:add({
    {
      request = { method = "GET", path = ("/api/v4/projects/%s/repository/commits/%s/merge_requests"):format(X.ENC, sha) },
      response = { headers = { ["x-next-page"] = "" }, body = {} },
    },
  })
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return #v.data.commits == 1
  end, 4000)
  eq(v.data.pipelines, nil)
  v.h:set_cursor(2)
  keys("mm")
  H.wait_for(function()
    return has_notice("No merge request contains " .. sha:sub(1, 8))
  end, 4000)
end

T["checkout_plan: the source branch of the same project, mr-<iid> from a fork"] = function()
  eq(gitlab.checkout_plan({ iid = 7, source_branch = "feat/x", source_project_id = 1, target_project_id = 1 }, "origin"), {
    remote = "origin",
    refspec = "+refs/heads/feat/x:refs/remotes/origin/feat/x",
    branch = "feat/x",
    track = "origin/feat/x",
  })
  eq(gitlab.checkout_plan({ iid = 7, source_branch = "main", source_project_id = 2, target_project_id = 1 }, "up"), {
    remote = "up",
    refspec = "refs/merge-requests/7/head:refs/heads/mr-7",
    branch = "mr-7",
  })
end

T["checkout: the same project's branch (new: tracking), and a fork's merge request"] = function()
  H.fake()
  local up = H.git_repo({ bare = true })
  table.insert(extra, up)
  H.git(root, { "remote", "add", "local", up })
  H.git(root, { "push", "-q", "local", BRANCH .. ":feat/other" })
  H.git(root, { "switch", "-q", "main" })
  -- the merge request's head, as GitLab keeps it
  local other = H.git_repo()
  table.insert(extra, other)
  H.git(other, { "remote", "add", "local", up })
  H.git(other, { "fetch", "-q", "local", "feat/other" })
  H.git(other, { "switch", "-q", "-c", "work", "FETCH_HEAD" })
  H.write(other, "fork.txt", "f")
  H.commit_all(other, "from a fork")
  H.git(other, { "push", "-q", "local", "work:refs/merge-requests/9/head" })
  local ok
  gitlab.checkout_in(root, "local", { iid = 8, source_branch = "feat/other", source_project_id = 1, target_project_id = 1 }, { done = function(v)
    ok = v
  end })
  H.wait_for(function()
    return ok ~= nil
  end, 5000)
  eq(ok, true)
  eq(H.await(require("gg.git").refs.current(root)), "feat/other")
  eq(vim.trim((H.git(root, { "rev-parse", "--abbrev-ref", "feat/other@{upstream}" }))), "local/feat/other")
  ok = nil
  gitlab.checkout_in(root, "local", { iid = 9, source_branch = "work", source_project_id = 2, target_project_id = 1 }, { done = function(v)
    ok = v
  end })
  H.wait_for(function()
    return ok ~= nil
  end, 5000)
  eq(ok, true)
  eq(H.await(require("gg.git").refs.current(root)), "mr-9")
  eq(H.read(root .. "/fork.txt"), "f")
  eq(has_notice("Checked out !9 on mr-9"), true)
  -- already on it: refused, nothing fetched
  ok = nil
  gitlab.checkout_in(root, "local", { iid = 9, source_branch = "work", source_project_id = 2, target_project_id = 1 }, { done = function(v)
    ok = v
  end })
  H.wait_for(function()
    return ok ~= nil
  end, 5000)
  eq(ok, false)
  eq(has_notice("Already on mr-9"), true)
end

T["review: files at a commit come from the local repository when it has the commit"] = function()
  local src = require("gg.ui.detail.review.source")
  eq(src.lines("a\r\nb\n"), { "a", "b" })
  eq(src.lines("a\n\n"), { "a", "" })
  eq(src.lines("no newline"), { "no newline" })
  local cwd = vim.fn.getcwd()
  vim.cmd.cd(root)
  local ok, err = pcall(function()
    eq(H.await(src.local_file("a.txt", head_sha())), "one\n")
    eq(H.await(src.local_file("a.txt", string.rep("1", 40))), false)
    eq(H.await(src.local_file("missing.txt", head_sha())), false)
  end)
  vim.cmd.cd(cwd)
  assert(ok, err)
end

T["checkout: refused outside a clone of the project"] = function()
  H.fake()
  local ok
  gitlab.checkout({ iid = 8, source_branch = "x" }, X.HOST, "other/project", { cwd = root, done = function(v)
    ok = v
  end })
  H.wait_for(function()
    return ok ~= nil
  end, 4000)
  eq(ok, false)
  eq(has_notice("is not a clone of other/project"), true)
end

-- ------------------------------------------ the conflicts of a merge request

-- `root` is a clone of a GitLab project where feat/x and main both changed
-- a.txt; main is checked out. With `twice` feat/x changed it in two commits.
-- Returns the merge request and the bare repository.
local function conflicted_mr(twice)
  H.fake()
  local up = H.git_repo({ bare = true })
  table.insert(extra, up)
  H.git(root, { "remote", "add", "lab", up })
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "b.txt", { "b" })
  H.commit_all(root, "b")
  H.git(root, { "switch", "-q", "-c", "feat/x" })
  H.write(root, "a.txt", { "feat" })
  H.write(root, "b.txt", { "b feat" })
  local sha = H.commit_all(root, "feat")
  if twice then
    H.write(root, "a.txt", { "feat again" })
    sha = H.commit_all(root, "feat again")
  end
  H.git(root, { "push", "-q", "lab", "feat/x", "feat/x:refs/merge-requests/88/head" })
  H.git(root, { "switch", "-q", "main" })
  H.git(root, { "branch", "-q", "-D", "feat/x" })
  H.write(root, "a.txt", { "main" })
  H.commit_all(root, "main")
  H.git(root, { "push", "-q", "lab", "main" })
  -- (`git remote -v` shows the path, not a GitLab URL)
  local real = gitlab.remote_for
  gitlab.remote_for = function()
    return require("gg.git").task.resolved("lab")
  end
  return { iid = 88, sha = sha, source_branch = "feat/x", target_branch = "main", source_project_id = 1, target_project_id = 1 }, up, function()
    gitlab.remote_for = real
  end
end

local function with_conflicted_mr(fn, twice)
  local mr, up, undo = conflicted_mr(twice)
  local ok, err = pcall(fn, mr, up)
  undo()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):find(root, 1, true) then
      pcall(vim.api.nvim_buf_delete, b, { force = true })
    end
  end
  assert(ok, err)
end

local function resolve(mr, path)
  if not s then
    open("gg.ui.git.log.view", {})
  end
  gitlab.resolve_conflicts(mr, X.HOST, X.PROJECT, { cwd = root, stack = s, cfg = config.get(), path = path })
end

-- wait for the menu "merge or rebase", then press `key` in it
local function choose(key)
  H.wait_for(function()
    return menu.current() ~= nil
  end, 5000)
  local m = menu.current()
  local shown = table.concat(lines(m.buf), "\n")
  keys(key)
  return m.title, shown
end

-- write a.txt, mark it resolved, and let the conflicts load again
local function settle(text)
  H.write(root, "a.txt", { text })
  H.git(root, { "add", "a.txt" })
  s:top():reload()
end

local function resolve_open()
  H.wait_for(function()
    return s:depth() == 2 and (vim.api.nvim_buf_get_name(0):find("a.txt", 1, true) ~= nil or #vim.fn.win_findbuf(vim.fn.bufnr(root .. "/a.txt")) > 0)
  end, 5000)
end

T["conflicts: the files, from a merge nobody sees"] = function()
  with_conflicted_mr(function(mr)
    eq(H.await(gitlab.conflicts(mr, X.HOST, X.PROJECT, { cwd = root })), { ["a.txt"] = "both_modified" })
    eq(H.await(require("gg.git").refs.current(root)), "main")
    eq(H.git(root, { "status", "--porcelain" }), "")
  end)
  local _, err = H.await(gitlab.conflicts({ iid = 1, sha = "a", target_branch = "main" }, X.HOST, "other/project", { cwd = root }))
  eq(err.message:find("is not a clone of other/project", 1, true) ~= nil, true)
end

T["resolve: checks out, merges, opens the merge layout; commits and pushes at the end"] = function()
  with_conflicted_mr(function(mr, up)
    local asked = {}
    vim.ui.input = function(o, cb)
      table.insert(asked, o.prompt)
      cb("y")
    end
    -- the menu dismissed: nothing happens
    resolve(mr, "a.txt")
    local title, shown = choose("<Esc>")
    eq(title, "Resolve the conflicts of !88")
    eq(shown:find("Merge lab/main into feat/x (checks out feat/x)", 1, true) ~= nil, true)
    eq(shown:find("Rebase feat/x onto lab/main, needs a force push (checks out feat/x)", 1, true) ~= nil, true)
    H.flush(30)
    eq(H.await(require("gg.git").refs.current(root)), "main")
    -- merge
    resolve(mr, "a.txt")
    choose("m")
    resolve_open()
    eq(H.await(require("gg.git").refs.current(root)), "feat/x")
    -- left and opened again: the merge goes on, nothing is asked
    s:pop()
    local n = #asked
    resolve(mr, "a.txt")
    resolve_open()
    eq(#asked, n)
    -- resolved: asked to commit and push, then back below
    local heard = H.changes(s)
    local reloaded = false
    s.screens[1].reload = function()
      reloaded = true
    end
    settle("both")
    H.wait_for(function()
      return has_notice("Pushed feat/x to lab")
    end, 5000)
    eq(asked[#asked], "All conflicts resolved. Commit the merge and push feat/x? [y/N]: ")
    eq(s:depth(), 1)
    eq(heard.merge_request, true)
    eq(reloaded, true) -- the screen it was started from
    eq(H.git(up, { "show", "feat/x:a.txt" }), "both\n")
    eq(#vim.split(vim.trim((H.git(up, { "log", "-1", "--format=%P", "feat/x" }))), " "), 2)
  end)
end

T["resolve: refused for a fork and during another operation"] = function()
  with_conflicted_mr(function(mr)
    resolve(vim.tbl_extend("force", mr, { source_project_id = 2 }))
    H.wait_for(function()
      return has_notice("comes from a fork")
    end, 5000)
    H.git(root, { "merge", "-q", "lab/feat/x" }, { ok = true })
    resolve(mr)
    H.wait_for(function()
      return has_notice("A merge is in progress on main: finish or abort it first (:GG)")
    end, 5000)
    eq(s:depth(), 1)
  end)
end

T["resolve: a local branch that went its own way is left alone"] = function()
  with_conflicted_mr(function(mr)
    H.git(root, { "switch", "-q", "-c", "feat/x", "main~1" })
    H.write(root, "own.txt", "x")
    local own = H.commit_all(root, "own")
    for key, notice in pairs({ m = "Merge failed", r = "Rebase failed" }) do
      resolve(mr)
      choose(key)
      H.wait_for(function()
        return has_notice(notice)
      end, 5000)
      eq(head_sha(), own)
      eq(s:depth(), 1)
    end
  end)
end

T["resolve: rebases instead, stop by stop; force-pushes at the end"] = function()
  with_conflicted_mr(function(mr, up)
    local asked = {}
    vim.ui.input = function(o, cb)
      table.insert(asked, o.prompt)
      cb("y")
    end
    resolve(mr, "a.txt")
    choose("r")
    resolve_open()
    local first = s:top()
    -- left and opened again: the rebase goes on, without the menu
    s:pop()
    resolve(mr, "a.txt")
    H.wait_for(function()
      return s:depth() == 2 and s:top() ~= first
    end, 5000)
    eq({ menu.current(), #asked }, { nil, 0 })
    resolve_open()
    H.flush(50)
    -- the first commit: on to the second, which is in conflict too
    first = s:top()
    settle("one")
    H.wait_for(function()
      return s:depth() == 2 and s:top() ~= first
    end, 5000)
    eq(asked, { "All conflicts resolved. Continue the rebase? [y/N]: " })
    resolve_open()
    H.flush(50)
    settle("two")
    H.wait_for(function()
      return has_notice("Force-pushed feat/x to lab")
    end, 5000)
    eq(asked[3], "Rebased feat/x. Force-push it? This replaces its commits on GitLab [y/N]: ")
    eq({ s:depth(), #asked }, { 1, 3 })
    -- a straight history on top of main
    eq(H.git(up, { "log", "--format=%s", "main..feat/x" }), "feat again\nfeat\n")
    eq(H.git(up, { "merge-base", "main", "feat/x" }), H.git(up, { "rev-parse", "main" }))
    eq(H.git(up, { "show", "feat/x:a.txt" }), "two\n")
  end, true)
end

T["resolve: the rebase is not pushed over commits it did not start from"] = function()
  with_conflicted_mr(function(mr, up)
    vim.ui.input = function(_, cb)
      cb("y")
    end
    resolve(mr, "a.txt")
    choose("r")
    resolve_open()
    H.flush(50)
    -- somebody pushes, and it is fetched, while the rebase waits
    local tree = vim.trim((H.git(root, { "rev-parse", mr.sha .. "^{tree}" })))
    local theirs = vim.trim((H.git(root, { "commit-tree", tree, "-p", mr.sha, "-m", "theirs" })))
    H.git(root, { "push", "-q", "lab", theirs .. ":refs/heads/feat/x" })
    settle("both")
    H.wait_for(function()
      return has_notice("Not pushed: lab/feat/x has commits that were not rebased")
    end, 5000)
    eq(vim.trim((H.git(up, { "rev-parse", "feat/x" }))), theirs)
  end)
end

T["resolve: a branch with merges is not rebased"] = function()
  with_conflicted_mr(function(mr)
    H.git(root, { "switch", "-q", "-c", "feat/x", "lab/feat/x" })
    H.git(root, { "switch", "-q", "-c", "side", "main~1" })
    H.write(root, "side.txt", "s")
    H.commit_all(root, "side")
    H.git(root, { "switch", "-q", "feat/x" })
    H.git(root, { "merge", "-q", "--no-edit", "side" })
    local at = head_sha()
    resolve(mr)
    choose("r")
    H.wait_for(function()
      return has_notice("feat/x contains merge commits")
    end, 5000)
    eq(head_sha(), at)
  end)
end

return T
