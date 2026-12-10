-- Conflicts: the `ls-files -u` parser on recorded output
-- (tests/fixtures/git/unmerged) and gg.git.conflict against real temporary
-- repositories, plus the conflict style gg asks git for.
local H = require("tests.helpers")
local git = require("gg.git")
local parse = require("gg.git.parse.unmerged")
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

local function exists(rel)
  return vim.uv.fs_stat(root .. "/" .. rel) ~= nil
end

local function unmerged()
  return vim.trim((H.git(root, { "ls-files", "-u" })))
end

-- main and topic both change a.txt from "base"; topic deletes d.txt that
-- main changes; main deletes u.txt that topic changes; both add n.txt;
-- then main merges topic, which stops on all four
local function conflicts()
  H.write(root, "a.txt", { "one", "base", "three" })
  H.write(root, "d.txt", "d\n")
  H.write(root, "u.txt", "u\n")
  H.commit_all(root, "first")
  H.git(root, { "switch", "-q", "-c", "topic" })
  H.write(root, "a.txt", { "one", "theirs", "three" })
  H.git(root, { "rm", "-q", "d.txt" })
  H.write(root, "u.txt", "u topic\n")
  H.write(root, "n.txt", "n topic\n")
  H.commit_all(root, "topic")
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "a.txt", { "one", "ours", "three" })
  H.write(root, "d.txt", "d main\n")
  H.git(root, { "rm", "-q", "u.txt" })
  H.write(root, "n.txt", "n main\n")
  H.commit_all(root, "main")
  H.git(root, { "merge", "-q", "topic" }, { ok = true })
end

-- ---------------------------------------------------------------- parse

