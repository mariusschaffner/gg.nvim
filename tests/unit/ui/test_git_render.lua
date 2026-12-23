-- The pure parts of the git screens: status model and render, log,
-- branches and blame renderers, the diff source's file specs.
local H = require("tests.helpers")
local blame_render = require("gg.ui.git.blame.render")
local commit_render = require("gg.ui.git.commit.render")
local branches_render = require("gg.ui.git.branches.render")
local format = require("gg.ui.git.format")
local gdiff = require("gg.diff")
local log_render = require("gg.ui.git.log.render")
local model = require("gg.ui.git.status.model")
local render = require("gg.ui.git.status.render")
local source = require("gg.ui.git.source")
local text = require("gg.ui.lib.text")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local NOW = 1767225600 -- 2026-01-01T00:00:00Z

local function entry(xy, path, kind, extra)
  local x, y = xy:sub(1, 1), xy:sub(2, 2)
  local e = {
    path = path,
    kind = kind or "changed",
    index = x,
    worktree = y,
    staged = kind ~= "unmerged" and x ~= "." and x ~= "?",
    unstaged = kind ~= "unmerged" and y ~= "." and y ~= "?",
    conflicted = kind == "unmerged",
    submodule = false,
  }
  return vim.tbl_extend("force", e, extra or {})
end

