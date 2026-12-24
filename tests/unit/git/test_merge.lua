-- gg.git.merge against real temporary repositories: starting a merge, and
-- the paths a merge would leave in conflict.
local H = require("tests.helpers")
local git = require("gg.git")
local version = require("gg.git.version")
local eq = MiniTest.expect.equality

local root
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      root = H.git_repo()
      -- a.txt: changed on both branches; "d d.txt": deleted on topic, changed
      -- on main; clean.txt: only on topic
      H.write(root, "a.txt", { "one", "two" })
      H.write(root, "d d.txt", "d\n")
      H.commit_all(root, "first")
      H.git(root, { "branch", "old" })
      H.git(root, { "switch", "-q", "-c", "topic" })
      H.write(root, "a.txt", { "one", "topic" })
      H.write(root, "clean.txt", "c\n")
      H.git(root, { "rm", "-q", "d d.txt" })
      H.commit_all(root, "topic")
      H.git(root, { "switch", "-q", "main" })
      H.write(root, "a.txt", { "one", "main" })
      H.write(root, "d d.txt", "main\n")
      H.commit_all(root, "main")
    end,
    post_case = function()
      H.rmrf(root)
    end,
  },
})

local function head()
  return vim.trim((H.git(root, { "rev-parse", "HEAD" })))
end

T["conflicts: the paths, without touching the repository"] = function()
  local before = head()
  local list = H.await(git.merge.conflicts(root, "topic", "main"))
  eq(vim.tbl_map(function(c)
    return { c.path, c.kind }
  end, list), { { "a.txt", "both_modified" }, { "d d.txt", "deleted_by_us" } })
  eq(head(), before)
  eq(H.git(root, { "status", "--porcelain" }), "")
  eq(H.await(git.operation.state(root)), false)
end

T["conflicts: none; an unknown commit, a bad name, an old git"] = function()
  eq(H.await(git.merge.conflicts(root, "old", "main")), {})
  local _, err = H.await(git.merge.conflicts(root, "topic", "nope"))
  eq(err.kind == "git" or err.kind == "not_found", true)
  _, err = H.await(git.merge.conflicts(root, "--all", "main"))
  eq(err.kind, "validation")
  local known = version.known
  version.known = function()
    return version.parse("2.34.1")
  end
  local _, old = H.await(git.merge.conflicts(root, "topic", "main"))
  version.known = known
  eq(old.kind, "git")
  eq(old.message, "needs git 2.38 or newer (this is 2.34.1)")
end

T["start: stops on a conflict; refused while in progress"] = function()
  local res = H.await(git.merge.start(root, { rev = "topic" }))
  eq({ res.stopped, res.conflict, res.state.kind, res.state.name }, { true, true, "merge", "topic" })
  -- the markers carry the base
  eq(H.read(root .. "/a.txt"):find("|||||||", 1, true) ~= nil, true)
  local _, err = H.await(git.merge.start(root, { rev = "old" }))
  eq({ err.kind, err.message }, { "conflict", "a merge is in progress" })
end

T["start: fast-forward, merge commit, nothing to do"] = function()
  H.git(root, { "switch", "-q", "old" })
  eq(H.await(git.merge.start(root, { rev = "main", ff = "only" })), { done = true })
  eq(head(), vim.trim((H.git(root, { "rev-parse", "main" }))))
  eq(H.await(git.merge.start(root, { rev = "main", ff = "only" })), { done = true })
  H.git(root, { "reset", "-q", "--hard", "HEAD~1" })
  eq(H.await(git.merge.start(root, { rev = "main", ff = "no" })), { done = true })
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%s" }))), "Merge branch 'main' into old")
end

T["start: errors"] = function()
  local _, err = H.await(git.merge.start(root, { rev = "topic", ff = "only" }))
  eq(err.kind, "conflict")
  _, err = H.await(git.merge.start(root, { rev = "topic", ff = "maybe" }))
  eq(err.kind, "validation")
  _, err = H.await(git.merge.start(root, {}))
  eq(err.kind, "validation")
  -- local changes in the way
  H.write(root, "a.txt", "dirty\n")
  _, err = H.await(git.merge.start(root, { rev = "topic" }))
  eq(err.kind, "conflict")
  eq(H.read(root .. "/a.txt"), "dirty\n")
end

return T