T["parse: recorded output of a merge with every kind"] = function()
  local list = parse.parse(H.read("tests/fixtures/git/unmerged/mixed.txt"))
  local kinds = {}
  for _, c in ipairs(list) do
    kinds[c.path] = c.kind
  end
  eq(kinds, {
    ["added.txt"] = "both_added",
    ["both.txt"] = "both_modified",
    ["deleted_by_them.txt"] = "deleted_by_them",
    ["deleted_by_us.txt"] = "deleted_by_us",
  })
  eq(list[2].path, "both.txt")
  eq(list[2].stages[1].mode, "100644")
  eq(#list[2].stages[3].sha, 40)
  eq(list[1].stages[1], nil)
end

T["parse: empty output and paths with spaces"] = function()
  eq(parse.parse(""), {})
  local list = parse.parse("100644 " .. ("a"):rep(40) .. " 2\tdir/a b.txt\0" .. "100644 " .. ("b"):rep(40) .. " 3\tdir/a b.txt\0")
  eq(#list, 1)
  eq(list[1].path, "dir/a b.txt")
  eq(list[1].kind, "both_added")
end

T["parse: kind from the stages"] = function()
  eq(parse.kind({ true, true, true }), "both_modified")
  eq(parse.kind({ [1] = true }), "both_deleted")
  eq(parse.kind({ [2] = true }), "added_by_us")
  eq(parse.kind({ [3] = true }), "added_by_them")
end

-- ---------------------------------------------------------------- list / versions

T["list: every unmerged path with its kind"] = function()
  conflicts()
  local list = H.await(git.conflict.list(root))
  local kinds = {}
  for _, c in ipairs(list) do
    kinds[c.path] = c.kind
  end
  eq(kinds, { ["a.txt"] = "both_modified", ["d.txt"] = "deleted_by_them", ["u.txt"] = "deleted_by_us", ["n.txt"] = "both_added" })
end

T["list: nothing in conflict"] = function()
  H.write(root, "a.txt", "a\n")
  H.commit_all(root, "first")
  eq(H.await(git.conflict.list(root)), {})
end

T["versions: base, ours and theirs"] = function()
  conflicts()
  local v = H.await(git.conflict.versions(root, "a.txt"))
  eq(v.kind, "both_modified")
  eq(v.base.text, "one\nbase\nthree\n")
  eq(v.ours.text, "one\nours\nthree\n")
  eq(v.theirs.text, "one\ntheirs\nthree\n")
  eq(v.ours.kind, "file")
  eq(v.ours.binary, false)
end

T["versions: a missing stage is nil"] = function()
  conflicts()
  local v = H.await(git.conflict.versions(root, "d.txt"))
  eq(v.kind, "deleted_by_them")
  eq(v.theirs, nil)
  eq(v.ours.text, "d main\n")
  local n = H.await(git.conflict.versions(root, "n.txt"))
  eq(n.base, nil)
  eq(n.ours.text, "n main\n")
  eq(n.theirs.text, "n topic\n")
end

T["versions: a binary file"] = function()
  H.write(root, "b.bin", "base\0\n")
  H.commit_all(root, "first")
  H.git(root, { "switch", "-q", "-c", "topic" })
  H.write(root, "b.bin", "topic\0\n")
  H.commit_all(root, "topic")
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "b.bin", "main\0\n")
  H.commit_all(root, "main")
  H.git(root, { "merge", "-q", "topic" }, { ok = true })
  local v = H.await(git.conflict.versions(root, "b.bin"))
  eq(v.ours.binary, true)
  eq(v.theirs.binary, true)
end

T["versions: not_found for a path that is not in conflict, validation without a path"] = function()
  conflicts()
  local _, err = H.await(git.conflict.versions(root, "nope.txt"))
  eq(err.kind, "not_found")
  _, err = H.await(git.conflict.versions(root, nil))
  eq(err.kind, "validation")
end

-- ---------------------------------------------------------------- take / remove / restore

T["take: ours and theirs settle the paths"] = function()
  conflicts()
  eq(H.await(git.conflict.take(root, { "a.txt" }, "theirs")), true)
  eq(H.read(root .. "/a.txt"), "one\ntheirs\nthree\n")
  eq(H.await(git.conflict.take(root, { "n.txt" }, "ours")), true)
  eq(H.read(root .. "/n.txt"), "n main\n")
  local left = unmerged()
  eq(left:find("a.txt", 1, true), nil)
  eq(left:find("n.txt", 1, true), nil)
end

T["take: the side that deleted the path deletes it"] = function()
  conflicts()
  eq(H.await(git.conflict.take(root, { "d.txt", "u.txt" }, "theirs")), true)
  eq(exists("d.txt"), false)
  eq(H.read(root .. "/u.txt"), "u topic\n")
  local left = unmerged()
  eq(left:find("d.txt", 1, true), nil)
  eq(left:find("u.txt", 1, true), nil)
end

T["take: errors"] = function()
  conflicts()
  local _, err = H.await(git.conflict.take(root, { "a.txt" }, "both"))
  eq(err.kind, "validation")
  _, err = H.await(git.conflict.take(root, { "nope.txt" }, "ours"))
  eq(err.kind, "not_found")
  _, err = H.await(git.conflict.take(root, {}, "ours"))
  eq(err.kind, "validation")
end

T["remove: deletes a path of a delete/modify conflict"] = function()
  conflicts()
  eq(H.await(git.conflict.remove(root, { "d.txt" })), true)
  eq(exists("d.txt"), false)
  eq(unmerged():find("d.txt", 1, true), nil)
end

T["restore: writes the conflict again, with the base, after it was resolved"] = function()
  conflicts()
  H.write(root, "a.txt", "edited\n")
  H.git(root, { "add", "a.txt" })
  eq(H.await(git.conflict.restore(root, { "a.txt" })), true)
  local text = H.read(root .. "/a.txt")
  eq(text:find("<<<<<<< ours", 1, true) ~= nil, true)
  eq(text:find("||||||| base", 1, true) ~= nil, true)
  eq(text:find(">>>>>>> theirs", 1, true) ~= nil, true)
  eq(unmerged():find("a.txt", 1, true) ~= nil, true)
end

T["restore: conflict for a path that never was in conflict"] = function()
  conflicts()
  H.write(root, "x.txt", "x\n")
  local _, err = H.await(git.conflict.restore(root, { "x.txt" }))
  eq(err ~= nil, true)
end

-- ---------------------------------------------------------------- conflict style

T["style: zdiff3 from git 2.35, else diff3"] = function()
  local v = H.await(git.version.check())
  local want = git.version.compare(v, git.version.parse("2.35")) >= 0 and "zdiff3" or "diff3"
  eq(H.await(git.conflict.style()), want)
end

T["operations gg runs write the base into the markers"] = function()
  H.write(root, "a.txt", { "one", "base", "three" })
  H.commit_all(root, "first")
  H.git(root, { "switch", "-q", "-c", "topic" })
  H.write(root, "a.txt", { "one", "theirs", "three" })
  H.commit_all(root, "topic")
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "a.txt", { "one", "ours", "three" })
  H.commit_all(root, "main")
  -- a stash made on topic, applied by gg on main
  H.git(root, { "switch", "-q", "topic" })
  H.write(root, "a.txt", { "one", "stashed", "three" })
  H.git(root, { "stash", "-q" })
  H.git(root, { "switch", "-q", "main" })
  local _, err = H.await(git.stash.apply(root, 0))
  eq(err.kind, "conflict")
  local text = H.read(root .. "/a.txt")
  eq(text:find("|||||||", 1, true) ~= nil, true)
end

return T