local function commit(sha, subject, extra)
  return vim.tbl_extend("force", {
    sha = sha .. string.rep("0", 40 - #sha),
    short_sha = sha:sub(1, 7),
    parents = { "p" },
    author = { name = "Test User", email = "test@example.com" },
    authored_at = NOW - 7200,
    committer = { name = "Test User", email = "test@example.com" },
    committed_at = NOW - 7200,
    refs = {},
    subject = subject,
    body = "",
  }, extra or {})
end

local STATUS = {
  branch = { oid = "abc", head = "main", detached = false, upstream = "origin/main", ahead = 2, behind = 1 },
  entries = {
    entry("UU", "c.txt", "unmerged"),
    entry("??", "new.txt", "untracked"),
    entry(".M", "a.txt"),
    entry("MM", "both.txt"),
    entry("R.", "renamed.txt", "renamed", { orig_path = "old.txt", score = 100 }),
    entry("A.", "b.txt"),
    entry("!!", "ignored.txt", "ignored"),
  },
}

local function keys_of(sections)
  local out = {}
  for _, s in ipairs(sections) do
    local items = {}
    for _, it in ipairs(s.items) do
      table.insert(items, it.key .. " " .. (it.letter or ""))
    end
    out[s.key] = items
  end
  return out
end

T["model: sections in order, a file in each section it belongs to"] = function()
  local stashes = { { index = 0, ref = "stash@{0}", sha = "s1", date = NOW, message = "On main: wip" } }
  local sections = model.sections(STATUS, stashes, { commit("1234567", "one") })
  eq(vim.tbl_map(function(s)
    return s.key
  end, sections), { "conflicts", "untracked", "unstaged", "staged", "stashes", "commits" })
  eq(keys_of(sections), {
    conflicts = { "conflicts:c.txt UU" },
    untracked = { "untracked:new.txt ?" },
    unstaged = { "unstaged:a.txt M", "unstaged:both.txt M" },
    staged = { "staged:both.txt M", "staged:renamed.txt R", "staged:b.txt A" },
    stashes = { "stashes:s1 " },
    commits = { "commits:1234567000000000000000000000000000000000 " },
  })
  eq(sections[4].items[2].orig_path, "old.txt")
  eq(model.staged_count(sections), 3)
  eq(model.paths(sections[4]), { "both.txt", "renamed.txt", "b.txt" })
  eq(model.clean(sections), false)
  eq(model.clean(model.sections({ branch = STATUS.branch, entries = {} }, stashes, {})), true)
  eq(model.staged_count({}), 0)
end

T["model: parts from selected lines, line_index, operation"] = function()
  local hunks = gdiff.parse("@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n@@ -10,2 +10,3 @@\n x\n+y\n z\n")
  local parts = model.parts(hunks, { { hunk = 2, line = 2 }, { hunk = 1, line = 3 }, { hunk = 1, line = 2 } })
  eq(#parts, 2)
  eq(parts[1].hunk, hunks[1])
  eq({ parts[1].first, parts[1].last }, { 2, 3 })
  eq({ parts[2].first, parts[2].last }, { 2, 2 })
  eq(model.line_index(hunks[1], { type = "add", new_line = 2 }), 3)
  eq(model.line_index(hunks[1], { type = "delete", old_line = 2 }), 2)
  eq(model.line_index(hunks[1], { type = "add", new_line = 9 }), nil)
end

local function seg_text(segs)
  return table.concat(vim.tbl_map(function(s)
    return s[1]
  end, segs))
end

T["format: branch line, decorations, letters, ages"] = function()
  eq(seg_text(format.branch(STATUS.branch)), "⎇ main → origin/main  ↑2  ↓1")
  eq(seg_text(format.branch({ oid = "a", head = "main", upstream = "origin/main", ahead = 0, behind = 0 })), "⎇ main → origin/main  ✓ up to date")
  eq(seg_text(format.branch({ oid = "a", head = "main", upstream = "origin/main" })), "⎇ main → origin/main  gone")
  eq(seg_text(format.branch({ oid = "a", head = "topic" })), "⎇ topic  no upstream")
  eq(seg_text(format.branch({ head = "main" })), "⎇ main  no commits yet")
  eq(seg_text(format.branch({ oid = "1234567890", detached = true })), "⎇ detached at 1234567")
  local refs = {
    { kind = "head", name = "HEAD", ref = "HEAD" },
    { kind = "branch", name = "main", ref = "refs/heads/main", current = true },
    { kind = "remote", name = "origin/main", ref = "refs/remotes/origin/main" },
    { kind = "tag", name = "v1.0", ref = "refs/tags/v1.0" },
  }
  eq(seg_text(format.decorations(refs)), "HEAD → main origin/main v1.0 ")
  eq(seg_text(format.decorations({ { kind = "head", name = "HEAD", ref = "HEAD" }, refs[4] })), "HEAD v1.0 ")
  eq(format.letter_hl("A"), "GitlabGitAdded")
  eq(format.letter_hl("UU"), "GitlabGitConflict")
  eq(format.letter_hl("?"), "GitlabGitUntracked")
  eq(format.letter_hl("X"), "GitlabDetailMuted")
  eq(format.age(NOW - 7200, NOW), "2h")
  eq(format.ago(NOW - 7200, NOW), "2h ago")
  eq(format.ago(NOW, NOW), "just now")
  eq(format.ago(nil, NOW), "")
  eq(format.home("/home/u/src/x", "/home/u"), "~/src/x")
  eq(format.home("/srv/x", "/home/u"), "/srv/x")
end

local function data(extra)
  local sections = model.sections(STATUS, {}, { commit("1234567", "first commit") })
  return vim.tbl_extend("force", {
    root = "/home/u/src/proj",
    status = STATUS,
    head = commit("1234567", "first commit"),
    sections = sections,
    folded = {},
    expanded = {},
    now = NOW,
  }, extra or {})
end

T["render: header with the branch, HEAD and the operation"] = function()
  local d, title = render.header(data({ operation = "merging" }), 80)
  eq(d.lines[1], " Head      main  1234567 first commit" .. (" "):rep(26) .. "merging · 2h ago")
  eq(d.lines[2], " Upstream  origin/main" .. (" "):rep(52) .. "↑2 ↓1")
  for _, l in ipairs(d.lines) do
    eq(text.width(l), 79) -- the state ends one cell before the border
  end
  -- detached: no upstream row
  local det = render.header(data({ status = vim.tbl_extend("force", STATUS, { branch = { detached = true, oid = "1234567" } }) }), 80)
  eq(#det.lines, 1)
  eq(det.lines[1]:find("^ Head      detached  1234567 first commit +2h ago$") ~= nil, true)
  -- too narrow for the state: it goes, the left side is cut
  local narrow = render.header(data(), 24)
  eq(narrow.lines[1], " Head      main  12345…")
  local t = table.concat(vim.tbl_map(function(c)
    return c[1]
  end, title))
  eq(t:find("git › proj", 1, true) ~= nil, true)
  eq(t:find("/home/u/src/proj", 1, true) ~= nil or t:find("~", 1, true) ~= nil, true)
  eq(text.width(t), 80)
  local loading = render.header({ root = "/r", sections = {}, folded = {}, expanded = {}, now = NOW }, 40)
  eq(loading.lines[1], " Loading…")
end

T["render: sections, rows and their metadata"] = function()
  local d = render.content(data(), 70)
  eq(d.lines[1], " ▾ Conflicts 1")
  eq(d.rows[1], { kind = "section", section = "conflicts" })
  eq(d.lines[2], "  ▸ UU  c.txt")
  eq(d.rows[2].kind, "item")
  eq(d.rows[2].item.key, "conflicts:c.txt")
  local all = table.concat(d.lines, "\n")
  eq(all:find("  ▸ R   old.txt → renamed.txt", 1, true) ~= nil, true)
  eq(all:find(" ▾ Recent commits 1", 1, true) ~= nil, true)
  -- the commit row: its graph, sha, subject, age on the right
  local last = d.lines[#d.lines]
  eq(vim.startswith(last, "    ● 1234567  first commit"), true)
  eq(vim.endswith(last, "2h"), true)
  -- folded sections show only their header
  local f = render.content(data({ folded = { unstaged = true } }), 70)
  local s = table.concat(f.lines, "\n")
  eq(s:find(" ▸ Unstaged 2", 1, true) ~= nil, true)
  eq(s:find("a.txt", 1, true), nil)
  -- clean tree
  local clean = render.content(data({ sections = model.sections({ branch = STATUS.branch, entries = {} }, {}, {}) }), 70)
  eq(clean.lines[1], " Nothing to commit, working tree clean")
  -- loading and errors
  eq(render.content({ root = "/r", sections = {}, folded = {}, expanded = {}, now = NOW }, 40).lines, { " Loading…" })
  eq(render.content({ root = "/r", err = "boom", sections = {}, folded = {}, expanded = {}, now = NOW }, 40).lines, { " boom" })
end

T["render: the recent commits fill the rows the other sections leave"] = function()
  eq(render.commits_shown(40, 12, 30), 18)
  eq(render.commits_shown(40, 25, 30), render.MIN_COMMITS)
  eq(render.commits_shown(5, 0, 30), 5)
  eq(render.commits_shown(40, 12, nil), 40)
  local commits = {}
  for i = 1, 40 do
    table.insert(commits, commit(("%07d"):format(i), "c" .. i, { parents = { ("%07d"):format(i + 1) .. string.rep("0", 33) } }))
  end
  local clean = { branch = STATUS.branch, entries = {} }
  local d = render.content(data({ status = clean, sections = model.sections(clean, {}, commits), rows = 30 }), 70)
  eq(#d.lines, 30)
  eq(d.lines[3], " ▾ Recent commits 27")
  -- without the rows: every commit read
  d = render.content(data({ status = clean, sections = model.sections(clean, {}, commits) }), 70)
  eq(#d.lines, 43)
end

T["render: an inline diff under its file"] = function()
  local hunks = gdiff.parse("@@ -9,3 +9,3 @@ function foo()\n a\n-local b = 1\n+local b = 2\n c\n")
  local d = render.content(data({ expanded = { ["unstaged:a.txt"] = { status = "ready", hunks = hunks } } }), 70)
  local at
  for i, l in ipairs(d.lines) do
    if vim.startswith(l, "  ▾ M   a.txt") then
      at = i
    end
  end
  -- the file's row: open, with the lines added and removed on the right
  eq(vim.endswith(d.lines[at], "  +1 −1"), true)
  eq(text.width(d.lines[at]), 70)
  -- the hunk: its range, the function, a rule to the edge
  eq(vim.startswith(d.lines[at + 1], "    @@ -9,3 +9,3 @@ function foo() ───"), true)
  eq(text.width(d.lines[at + 1]), 70)
  eq(d.rows[at + 1].kind, "hunk")
  -- old and new line numbers, the sign, the text
  eq(d.lines[at + 2], "     9  9   a")
  eq(d.lines[at + 3], "    10    - local b = 1")
  eq(d.lines[at + 4], "       10 + local b = 2")
  eq(d.lines[at + 5], "    11 11   c")
  eq({ d.rows[at + 4].kind, d.rows[at + 4].hunk, d.rows[at + 4].line }, { "diff", 1, 3 })
  -- removed and added lines are tinted, the changed characters marked
  local tints, words = {}, {}
  for _, m in ipairs(d.marks) do
    if m.hl_eol then
      tints[m.row + 1] = m.hl
    elseif m.hl == "GitlabDiffAddText" or m.hl == "GitlabDiffDeleteText" then
      table.insert(words, { m.row + 1, d.lines[m.row + 1]:sub(m.col + 1, m.end_col) })
    end
  end
  eq(tints[at + 3], "GitlabDiffDeleteLine")
  eq(tints[at + 4], "GitlabDiffAddLine")
  eq(tints[at + 2], nil)
  eq(words, { { at + 3, "1" }, { at + 4, "2" } })
  -- a closed file: no stats
  local closed = render.content(data(), 70)
  for _, l in ipairs(closed.lines) do
    if vim.startswith(l, "  ▸ M   a.txt") then
      eq(l, "  ▸ M   a.txt")
    end
  end
  local loading = render.content(data({ expanded = { ["unstaged:a.txt"] = { status = "loading" } } }), 70)
  eq(table.concat(loading.lines, "\n"):find("    Loading…", 1, true) ~= nil, true)
  local bin = render.content(data({ expanded = { ["unstaged:a.txt"] = { status = "ready", hunks = {}, section = { binary = true } } } }), 70)
  eq(table.concat(bin.lines, "\n"):find("binary file", 1, true) ~= nil, true)
end

T["commit render: message, subject length, what is committed"] = function()
  eq({ commit_render.split("feat: x\n\n\nthe body\n\nmore\n") }, { "feat: x", { "the body", "", "more" } })
  eq({ commit_render.split("only a subject") }, { "only a subject", {} })
  eq(commit_render.message(" feat: x ", "the body"), "feat: x\n\nthe body")
  eq(commit_render.message("feat: x", "  "), "feat: x")
  eq(commit_render.counter("feat: x"), { { " 7/50 ", "GitlabCreateHint" } })
  eq(commit_render.counter(string.rep("x", 51))[1][2], "GitlabCreateCountLong")
  eq(commit_render.counter(string.rep("x", 73))[1][2], "GitlabCreateCountTooLong")
  local function file(status, path, diff)
    local sec = { old_path = path, new_path = path, status = status, binary = false, diff = diff, additions = 0, deletions = 0 }
    return { section = sec, hunks = gdiff.parse(diff) }
  end
  local groups = {
    {
      title = "Staged",
      status = "ready",
      files = { file("M", "a.txt", "@@ -1,2 +1,2 @@\n a\n-b\n+B\n"), file("A", "n.txt", "@@ -0,0 +1 @@\n+n\n") },
    },
    { title = "Already in 1234567", status = "loading", files = {} },
  }
  local d = commit_render.side(groups, 50)
  eq(d.lines[1], " Staged · 2 files                            +2 −1")
  eq(d.lines[2], "   M   a.txt                                 +1 −1")
  eq(d.lines[3], "   A   n.txt                                    +1")
  eq(d.lines[5], " Already in 1234567")
  eq(d.lines[6], "   Loading…")
  -- then each file's diff under a rule with its path
  eq(vim.startswith(d.lines[8], " M  a.txt ───"), true)
  eq(text.width(d.lines[8]), 50)
  eq(vim.startswith(d.lines[9], " @@ -1,2 +1,2 @@ ───"), true)
  eq(d.lines[11], "  2    - b")
  eq(d.lines[12], "     2 + B")
  eq(d.rows[2].kind, "file")
  eq(d.rows[11].kind, "diff")
  eq(table.concat(vim.tbl_map(function(c)
    return c[1]
  end, commit_render.side_label(groups))), " 2 files  +2 −1 ")
  local empty = commit_render.side({ { title = "Staged", status = "ready", files = {}, empty = "Nothing staged" } }, 40)
  eq(empty.lines[2], "   Nothing staged")
  -- a note first
  local noted = commit_render.side({ { title = "Staged", status = "ready", files = {} } }, 40, "The body stays")
  eq({ noted.lines[1], noted.lines[2], noted.lines[3] }, { " The body stays", "", " Staged" })
end

T["log render: rows, more, empty"] = function()
  local c = commit("abcdef1", "a subject", { refs = { { kind = "branch", name = "main", ref = "refs/heads/main" } } })
  local row = log_render.row(c, 80, NOW)
  local s = row:result()
  eq(vim.startswith(s, " abcdef1   main  a subject"), true)
  eq(vim.endswith(s, "Test User          2h"), true)
  eq(text.width(s), 80)
  local d = log_render.content({ root = "/r", commits = { c }, status = "ready", more = true, loading_more = false, now = NOW, more_key = "P" }, 80)
  eq(#d.lines, 2)
  eq(d.rows[1], { kind = "commit", commit = c })
  eq(d.lines[2], " [P] more")
  eq(d.rows[2], { kind = "more" })
  eq(log_render.content({ root = "/r", commits = {}, status = "ready", more = false, now = NOW }, 80).lines, { " No commits yet" })
  eq(log_render.content({ root = "/r", commits = {}, status = "loading", more = false, now = NOW }, 80).lines, { " Loading…" })
  local _, title = log_render.header({ root = "/x/proj", rev = "topic", commits = {}, now = NOW }, 60)
  local t = table.concat(vim.tbl_map(function(ch)
    return ch[1]
  end, title))
  eq(t:find("git › proj › log", 1, true) ~= nil, true)
  eq(t:find("topic", 1, true) ~= nil, true)
end

T["branches render: sections, current first, upstream state"] = function()
  local refs = {
    { kind = "branch", name = "zeta", ref = "refs/heads/zeta", current = false, subject = "z", date = NOW - 60 },
    { kind = "branch", name = "main", ref = "refs/heads/main", current = true, upstream = "origin/main", ahead = 1, behind = 0, subject = "m", date = NOW - 3600 },
    { kind = "branch", name = "gone", ref = "refs/heads/gone", current = false, upstream = "origin/gone", gone = true, subject = "g" },
    { kind = "remote", name = "origin/main", ref = "refs/remotes/origin/main", remote = "origin", subject = "m" },
    { kind = "tag", name = "v1", ref = "refs/tags/v1", subject = "t1", date = NOW - 100 },
    { kind = "tag", name = "v2", ref = "refs/tags/v2", subject = "t2", date = NOW - 10 },
  }
  local sections = branches_render.sections(refs)
  eq(vim.tbl_map(function(s)
    return s.key
  end, sections), { "local", "remote", "tags" })
  eq(vim.tbl_map(function(r)
    return r.name
  end, sections[1].refs), { "main", "gone", "zeta" })
  eq(vim.tbl_map(function(r)
    return r.name
  end, sections[3].refs), { "v2", "v1" })
  local d = branches_render.content({ root = "/r", sections = sections, folded = {}, status = "ready", now = NOW }, 90)
  eq(d.lines[1], " ▾ Local 3")
  eq(vim.startswith(d.lines[2], " ● main"), true)
  eq(d.lines[2]:find("→ origin/main ↑1", 1, true) ~= nil, true)
  eq(d.lines[3]:find("→ origin/gone gone", 1, true) ~= nil, true)
  eq(d.rows[2].kind, "ref")
  eq(d.rows[2].ref.name, "main")
  local folded = branches_render.content({ root = "/r", sections = sections, folded = { ["local"] = true }, status = "ready", now = NOW }, 90)
  eq(folded.lines[1], " ▸ Local 3")
  eq(folded.lines[2], "")
  eq(folded.lines[3], " ▾ Remote 1")
end

T["branches render: the clean-up list and the marks"] = function()
  local refs = {
    { kind = "branch", name = "main", current = true, merged = true, sha = "m" },
    { kind = "branch", name = "done", merged = true, sha = "d" },
    { kind = "branch", name = "gone", upstream = "origin/gone", gone = true, sha = "g" },
    { kind = "branch", name = "mr", sha = "r1" },
    { kind = "branch", name = "mr-continued", sha = "c2" },
    { kind = "branch", name = "open", sha = "o" },
    { kind = "branch", name = "trunk", merged = true, sha = "t" },
    { kind = "remote", name = "origin/trunk", remote = "origin", sha = "t" },
  }
  eq(branches_render.default_local("origin/trunk", refs), "trunk")
  eq(branches_render.default_local("main", refs), "main")
  eq(branches_render.default_local(nil, refs), nil)
  local mrs = branches_render.mr_merged(refs, { mr = { iid = 7, sha = "r1" }, ["mr-continued"] = { iid = 8, sha = "c1" } })
  eq(mrs, { mr = 7 })
  local stale = branches_render.stale(refs, "origin/trunk", mrs)
  eq(vim.tbl_map(function(x)
    return { x.ref.name, x.why, x.force }
  end, stale), { { "done", "merged", false }, { "gone", "upstream gone", true }, { "mr", "!7 merged", true } })
  local data = { root = "/r", sections = branches_render.sections(refs), folded = {}, status = "ready", now = NOW, default_local = "trunk", mrs = mrs }
  local d = branches_render.content(data, 100)
  local function row(name)
    for _, l in ipairs(d.lines) do
      if (l .. " "):find(" " .. name .. " ", 1, true) then
        return l
      end
    end
  end
  eq(row("done"):find("merged", 1, true) ~= nil, true)
  eq(row("mr"):find("!7 merged", 1, true) ~= nil, true)
  eq(row("trunk"):find("default", 1, true) ~= nil, true)
  eq(row("main"):find("merged", 1, true), nil)
  eq(row("open"):find("merged", 1, true), nil)
end

T["status model: what Z stashes"] = function()
  local files = {
    { path = "a.txt", section = "unstaged" },
    { path = "n.txt", section = "untracked" },
  }
  eq(model.stash_plan(nil, { files[1] }), { what = "a.txt", opts = { paths = { "a.txt" } } })
  eq(model.stash_plan(nil, files), { what = "2 files", opts = { paths = { "a.txt", "n.txt" }, include_untracked = true } })
  eq(model.stash_plan({ key = "unstaged" }).opts, { keep_index = true })
  eq(model.stash_plan({ key = "staged" }).opts, { staged = true })
  eq(model.stash_plan({ key = "untracked", items = { files[2] } }).opts.include_untracked, true)
  eq(model.stash_plan(nil), { what = "every change", opts = { include_untracked = true } })
end

T["blame render: a bracket per run of a commit, like gitsigns"] = function()
  local b = {
    lines = {
      { line = 1, orig_line = 1, sha = "aaaaaaaa11", text = "one" },
      { line = 2, orig_line = 2, sha = "aaaaaaaa11", text = "two" },
      { line = 3, orig_line = 3, sha = "aaaaaaaa11", text = "three" },
      { line = 4, orig_line = 4, sha = "bbbbbbbb22", text = "four" },
      { line = 5, orig_line = 5, sha = "0000000000", text = "five" },
      { line = 6, orig_line = 6, sha = "0000000000", text = "six" },
    },
    commits = {
      aaaaaaaa11 = { sha = "aaaaaaaa11", author = { name = "Test User" }, committed_at = 1762300800, summary = "first" },
      bbbbbbbb22 = { sha = "bbbbbbbb22", author = { name = "Other" }, committed_at = 1762300800, summary = "second" },
      ["0000000000"] = { sha = "0000000000", uncommitted = true, author = { name = "Not Committed Yet" } },
    },
  }
  local w = blame_render.width(b)
  eq(w, 2 + 8 + 1 + 9 + 2 + 10)
  local d = blame_render.content({ root = "/r", path = "f.txt", blame = b, status = "ready" }, w)
  local date = os.date("%Y-%m-%d", 1762300800)
  eq(d.lines, {
    "┌ aaaaaaaa Test User  " .. date,
    "│ first",
    "└",
    "╶ bbbbbbbb Other      " .. date,
    "┌ Not committed yet",
    "└",
  })
  eq(d.rows[2].commit.summary, "first")
  eq(d.rows[3].run, { first = 1, last = 3, sha = "aaaaaaaa11" })
  eq(#blame_render.runs(b), 3)
  eq(blame_render.content({ root = "/r", path = "f", status = "loading" }, 30).lines, { " Loading…" })
end

T["source: file specs and the diff of an untracked file"] = function()
  local sections = gdiff.split(table.concat({
    "diff --git a/a.txt b/a.txt",
    "index 1..2 100644",
    "--- a/a.txt",
    "+++ b/a.txt",
    "@@ -1 +1 @@",
    "-a",
    "+b",
    "",
  }, "\n"))
  local specs = source.specs(sections, { { path = "new.txt", diff = "@@ -0,0 +1 @@\n+x\n" }, { path = "img.bin" } })
  eq(#specs, 3)
  eq({ specs[1].new_path, specs[1].status, specs[1].raw == sections[1] }, { "a.txt", "M", true })
  eq({ specs[2].new_path, specs[2].status, specs[2].raw.untracked }, { "new.txt", "A", true })
  eq(specs[3].unavailable, "binary or too large")
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  H.write(dir, "t.txt", "one\ntwo\n")
  H.write(dir, "b.bin", "a\0b")
  H.write(dir, "e.txt", "")
  eq(source.added_diff(dir .. "/t.txt"), "@@ -0,0 +1,2 @@\n+one\n+two\n")
  eq(source.added_diff(dir .. "/b.bin"), nil)
  eq(source.added_diff(dir .. "/e.txt"), "")
  eq(source.added_diff(dir .. "/missing"), nil)
  eq(source.untracked({ entries = { entry("??", "u", "untracked"), entry(".M", "m") } }), { "u" })
  H.rmrf(dir)
end

T["status header: the GitLab line (merge request, pipeline, loading, error)"] = function()
  local function str(l)
    return (l:result())
  end
  local mr = { iid = 12, title = "Rotate the credentials", draft = false }
  local p = { status = "SUCCESS", sha = "abc", short_sha = "abc" }
  eq(str(render.gitlab_line({ status = "ready", branch = "b", mr = mr, pipeline = p }, "abc", 80)), " GitLab    !12 Rotate the credentials" .. (" "):rep(25) .. "pipeline ✓ passed")
  eq(str(render.gitlab_line({ status = "ready", branch = "b", pipeline = vim.tbl_extend("force", p, { status = "RUNNING" }) }, "def", 80)), " GitLab    no merge request" .. (" "):rep(28) .. "pipeline ◐ running (abc)")
  eq(str(render.gitlab_line({ status = "ready", branch = "b", mr = vim.tbl_extend("force", mr, { draft = true }) }, "abc", 80)), " GitLab    !12 Draft: Rotate the credentials")
  -- a long title is cut, the pipeline stays
  local l = str(render.gitlab_line({ status = "ready", branch = "b", mr = vim.tbl_extend("force", mr, { title = string.rep("x", 100) }), pipeline = p }, "abc", 40))
  eq(text.width(l) <= 40, true)
  eq(l:sub(-#"pipeline ✓ passed"), "pipeline ✓ passed")
  eq(str(render.gitlab_line({ status = "loading", branch = "b" }, nil, 80)), " GitLab    loading…")
  eq(str(render.gitlab_line({ status = "error", branch = "b", err = "401 Unauthorized" }, nil, 80)), " GitLab    401 Unauthorized")
  -- reloading keeps what it had
  eq(str(render.gitlab_line({ status = "loading", branch = "b", mr = mr }, nil, 80)), " GitLab    !12 Rotate the credentials")
end

-- a small history of every branch: main merged topic, wip is ahead of it
local function branchy(days)
  local function ref(kind, name, current)
    return { kind = kind, name = name, ref = name, current = current }
  end
  local function at(i)
    return { committed_at = NOW - (days and days[i] or 0) * 86400 }
  end
  local a = commit("a", "root", vim.tbl_extend("force", at(4), { parents = {} }))
  local b = commit("b", "topic work", vim.tbl_extend("force", at(3), { parents = { a.sha }, refs = { ref("branch", "topic") } }))
  local m = commit("c", "merge topic", vim.tbl_extend("force", at(2), {
    parents = { a.sha, b.sha },
    refs = { ref("head", "HEAD"), ref("branch", "main", true), ref("remote", "origin/a-rather-long-name") },
  }))
  local w = commit("d", "wip", vim.tbl_extend("force", at(1), { parents = { m.sha }, refs = { ref("branch", "feat/a-very-long-branch-name") } }))
  return { root = "/r", all = true, commits = { w, m, b, a }, status = "ready", more = false, loading_more = false, now = NOW, branch = { head = "main", ahead = 2 } }
end

T["log: a label column, each label tied to its commit"] = function()
  local d = log_render.content(branchy(), 110)
  -- the current branch keeps the first lane
  eq(d.lines[1]:find("^   ●──── feat/a%-ver…branch%-name  d") ~= nil, true)
  eq(d.lines[2]:find("^ ○─┴─┬── main ↑2 +c") ~= nil, true)
  eq(d.lines[3]:find("^ │   ●── topic +b") ~= nil, true)
  eq(vim.startswith(d.lines[4], " ●───╯" .. string.rep(" ", 27) .. "a"), true)
  for _, l in ipairs(d.lines) do
    eq(text.width(l), 110)
  end
  -- the label in the colour of its lane, the current branch filled
  local function group(row, pat)
    local col = d.lines[row]:find(pat, 1, true) - 1
    for _, m in ipairs(d.marks) do
      if m.row == row - 1 and m.col <= col and col < m.end_col then
        return m.hl
      end
    end
  end
  eq({ group(2, "○"), group(2, "main ↑2") }, { "GitlabGitGraph1", "GitlabGitLabelHead1" })
  eq({ group(1, "●"), group(1, "feat/a") }, { "GitlabGitGraph2", "GitlabGitLabel2" })
  -- a narrow window: the labels before the subjects
  local n = log_render.content(branchy(), 70)
  eq(n.lines[3]:find("^ │   ● b +topic  topic work") ~= nil, true)
  for _, l in ipairs(n.lines) do
    eq(text.width(l), 70)
  end
end

T["render: the recent commits look like the log"] = function()
  local b = branchy()
  b.branch.oid = "c"
  table.remove(b.commits, 1)
  local sections = model.sections({ branch = b.branch, entries = {} }, {}, b.commits)
  local d = render.content(data({ status = { branch = b.branch, entries = {} }, sections = sections }), 113)
  b.all = nil
  local log = log_render.content(b, 110)
  -- three cells further in, under the section's title
  eq(vim.list_slice(d.lines, #d.lines - 2), vim.tbl_map(function(l)
    return "   " .. l
  end, log.lines))
end

T["log: the working tree's row"] = function()
  eq(log_render.worktree({}), nil)
  eq(log_render.worktree(STATUS.entries), { staged = 3, unstaged = 2, untracked = 1, conflicts = 1 })
  local data = branchy()
  data.worktree = { staged = 2, unstaged = 1, untracked = 0, conflicts = 0 }
  local d = log_render.content(data, 110)
  eq(d.rows[1], { kind = "worktree" })
  eq(vim.startswith(d.lines[1], " ◌────── working tree "), true)
  eq(vim.endswith(d.lines[1], "·  2 staged · 1 unstaged"), true)
  -- dashed down to HEAD
  eq(vim.startswith(d.lines[2], " ┆ ●"), true)
  -- a log of HEAD
  data.all = nil
  data.commits = vim.list_slice(data.commits, 2)
  d = log_render.content(data, 110)
  eq(vim.startswith(d.lines[1], " ◌──── working tree "), true)
  eq(vim.startswith(d.lines[2], " ○─┬── main ↑2 "), true)
end

T["log: by date, a line where the days change; the lanes go on through it"] = function()
  local data = branchy({ 0, 1, 1, 5 })
  data.by_date = true
  local d = log_render.content(data, 110)
  local kinds = vim.tbl_map(function(i)
    return d.rows[i].kind
  end, vim.tbl_keys(d.lines))
  eq(kinds, { "commit", "rule", "commit", "commit", "rule", "commit" })
  eq({ vim.startswith(d.lines[2], "   │    ───"), vim.endswith(d.lines[2], "─── Yesterday ────") }, { true, true })
  eq({ vim.startswith(d.lines[5], " │   │  ───"), vim.endswith(d.lines[5], "─── Last 7 days ────") }, { true, true })
  eq(text.width(d.lines[5]), 110)
  -- not in the usual order
  data.by_date = nil
  eq(#log_render.content(data, 110).lines, 4)
  local _, title = log_render.header(vim.tbl_extend("force", data, { by_date = true }), 60)
  eq(table.concat(vim.tbl_map(function(c)
    return c[1]
  end, title)):find("all branches · by date", 1, true) ~= nil, true)
end

T["labels: order, what does not fit is left out; days"] = function()
  local refs = {
    { kind = "tag", name = "v1" },
    { kind = "remote", name = "origin/HEAD" },
    { kind = "remote", name = "origin/main" },
    { kind = "branch", name = "other" },
    { kind = "head", name = "HEAD" },
    { kind = "branch", name = "main", current = true },
  }
  local function str(max, list)
    return table.concat(vim.tbl_map(function(s)
      return s[1]
    end, format.labels(list or refs, "GitlabGitGraph1", max)))
  end
  eq(str(80), " main   other   origin/main   v1   origin/HEAD ")
  eq(str(24), " main   other ")
  eq(text.width(str(6)) <= 6, true)
  eq(str(24, {}), "")
  -- a merged branch that is gone: plain text in its lane's colour
  eq(format.labels({ refs[1] }, "GitlabGitGraph3", 24, nil, "old"), { { " old ", "GitlabGitGraph3" }, { " " }, { " v1 ", "GitlabGitLabelTag" } })
  -- a detached HEAD
  eq(str(24, { refs[5], refs[1] }), " HEAD   v1 ")
  eq(format.middle("feat/checkout-tax", 9), "feat…-tax")
  eq(format.middle("short", 9), "short")
  local day = 86400
  local noon = os.time({ year = 2026, month = 3, day = 15, hour = 12 })
  local function label(days)
    return (format.day(noon - days * day, noon))
  end
  eq({ label(-1), label(0), label(1), label(7), label(8), label(45) }, { "Today", "Today", "Yesterday", "Last 7 days", "Last 30 days", "Jan 2026" })
end

T["log: a pipeline column when pipelines are known"] = function()
  local c = commit("1a2b3c4", "subject")
  local with = (log_render.row(c, 80, NOW, { [c.sha] = { status = "FAILED" } }):result())
  eq(with:find("^ 1a2b3c4  ✗ subject") ~= nil, true)
  local blank = (log_render.row(c, 80, NOW, {}):result())
  eq(blank:find("^ 1a2b3c4    subject") ~= nil, true)
  local without = (log_render.row(c, 80, NOW):result())
  eq(without:find("^ 1a2b3c4  subject") ~= nil, true)
  eq(text.width(with), text.width(without))
end

return T
