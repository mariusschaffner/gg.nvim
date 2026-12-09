-- Operations in progress: the parser on recorded git files
-- (tests/fixtures/git/operation) and gg.git.operation against real
-- temporary repositories (merge, cherry-pick, revert, rebase).
local H = require("tests.helpers")
local git = require("gg.git")
local parse = require("gg.git.parse.operation")
local eq = MiniTest.expect.equality

local root
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      root = H.git_repo()
    end,
    post_case = function()
      H.rmrf(root)
    end,
  },
})

local function fixture(dir)
  local out = {}
  for _, n in ipairs({ "HEAD", "MERGE_HEAD", "MERGE_MSG", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer_todo", "sequencer_head" }) do
    local ok, s = pcall(H.read, "tests/fixtures/git/operation/" .. dir .. "/" .. n)
    out[n] = ok and s or nil
  end
  return out
end

local function subjects(rev)
  local out = H.git(root, { "log", "--format=%s", rev or "HEAD" })
  return vim.split(vim.trim(out), "\n", { plain = true })
end

-- "first" on main; topic: "topic a", "topic x", "topic a again" (a.txt and
-- x.txt); then main changes a.txt too, so a.txt conflicts with topic
local function branches()
  H.write(root, "a.txt", "a\n")
  H.commit_all(root, "first")
  H.git(root, { "switch", "-q", "-c", "topic" })
  H.write(root, "a.txt", "t1\n")
  H.commit_all(root, "topic a")
  H.write(root, "x.txt", "x\n")
  H.commit_all(root, "topic x")
  H.write(root, "a.txt", "t3\n")
  H.commit_all(root, "topic a again")
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "a.txt", "m\n")
  H.commit_all(root, "main a")
end

-- ---------------------------------------------------------------- parse

T["parse: a merge"] = function()
  local st = parse.state(fixture("merge"))
  eq(st.kind, "merge")
  eq(st.branch, "main")
  eq(#st.heads, 1)
  eq(st.name, "topic")
  eq(st.message, "Merge branch 'topic'")
end

T["parse: a single cherry-pick"] = function()
  local st = parse.state(fixture("cherry_pick"))
  eq(st.kind, "cherry_pick")
  eq(st.current.action, "pick")
  eq(#st.current.sha, 40)
  eq(st.todo, {})
  eq(st.message, "topic a")
end

T["parse: a series of cherry-picks stopped at its first step"] = function()
  local st = parse.state(fixture("cherry_pick_series"))
  eq(st.kind, "cherry_pick")
  eq(st.current.subject, "topic a")
  eq(#st.current.sha, 40)
  eq(st.todo, { { action = "pick", sha = "342cc05", subject = "topic a again" } })
  eq(#st.sequence_head, 40)
end

T["parse: a series of reverts"] = function()
  local st = parse.state(fixture("revert_series"))
  eq(st.kind, "revert")
  eq(st.branch, "topic")
  eq(st.current.action, "revert")
  eq(st.current.subject, "topic a")
  eq(st.todo, {})
  eq(st.message, 'Revert "topic a"')
end

T["parse: nothing in progress; names in merge messages; todo lines"] = function()
  eq(parse.state({ HEAD = "ref: refs/heads/main\n" }), nil)
  eq(parse.branch("1a2b3c4d\n"), nil)
  eq(parse.merge_name("Merge remote-tracking branch 'origin/main'"), "origin/main")
  eq(parse.merge_name("Merge branch 'feature' of https://example.com/group/project"), "feature")
  eq(parse.merge_name("Merge tag 'v1.2'"), "v1.2")
  eq(parse.merge_name("Merge commit '1a2b3c4'"), "1a2b3c4")
  eq(parse.merge_name("Merge branches 'a' and 'b'"), nil)
  eq(parse.first_line("# comment\n\nSubject\nbody"), "Subject")
  eq(parse.steps("# c\np 1a2b fix\nrevert 3c4d\nexec make\n"), {
    { action = "pick", sha = "1a2b", subject = "fix" },
    { action = "revert", sha = "3c4d" },
  })
  -- a series whose current commit was committed by hand: nothing stopped
  local st = parse.state({ sequencer_todo = "pick 1a2b3c4 one\npick 5e6f7a8 two\n" })
  eq(st.kind, "cherry_pick")
  eq(st.current, nil)
  eq(#st.todo, 2)
end

-- ---------------------------------------------------------------- state

T["state: false when nothing is in progress"] = function()
  H.write(root, "a.txt", "a\n")
  H.commit_all(root, "first")
  eq(H.await(git.operation.state(root)), false)
  local _, err = H.await(git.operation.continue(root))
  eq(err.kind, "not_found")
  _, err = H.await(git.operation.abort(root))
  eq(err.kind, "not_found")
end

T["merge: state with the incoming commits; continue commits the merge"] = function()
  branches()
  H.git(root, { "merge", "topic" }, { ok = true })
  local st = H.await(git.operation.state(root))
  eq(st.kind, "merge")
  eq(st.branch, "main")
  eq(st.name, "topic")
  eq(st.incoming_total, 3)
  eq(vim.tbl_map(function(c)
    return c.subject
  end, st.incoming), { "topic a again", "topic x", "topic a" })
  -- a merge cannot be skipped
  local _, err = H.await(git.operation.skip(root))
  eq(err.kind, "validation")
  H.write(root, "a.txt", "resolved\n")
  H.git(root, { "add", "a.txt" })
  local res = H.await(git.operation.continue(root))
  eq(res, { done = true })
  eq(subjects()[1], "Merge branch 'topic'")
  eq(H.await(git.operation.state(root)), false)
end

T["merge: abort goes back"] = function()
  branches()
  local before = vim.trim((H.git(root, { "rev-parse", "HEAD" })))
  H.git(root, { "merge", "topic" }, { ok = true })
  eq(H.await(git.operation.abort(root)), true)
  eq(vim.trim((H.git(root, { "rev-parse", "HEAD" }))), before)
  eq(H.read(root .. "/a.txt"), "m\n")
  eq(H.await(git.operation.state(root)), false)
end

T["cherry-pick: a series stops, continues, stops again, finishes"] = function()
  branches()
  -- "topic x" goes cleanly, "topic a" conflicts, "topic a again" too
  H.git(root, { "cherry-pick", "topic~1", "topic~2", "topic" }, { ok = true })
  local st = H.await(git.operation.state(root))
  eq(st.kind, "cherry_pick")
  eq(st.done, 1)
  eq(st.current.subject, "topic a")
  eq(#st.todo, 1)
  eq(st.total, 3)
  H.write(root, "a.txt", "resolved\n")
  H.git(root, { "add", "a.txt" })
  local res = H.await(git.operation.continue(root))
  eq(res.stopped, true)
  eq(res.conflict, true)
  eq(res.state.current.subject, "topic a again")
  eq(res.state.done, 2)
  -- skip the last one: done
  res = H.await(git.operation.skip(root))
  eq(res, { done = true })
  eq(subjects(), { "topic a", "topic x", "main a", "first" })
end

T["cherry-pick: a single one; abort"] = function()
  branches()
  local before = vim.trim((H.git(root, { "rev-parse", "HEAD" })))
  H.git(root, { "cherry-pick", "topic~2" }, { ok = true })
  local st = H.await(git.operation.state(root))
  eq(st.kind, "cherry_pick")
  eq(st.current.subject, "topic a")
  eq(st.total, 1)
  eq(H.await(git.operation.abort(root)), true)
  eq(vim.trim((H.git(root, { "rev-parse", "HEAD" }))), before)
  eq(H.await(git.operation.state(root)), false)
end

T["revert: stops on a conflict, continues with git's message"] = function()
  branches()
  H.git(root, { "switch", "-q", "topic" })
  H.git(root, { "revert", "--no-edit", "HEAD~2" }, { ok = true })
  local st = H.await(git.operation.state(root))
  eq(st.kind, "revert")
  eq(st.branch, "topic")
  eq(st.current.subject, "topic a")
  eq(st.message, 'Revert "topic a"')
  H.write(root, "a.txt", "a\n")
  H.git(root, { "add", "a.txt" })
  eq(H.await(git.operation.continue(root)), { done = true })
  eq(subjects()[1], 'Revert "topic a"')
end

T["rebase: the same calls follow a rebase"] = function()
  branches()
  H.git(root, { "switch", "-q", "topic" })
  H.git(root, { "rebase", "main" }, { ok = true, env = { GIT_EDITOR = "true" } })
  local st = H.await(git.operation.state(root))
  eq(st.kind, "rebase")
  eq(st.branch, "topic")
  eq(st.rebase.branch, "topic")
  local res = H.await(git.operation.skip(root))
  eq(res.stopped, true)
  eq(res.state.kind, "rebase")
  eq(H.await(git.operation.abort(root)), true)
  eq(H.await(git.operation.state(root)), false)
  eq(subjects("topic")[1], "topic a again")
end

return T
