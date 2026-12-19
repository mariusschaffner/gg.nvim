-- The git output parsers, on recorded output (tests/fixtures/git).
local H = require("tests.helpers")
local eq = MiniTest.expect.equality

local function fixture(name)
  return H.read("tests/fixtures/git/" .. name .. ".txt")
end

local T = MiniTest.new_set()

T["status: branch, upstream and every kind of entry"] = function()
  local s = require("gg.git.parse.status").parse(fixture("status/mixed"))
  eq(s.branch, { oid = "3ebe6ff62110ff78b37e47649b61149c098cdab7", head = "main", detached = false, upstream = "origin/main", ahead = 1, behind = 0 })
  local by = {}
  for _, e in ipairs(s.entries) do
    by[e.path] = e
  end
  eq(#s.entries, 6)
  eq({ by["a.txt"].index, by["a.txt"].worktree, by["a.txt"].staged, by["a.txt"].unstaged }, { ".", "M", false, true })
  eq({ by["b.txt"].staged, by["b.txt"].unstaged, by["b.txt"].kind }, { true, true, "changed" })
  eq({ by["del.txt"].index, by["del.txt"].staged }, { "D", true })
  eq({ by["renamed.txt"].kind, by["renamed.txt"].orig_path, by["renamed.txt"].score }, { "renamed", "old.txt", 100 })
  eq({ by["with space.txt"].kind, by["with space.txt"].staged, by["with space.txt"].unstaged }, { "untracked", false, false })
  eq(by["newdir/"].kind, "untracked")
end

T["numstat: each commit's files, renames, binary files, an empty commit"] = function()
  local numstat = require("gg.git.parse.numstat")
  local m = numstat.by_commit(fixture("numstat/log"))
  eq(m["9fbc218465bbe72059aadb95e607cfbc91e69e30"], { { status = "D", path = "d/g", added = 0, removed = 1, binary = false } })
  eq(m["9c6cf65a4107d01d7d3f4dd0e7ae319d70892400"], {
    { status = "A", path = "bin", added = 0, removed = 0, binary = true },
    { status = "R", old_path = "f.txt", path = "h.txt", added = 1, removed = 0, binary = false },
  })
  eq(#m["8d6fe0d3b6df04383acf265f222d6fe4f831a8ac"], 2)
  eq(m["1e9bed41d23545c7f5558853a1216a95afb35d4d"], {})
  eq(numstat.by_commit(""), {})
  eq(numstat.files(fixture("numstat/diff")), {
    { status = "A", path = "bin", added = 0, removed = 0, binary = true },
    { status = "A", path = "h.txt", added = 3, removed = 0, binary = false },
  })
  eq(numstat.files(""), {})
end

T["status: conflict, detached, initial"] = function()
  local parse = require("gg.git.parse.status").parse
  local c = parse(fixture("status/conflict"))
  eq(#c.entries, 1)
  eq({ c.entries[1].path, c.entries[1].kind, c.entries[1].conflicted, c.entries[1].index .. c.entries[1].worktree }, { "b.txt", "unmerged", true, "UU" })
  eq({ c.entries[1].staged, c.entries[1].unstaged }, { false, false })
  local d = parse(fixture("status/detached"))
  eq({ d.branch.detached, d.branch.head, d.branch.upstream }, { true, nil, nil })
  local i = parse(fixture("status/initial"))
  eq({ i.branch.oid, i.branch.head }, { nil, "main" })
  eq({ i.entries[1].path, i.entries[1].index, i.entries[1].staged }, { "x.txt", "A", true })
  eq(parse("").entries, {})
end

T["log: commits with parents, refs, body"] = function()
  local log = require("gg.git.parse.log")
  local commits = log.parse(fixture("log/basic"))
  eq(#commits, 5)
  local merge = commits[1]
  eq(merge.subject, "Merge branch 'feature'")
  eq(#merge.parents, 2)
  eq(merge.short_sha, merge.sha:sub(1, 7))
  eq(merge.author, { name = "Test User", email = "test@example.com" })
  eq(merge.authored_at, 1704621600)
  eq(merge.refs, {
    { kind = "head", name = "HEAD", ref = "HEAD" },
    { kind = "branch", name = "main", ref = "refs/heads/main", current = true },
  })
  eq(commits[3].subject, "feature: ünïcode subject")
  eq(commits[3].refs, { { kind = "branch", name = "feature", ref = "refs/heads/feature" } })
  eq(commits[4].body, "A body line.\n\nSecond paragraph.")
  eq(commits[4].refs, {
    { kind = "tag", name = "v1.0", ref = "refs/tags/v1.0" },
    { kind = "tag", name = "light", ref = "refs/tags/light" },
  })
  eq(commits[5].parents, {})
  eq(commits[5].refs, { { kind = "remote", name = "origin/main", ref = "refs/remotes/origin/main" } })
  eq(commits[5].body, "")
end

T["log: a followed file's path at each commit"] = function()
  local m = require("gg.git.parse.log").paths(fixture("log/follow"))
  eq(m, {
    ["53a87255df77e7279c5d102d6253c240597ec13a"] = { path = "b.txt" },
    ["5a45df4c9f166d62abecf62a79b1c465c73e4422"] = { path = "b.txt", old_path = "a.txt" },
    ["d9bc5c966e94600703ee87cac71999e69e79cb90"] = { path = "a.txt" },
    ["feb86832d916f1a8baaa72bbd3f8aa85a1f3147c"] = { path = "a.txt" },
  })
  eq(require("gg.git.parse.log").paths(""), {})
end

T["log: ref kinds"] = function()
  local log = require("gg.git.parse.log")
  eq({ log.ref_kind("refs/heads/a/b") }, { "branch", "a/b" })
  eq({ log.ref_kind("refs/remotes/origin/x") }, { "remote", "origin/x" })
  eq({ log.ref_kind("refs/tags/v1") }, { "tag", "v1" })
  eq({ log.ref_kind("refs/stash") }, { "stash", "stash" })
  eq({ log.ref_kind("refs/notes/commits") }, { "other", "notes/commits" })
  eq(log.decorations("HEAD"), { { kind = "head", name = "HEAD", ref = "HEAD" } })
end

T["refs: branches, upstreams, tags, remote HEAD"] = function()
  local refs = require("gg.git.parse.refs").parse(fixture("refs/basic"))
  local by = {}
  for _, r in ipairs(refs) do
    by[r.ref] = r
  end
  eq(#refs, 7)
  local main = by["refs/heads/main"]
  eq({ main.name, main.kind, main.current, main.upstream, main.ahead, main.behind, main.gone }, { "main", "branch", true, "origin/main", 1, 0, false })
  local gone = by["refs/heads/gone-up"]
  eq({ gone.upstream, gone.gone, gone.ahead }, { "origin/gone-up", true, nil })
  local feature = by["refs/heads/feature"]
  eq({ feature.current, feature.upstream, feature.subject, feature.date }, { false, nil, "feature: ünïcode subject", 1704448800 })
  eq({ by["refs/remotes/origin/main"].remote, by["refs/remotes/origin/main"].name }, { "origin", "origin/main" })
  eq(by["refs/remotes/origin/HEAD"].symref, "origin/main")
  local tag = by["refs/tags/v1.0"]
  eq({ tag.kind, tag.subject, tag.commit ~= tag.sha }, { "tag", "release 1.0", true })
  eq(by["refs/tags/light"].commit, by["refs/tags/light"].sha)
end

T["stash"] = function()
  local stashes = require("gg.git.parse.stash").parse(fixture("stash/basic"))
  eq(#stashes, 2)
  eq({ stashes[1].index, stashes[1].ref, stashes[1].branch, stashes[1].message }, { 0, "stash@{0}", "main", "WIP on main: 3ebe6ff local only" })
  eq({ stashes[2].index, stashes[2].branch, stashes[2].message }, { 1, "main", "On main: my message" })
  eq(#stashes[1].sha, 40)
end

T["blame: lines and commits"] = function()
  local blame = require("gg.git.parse.blame")
  local b = blame.parse(fixture("blame/basic"))
  eq(#b.lines, 3)
  eq(vim.tbl_map(function(l)
    return l.text
  end, b.lines), { "line one", "line 2", "line three" })
  local first = b.commits[b.lines[1].sha]
  eq({ first.summary, first.boundary, first.filename, first.author.email, first.authored_at }, { "add f", true, "f.txt", "test@example.com", 1704276000 })
  local second = b.commits[b.lines[2].sha]
  eq({ second.summary, second.previous_sha, second.previous_path, second.boundary }, { "change two", b.lines[1].sha, "f.txt", false })
  eq(b.lines[3].sha, b.lines[1].sha)
  local u = blame.parse(fixture("blame/uncommitted"))
  eq(#u.lines, 4)
  eq({ u.lines[3].text, u.commits[u.lines[3].sha].uncommitted }, { "new", true })
  eq({ u.lines[4].line, u.lines[4].orig_line }, { 4, 3 })
end

T["remotes"] = function()
  local remotes = require("gg.git.parse.remotes").parse(fixture("remotes/basic"))
  eq(remotes, {
    { name = "fork", fetch_url = "git@gitlab.example.com:group/fork.git", push_url = "git@gitlab.example.com:group/fork.git" },
    { name = "origin", fetch_url = "https://gitlab.example.com/group/project.git", push_url = "git@gitlab.example.com:group/project.git" },
  })
end

T["diff: every kind of file section (gg.diff.split)"] = function()
  local sections = require("gg.diff").split(fixture("diff/mixed"))
  local by = {}
  for _, s in ipairs(sections) do
    by[s.new_path] = s
  end
  eq(#sections, 7)
  eq({ by["bin.dat"].binary, by["bin.dat"].status }, { true, "M" })
  eq({ by["del.txt"].status, by["del.txt"].deletions }, { "D", 1 })
  eq({ by["mod.txt"].additions, by["mod.txt"].deletions }, { 1, 1 })
  eq(by["nonl.txt"].status, "A")
  eq(require("gg.diff").parse(by["nonl.txt"].diff)[1].lines[1].no_newline, true)
  eq({ by["run.sh"].status, by["run.sh"].old_mode, by["run.sh"].new_mode, by["run.sh"].diff }, { "M", "100644", "100755", "" })
  eq({ by["tab\tname.txt"].status, by["tab\tname.txt"].old_path }, { "A", "tab\tname.txt" })
  eq({ by["to.txt"].status, by["to.txt"].old_path, by["to.txt"].similarity }, { "R", "from.txt", 100 })
end

return T
