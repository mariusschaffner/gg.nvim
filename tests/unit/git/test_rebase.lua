-- Rebases: the todo and state parser (pure, on recorded rebase-merge files)
-- and gg.git.rebase against real temporary repositories.
local H = require("tests.helpers")
local git = require("gg.git")
local parse = require("gg.git.parse.rebase")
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

local function files(dir)
  local out = {}
  for _, n in ipairs({ "head-name", "onto", "orig-head", "done", "git-rebase-todo", "stopped-sha" }) do
    local ok, s = pcall(H.read, "tests/fixtures/git/rebase/" .. dir .. "/" .. n)
    out[n] = ok and s or nil
  end
  return out
end

local function sha(rev)
  return vim.trim((H.git(root, { "rev-parse", rev })))
end

local function subjects(rev)
  local out = H.git(root, { "log", "--format=%s", rev or "HEAD" })
  return vim.split(vim.trim(out), "\n", { plain = true })
end

local function message(rev)
  return vim.trim((H.git(root, { "log", "-1", "--format=%B", rev or "HEAD" })))
end

local function in_progress()
  return vim.uv.fs_stat(root .. "/.git/rebase-merge") ~= nil
end

-- base, then three commits on main: "add b", "change a", "add d"
local function history()
  H.write(root, "a.txt", "a\n")
  local base = H.commit_all(root, "base")
  H.write(root, "b.txt", "b\n")
  local b = H.commit_all(root, "add b")
  H.write(root, "a.txt", "c\n")
  local c = H.commit_all(root, "change a")
  H.write(root, "d.txt", "d\n")
  local d = H.commit_all(root, "add d")
  return base, b, c, d
end

-- ---------------------------------------------------------------- parse

T["parse: a todo from a plan, messages set by exec steps"] = function()
  local steps = {
    { action = "pick", sha = "aaaaaaa1" },
    { action = "reword", sha = "bbbbbbb2", message = "New b" },
    { action = "drop", sha = "ccccccc3" },
    { action = "pick", sha = "ddddddd4" },
    { action = "squash", sha = "eeeeeee5", message = "D and E" },
    { action = "fixup", sha = "fffffff6" },
  }
  eq(parse.check(steps), nil)
  local todo, msgs = parse.todo(steps, "/g/gg-rebase")
  local amend = "exec git commit --amend --only --no-verify --allow-empty --cleanup=whitespace -F "
  eq(vim.split(todo, "\n", { plain = true }), {
    "pick aaaaaaa1",
    "pick bbbbbbb2",
    amend .. "'/g/gg-rebase/msg-1'",
    "drop ccccccc3",
    "pick ddddddd4",
    "fixup eeeeeee5",
    "fixup fffffff6",
    amend .. "'/g/gg-rebase/msg-2'",
    "",
  })
  eq(msgs, { { path = "/g/gg-rebase/msg-1", message = "New b" }, { path = "/g/gg-rebase/msg-2", message = "D and E" } })
end

T["parse: a fold after a drop still folds into the commit before"] = function()
  local todo = parse.todo({
    { action = "pick", sha = "aaaaaaa1" },
    { action = "drop", sha = "bbbbbbb2" },
    { action = "squash", sha = "ccccccc3", message = "A+C" },
  }, "/d")
  eq(todo:match("^pick aaaaaaa1\nfixup ccccccc3\nexec [^\n]+'/d/msg%-1'\ndrop bbbbbbb2\n$") ~= nil, true)
end

T["parse: check refuses bad plans"] = function()
  eq(parse.check({}) ~= nil, true)
  eq(parse.check({ { action = "edit", sha = "aaaaaaa1" } }):find("unknown action", 1, true) ~= nil, true)
  eq(parse.check({ { action = "pick", sha = "--exec" } }):find("not a commit", 1, true) ~= nil, true)
  eq(parse.check({ { action = "reword", sha = "aaaaaaa1" } }):find("needs a message", 1, true) ~= nil, true)
  eq(parse.check({ { action = "fixup", sha = "aaaaaaa1" } }):find("no commit before it", 1, true) ~= nil, true)
  eq(parse.check({ { action = "pick", sha = "aaaaaaa1" }, { action = "squash", sha = "bbbbbbb2" } }):find("need a message", 1, true) ~= nil, true)
  eq(parse.shell_quote("it's"), "'it'\\''s'")
end

T["parse: a stopped rebase gg started (recorded)"] = function()
  local st = parse.state("merge", files("stopped"))
  eq(st.branch, "main")
  eq(st.onto, "a5fd33f0f12752c5e775a91af7e465dae0d1f8af")
  eq(st.by_gg, true)
  eq(#st.done, 2)
  eq(st.done[1].action, "pick")
  eq(st.done[1].reworded, true)
  eq(st.done[2].sha, "2dad838e1e36bf924e295ac9daf66efb04b2301e")
  eq(st.done[1].subject, "add b")
  eq(st.done[2].reworded, nil)
  eq(st.done[2].subject, "change a")
  eq(st.todo, { { action = "fixup", sha = "e0881f4dca3cce304ba70885924c2a7b35199f62", subject = "add d" } })
  eq(st.orig_head, "e0881f4dca3cce304ba70885924c2a7b35199f62")
  eq(st.stopped, "2dad838e1e36bf924e295ac9daf66efb04b2301e")
  eq({ parse.progress(st) }, { 2, 3 })
end

T["parse: a rebase started outside gg, with edit and exec lines (recorded)"] = function()
  local st = parse.state("merge", files("edit"))
  eq(st.by_gg, false)
  eq(st.done[2], { action = "edit", sha = "2dad838e1e36bf924e295ac9daf66efb04b2301e", subject = "change a" })
  eq(st.todo[1], { action = "exec", arg = "make test" })
  eq(st.todo[2], { action = "exec", arg = "true" })
  eq(st.todo[3].subject, "add d")
  eq({ parse.progress(st) }, { 2, 3 })
end

T["parse: steps, abbreviations, fixup -C, the apply backend, reflog subjects"] = function()
  eq(parse.step("# a comment"), nil)
  eq(parse.step("   "), nil)
  eq(parse.step("p 1a2b3c4 subject here"), { action = "pick", sha = "1a2b3c4", subject = "subject here" })
  eq(parse.step("fixup -C 1a2b3c4 # x"), { action = "fixup", sha = "1a2b3c4", subject = "x" })
  eq(parse.step("b"), { action = "break" })
  eq(parse.step("label onto"), { action = "label", arg = "onto" })
  local st = parse.state("apply", { ["head-name"] = "refs/heads/topic\n", next = "2\n", last = "5\n" })
  eq({ st.branch, st.current, st.total }, { "topic", 2, 5 })
  eq({ parse.progress(st) }, { 2, 5 })
  eq(parse.is_finish("rebase (finish): refs/heads/topic onto 1a2b"), true)
  eq(parse.is_finish("rebase -i (finish): returning to refs/heads/topic"), true)
  eq(parse.is_finish("commit: x"), false)
end

-- ---------------------------------------------------------------- resource

T["range: commits above a base, onto another branch, left out, merges, pushed"] = function()
  local base, b, c, d = history()
  local r = H.await(git.rebase.range(root, { upstream = base }))
  eq(vim.tbl_map(function(x)
    return x.sha
  end, r.commits), { d, c, b })
  eq(r.branch, "main")
  eq(r.head, d)
  eq(r.onto.sha, base)
  eq(r.base, base)
  eq(r.merges, {})
  eq(r.pushed, {})
  eq(r.upstream_branch, nil)
  -- another branch that already has "add d"
  H.git(root, { "checkout", "-q", "-b", "other", base })
  H.git(root, { "cherry-pick", d }, {})
  H.git(root, { "checkout", "-q", "main" })
  r = H.await(git.rebase.range(root, { upstream = "other" }))
  eq(#r.commits, 2)
  eq(#r.left_out, 1)
  eq(r.left_out[1].subject, "add d")
  eq(r.onto.subject, "add d")
  eq(r.base, base)
  -- pushed: an upstream at "add b"
  local remote = H.git_repo({ bare = true })
  H.git(root, { "remote", "add", "origin", remote })
  H.git(root, { "push", "-q", "origin", b .. ":refs/heads/main" })
  H.git(root, { "fetch", "-q", "origin" })
  H.git(root, { "branch", "-q", "--set-upstream-to=origin/main" })
  r = H.await(git.rebase.range(root, { upstream = base }))
  eq(r.upstream_branch, "origin/main")
  eq(r.pushed, { [b] = true })
  -- every commit
  r = H.await(git.rebase.range(root, { root = true }))
  eq(#r.commits, 4)
  eq(r.onto, nil)
  H.rmrf(remote)
  local _, err = H.await(git.rebase.range(root, {}))
  eq(err.kind, "validation")
  _, err = H.await(git.rebase.range(root, { upstream = base, limit = 2 }))
  eq(err.kind, "validation")
end

T["start: reorder, reword, squash, fixup, drop in one rebase"] = function()
  local base, b, c, d = history()
  H.write(root, "e.txt", "e\n")
  local e = H.commit_all(root, "add e")
  local res, err = H.await(git.rebase.start(root, {
    upstream = base,
    steps = {
      { action = "pick", sha = c },
      { action = "reword", sha = b, message = "Add b, reworded\n\nwith a body" },
      { action = "drop", sha = d },
      { action = "squash", sha = e, message = "B and E" },
    },
  }), 10000)
  eq(err, nil)
  eq(res, { done = true })
  eq(subjects(), { "B and E", "change a", "base" })
  eq(H.read(root .. "/e.txt"), "e\n")
  eq(vim.uv.fs_stat(root .. "/d.txt"), nil)
  eq(in_progress(), false)
  eq(vim.uv.fs_stat(root .. "/.git/gg-rebase"), nil)
  -- a reword alone
  res = H.await(git.rebase.start(root, {
    upstream = base,
    steps = { { action = "reword", sha = sha("HEAD~1"), message = "Change a\n\nbody" }, { action = "pick", sha = sha("HEAD") } },
  }), 10000)
  eq(res.done, true)
  eq(message("HEAD~1"), "Change a\n\nbody")
  eq(message("HEAD"), "B and E")
end

T["start: onto another branch; local changes need autostash"] = function()
  local base, b = history()
  H.git(root, { "checkout", "-q", "-b", "topic", b })
  H.write(root, "t.txt", "t\n")
  local t = H.commit_all(root, "topic work")
  H.write(root, "b.txt", "dirty\n")
  local _, err = H.await(git.rebase.start(root, { upstream = "main", steps = { { action = "pick", sha = t } } }), 10000)
  eq(err ~= nil, true)
  eq(in_progress(), false)
  local res = H.await(git.rebase.start(root, { upstream = "main", steps = { { action = "pick", sha = t } }, autostash = true }), 10000)
  eq(res.done, true)
  eq(subjects(), { "topic work", "add d", "change a", "add b", "base" })
  eq(H.read(root .. "/b.txt"), "dirty\n")
  eq(base ~= nil, true)
end

T["start: a conflict stops; state; continue keeps the message and finishes"] = function()
  local base, _, c, d = history()
  H.git(root, { "checkout", "-q", "-b", "other", base })
  H.write(root, "a.txt", "X\n")
  H.commit_all(root, "other a")
  H.git(root, { "checkout", "-q", "main" })
  local r = H.await(git.rebase.range(root, { upstream = "other" }))
  local steps = {}
  for i = #r.commits, 1, -1 do
    table.insert(steps, { action = "pick", sha = r.commits[i].sha })
  end
  steps[1] = { action = "reword", sha = steps[1].sha, message = "B, reworded" }
  local res, err = H.await(git.rebase.start(root, { upstream = "other", steps = steps }), 10000)
  eq(err, nil)
  eq(res.stopped, true)
  eq(res.conflict, true)
  eq(in_progress(), true)
  local st = H.await(git.rebase.state(root))
  eq(st.branch, "main")
  eq(st.by_gg, true)
  eq(st.stopped, c)
  eq(st.done[1].reworded, true)
  eq(st.todo[1].sha, d)
  -- continue before resolving: still stopped
  res = H.await(git.rebase.continue(root), 10000)
  eq(res.stopped, true)
  H.write(root, "a.txt", "resolved\n")
  H.git(root, { "add", "a.txt" })
  res = H.await(git.rebase.continue(root), 10000)
  eq(res, { done = true })
  eq(subjects(), { "add d", "change a", "B, reworded", "other a", "base" })
  eq(H.await(git.rebase.state(root)), false)
end

T["skip and abort; continue without a rebase"] = function()
  local base = history()
  H.git(root, { "checkout", "-q", "-b", "other", base })
  H.write(root, "a.txt", "X\n")
  H.commit_all(root, "other a")
  H.git(root, { "checkout", "-q", "main" })
  local before = sha("HEAD")
  local r = H.await(git.rebase.range(root, { upstream = "other" }))
  local steps = {}
  for i = #r.commits, 1, -1 do
    table.insert(steps, { action = "pick", sha = r.commits[i].sha })
  end
  local res = H.await(git.rebase.start(root, { upstream = "other", steps = steps }), 10000)
  eq(res.stopped, true)
  res = H.await(git.rebase.skip(root), 10000)
  eq(res.done, true)
  eq(subjects(), { "add d", "add b", "other a", "base" })
  -- again, then abort
  H.git(root, { "reset", "-q", "--hard", before })
  res = H.await(git.rebase.start(root, { upstream = "other", steps = steps }), 10000)
  eq(res.stopped, true)
  eq(H.await(git.rebase.abort(root), 10000), true)
  eq(sha("HEAD"), before)
  eq(in_progress(), false)
  local _, err = H.await(git.rebase.continue(root))
  eq(err.kind, "not_found")
  _, err = H.await(git.rebase.abort(root))
  eq(err.kind, "not_found")
end

T["start: validation"] = function()
  local _, err = H.await(git.rebase.start(root, { steps = { { action = "pick", sha = "aaaaaaa" } } }))
  eq(err.kind, "validation")
  _, err = H.await(git.rebase.start(root, { upstream = "main", steps = { { action = "reword", sha = "aaaaaaa" } } }))
  eq(err.kind, "validation")
  _, err = H.await(git.rebase.start(root, { upstream = "-x", steps = { { action = "pick", sha = "aaaaaaa" } } }))
  eq(err.kind, "validation")
end

T["undo: back to before the last rebase, only right after it"] = function()
  local base, b, c, d = history()
  eq(H.await(git.rebase.undo_target(root)), false)
  local res = H.await(git.rebase.start(root, { upstream = base, steps = { { action = "pick", sha = c }, { action = "pick", sha = b }, { action = "pick", sha = d } } }), 10000)
  eq(res.done, true)
  local target = H.await(git.rebase.undo_target(root))
  eq(target.branch, "main")
  eq(target.to, d)
  eq(target.from, sha("HEAD"))
  H.write(root, "local.txt", "keep\n")
  eq(H.await(git.rebase.undo(root, target)), true)
  eq(sha("HEAD"), d)
  eq(H.read(root .. "/local.txt"), "keep\n")
  eq(H.await(git.rebase.undo_target(root)), false)
  local _, err = H.await(git.rebase.undo(root, target))
  eq(err.kind, "conflict")
end

T["fixup: staged changes into HEAD (amend) or an older commit"] = function()
  local _, b = history()
  local _, err = H.await(git.rebase.fixup(root, b))
  eq(err.kind, "validation")
  H.write(root, "b.txt", "b fixed\n")
  H.git(root, { "add", "b.txt" })
  H.write(root, "d.txt", "unstaged\n")
  local res
  res, err = H.await(git.rebase.fixup(root, b), 10000)
  eq(err, nil)
  eq(res.done, true)
  eq(subjects(), { "add d", "change a", "add b", "base" })
  eq(vim.trim((H.git(root, { "show", "HEAD~2:b.txt" }))), "b fixed")
  eq(H.read(root .. "/d.txt"), "unstaged\n")
  -- HEAD: an amend
  H.write(root, "x.txt", "x\n")
  H.git(root, { "add", "x.txt" })
  res = H.await(git.rebase.fixup(root, "HEAD"), 10000)
  eq(res.done, true)
  eq(subjects()[1], "add d")
  eq(vim.trim((H.git(root, { "show", "--name-only", "--format=", "HEAD" }))):find("x.txt", 1, true) ~= nil, true)
end

T["fixup: not in the history; a merge above"] = function()
  local base = history()
  H.git(root, { "checkout", "-q", "-b", "side", base })
  H.write(root, "s.txt", "s\n")
  local side = H.commit_all(root, "side")
  H.git(root, { "checkout", "-q", "main" })
  H.write(root, "y.txt", "y\n")
  H.git(root, { "add", "y.txt" })
  local _, err = H.await(git.rebase.fixup(root, side), 5000)
  eq(err.kind, "validation")
  H.git(root, { "stash", "-q" })
  H.git(root, { "merge", "-q", "--no-edit", "side" })
  H.git(root, { "stash", "pop", "-q" })
  H.git(root, { "add", "y.txt" })
  local head = sha("HEAD")
  _, err = H.await(git.rebase.fixup(root, base), 5000)
  eq(err.kind, "validation")
  eq(sha("HEAD"), head)
end

T["commit: amend --only keeps the staged changes out"] = function()
  history()
  H.write(root, "s.txt", "staged\n")
  H.git(root, { "add", "s.txt" })
  local c = H.await(git.commit.create(root, "Reworded", { amend = true, only = true }), 5000)
  eq(c.subject, "Reworded")
  eq(vim.trim((H.git(root, { "diff", "--cached", "--name-only" }))), "s.txt")
  local _, err = H.await(git.commit.create(root, "x", { only = true }))
  eq(err.kind, "validation")
end

T["push: force with lease at a sha"] = function()
  local base, b = history()
  local remote = H.git_repo({ bare = true })
  H.git(root, { "remote", "add", "origin", remote })
  H.git(root, { "push", "-q", "-u", "origin", "main" })
  local pushed = sha("HEAD")
  H.git(root, { "reset", "-q", "--hard", b })
  local _, err = H.await(git.remote.push(root, { branch = "main", force_with_lease = base }), 10000)
  eq(err.kind, "conflict")
  local ok = H.await(git.remote.push(root, { branch = "main", force_with_lease = pushed }), 10000)
  eq(ok, true)
  eq(vim.trim((H.git(remote, { "rev-parse", "main" }))), b)
  _, err = H.await(git.remote.push(root, { force_with_lease = pushed }))
  eq(err.kind, "validation")
  H.rmrf(remote)
end

return T
