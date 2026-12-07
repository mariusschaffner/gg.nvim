-- Patches (gg.git.patch, pure) and staging through them in real
-- repositories: hunks and single lines, staged, unstaged and discarded.
local H = require("tests.helpers")
local git = require("gg.git")
local gdiff = require("gg.diff")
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

local function lines_of(text)
  local out = vim.split(text, "\n", { plain = true })
  if out[#out] == "" then
    out[#out] = nil
  end
  return out
end

-- the file's content in the index and in the working tree
local function index(path)
  return lines_of(H.git(root, { "show", ":" .. path }))
end
local function worktree(path)
  return lines_of(H.read(root .. "/" .. path))
end

local function section(kind, path)
  local sections = H.await(git.diff[kind](root, { paths = { path } }))
  eq(#sections, 1)
  return sections[1], gdiff.parse(sections[1].diff)
end

-- index into hunk.lines of the line with `text` and `kind`
local function find(hunk, kind, text)
  for i, l in ipairs(hunk.lines) do
    if l.kind == kind and l.text == text then
      return i
    end
  end
  error("no " .. kind .. " line " .. text)
end

T["patch: forward drops unselected adds, keeps unselected deletes as context"] = function()
  local sec = { old_path = "f", new_path = "f", status = "M" }
  local hunk = gdiff.parse("@@ -1,3 +1,3 @@\n a\n-b\n+B\n+C\n c\n")[1]
  -- only "+B"
  eq(git.patch.build(sec, { { hunk = hunk, first = 3, last = 3 } }), table.concat({
    "diff --git a/f b/f", "--- a/f", "+++ b/f", "@@ -1,3 +1,4 @@", " a", " b", "+B", " c", "",
  }, "\n"))
  -- reverse (unstage/discard): unselected adds are context, unselected deletes dropped
  eq(git.patch.build(sec, { { hunk = hunk, first = 2, last = 2 } }, true), table.concat({
    "diff --git a/f b/f", "--- a/f", "+++ b/f", "@@ -1,5 +1,4 @@", " a", "-b", " B", " C", " c", "",
  }, "\n"))
  -- nothing selected
  eq(git.patch.build(sec, { { hunk = hunk, first = 1, last = 1 } }), nil)
end

T["patch: new and deleted files, quoted paths, no newline"] = function()
  local hunk = gdiff.parse("@@ -0,0 +1,2 @@\n+x\n+y\n\\ No newline at end of file\n")[1]
  local new = { old_path = "a b\t", new_path = "a b\t", status = "A", new_mode = "100755" }
  eq(git.patch.build(new, { { hunk = hunk } }), table.concat({
    'diff --git "a/a b\\t" "b/a b\\t"', "new file mode 100755", "--- /dev/null", '+++ "b/a b\\t"', "@@ -0,0 +1,2 @@", "+x", "+y",
    "\\ No newline at end of file", "",
  }, "\n"))
  -- unstaging part of a new file keeps the file
  eq(git.patch.build(new, { { hunk = hunk, first = 2, last = 2 } }, true), table.concat({
    'diff --git "a/a b\\t" "b/a b\\t"', '--- "a/a b\\t"', '+++ "b/a b\\t"', "@@ -1,1 +1,2 @@", " x", "+y",
    "\\ No newline at end of file", "",
  }, "\n"))
  local del = gdiff.parse("@@ -1,2 +0,0 @@\n-x\n-y\n")[1]
  local gone = { old_path = "d", new_path = "d", status = "D", old_mode = "100644" }
  eq(git.patch.build(gone, { { hunk = del } }), table.concat({
    "diff --git a/d b/d", "deleted file mode 100644", "--- a/d", "+++ /dev/null", "@@ -1,2 +0,0 @@", "-x", "-y", "",
  }, "\n"))
  -- staging part of a deletion keeps the file
  eq(git.patch.build(gone, { { hunk = del, first = 1, last = 1 } }), table.concat({
    "diff --git a/d b/d", "--- a/d", "+++ b/d", "@@ -1,2 +1,1 @@", "-x", " y", "",
  }, "\n"))
end

T["patch: several hunks shift the other side's start"] = function()
  local sec = { old_path = "f", new_path = "f", status = "M" }
  local hunks = gdiff.parse("@@ -1,2 +1,3 @@\n a\n+n\n b\n@@ -10,2 +11,2 @@\n x\n-y\n+Y\n")
  local p = git.patch.build(sec, { { hunk = hunks[1] }, { hunk = hunks[2] } })
  eq(p:match("@@ %-10,2 %+11,2 @@") ~= nil, true)
  -- the first hunk unselected: the second keeps its old start
  p = git.patch.build(sec, { { hunk = hunks[1], first = 1, last = 1 }, { hunk = hunks[2] } })
  eq(p:match("@@ %-10,2 %+10,2 @@") ~= nil, true)
end

local BASE = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15" }

T["stage, unstage and discard a whole hunk"] = function()
  H.write(root, "f.txt", BASE)
  H.commit_all(root, "base")
  local changed = vim.deepcopy(BASE)
  changed[2] = "two"
  changed[14] = "fourteen"
  H.write(root, "f.txt", changed)
  local sec, hunks = section("worktree", "f.txt")
  eq(#hunks, 2)
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[2] } }, "stage")), true)
  local expect = vim.deepcopy(BASE)
  expect[14] = "fourteen"
  eq(index("f.txt"), expect)
  -- unstage it again from the index diff
  sec, hunks = section("index", "f.txt")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1] } }, "unstage")), true)
  eq(index("f.txt"), BASE)
  -- discard the first hunk in the working tree
  sec, hunks = section("worktree", "f.txt")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1] } }, "discard")), true)
  expect = vim.deepcopy(BASE)
  expect[14] = "fourteen"
  eq(worktree("f.txt"), expect)
end

T["stage, unstage and discard single lines"] = function()
  H.write(root, "f.txt", { "a", "b", "c", "d" })
  H.commit_all(root, "base")
  H.write(root, "f.txt", { "a", "B", "c", "new", "d" })
  local sec, hunks = section("worktree", "f.txt")
  local h = hunks[1]
  -- stage only the added "new" line
  local i = find(h, "add", "new")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = h, first = i, last = i } }, "stage")), true)
  eq(index("f.txt"), { "a", "b", "c", "new", "d" })
  -- then the deletion of "b" alone (its replacement stays unstaged)
  sec, hunks = section("worktree", "f.txt")
  i = find(hunks[1], "delete", "b")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1], first = i, last = i } }, "stage")), true)
  eq(index("f.txt"), { "a", "c", "new", "d" })
  -- unstage the "new" line only
  sec, hunks = section("index", "f.txt")
  i = find(hunks[1], "add", "new")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1], first = i, last = i } }, "unstage")), true)
  eq(index("f.txt"), { "a", "c", "d" })
  -- discard the unstaged "+B" in the working tree, keep "new"
  sec, hunks = section("worktree", "f.txt")
  i = find(hunks[1], "add", "B")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1], first = i, last = i } }, "discard")), true)
  eq(worktree("f.txt"), { "a", "c", "new", "d" })
end

T["lines of new and deleted files"] = function()
  H.write(root, "gone.txt", { "x", "y", "z" })
  H.commit_all(root, "base")
  -- a new file, intent-to-add: stage two of its three lines
  H.write(root, "new.txt", { "1", "2", "3" })
  H.await(git.stage.intent(root, { "new.txt" }))
  local sec, hunks = section("worktree", "new.txt")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1], first = 1, last = 2 } }, "stage")), true)
  eq(index("new.txt"), { "1", "2" })
  -- unstage one of them
  sec, hunks = section("index", "new.txt")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1], first = 1, last = 1 } }, "unstage")), true)
  eq(index("new.txt"), { "2" })
  -- delete a file, stage the deletion of one line
  vim.fn.delete(root .. "/gone.txt")
  sec, hunks = section("worktree", "gone.txt")
  eq(sec.status, "D")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1], first = 2, last = 2 } }, "stage")), true)
  eq(index("gone.txt"), { "x", "z" })
end

T["a stale patch fails with conflict; nothing selected resolves false; bad args"] = function()
  H.write(root, "f.txt", { "a", "b" })
  H.commit_all(root, "base")
  H.write(root, "f.txt", { "a", "B" })
  local sec, hunks = section("worktree", "f.txt")
  H.write(root, "f.txt", { "q", "r" })
  H.git(root, { "add", "f.txt" })
  local _, err = H.await(git.stage.hunks(root, sec, { { hunk = hunks[1] } }, "stage"))
  eq(err.kind, "conflict")
  eq(H.await(git.stage.hunks(root, sec, { { hunk = hunks[1], first = 1, last = 1 } }, "stage")), false)
  _, err = H.await(git.stage.hunks(root, sec, {}, "nope"))
  eq(err.kind, "validation")
  _, err = H.await(git.stage.hunks(root, { binary = true }, {}, "stage"))
  eq(err.kind, "validation")
end

T["paths: add, reset, discard, clean"] = function()
  H.write(root, "t.txt", { "a" })
  H.commit_all(root, "base")
  H.write(root, "t.txt", { "b" })
  H.write(root, "u.txt", { "u" })
  H.write(root, "dir/v.txt", { "v" })
  eq(H.await(git.stage.add(root, { "t.txt", "u.txt" })), true)
  eq(vim.trim((H.git(root, { "diff", "--cached", "--name-only" }))), "t.txt\nu.txt")
  eq(H.await(git.stage.reset(root, { "u.txt" })), true)
  eq(vim.trim((H.git(root, { "diff", "--cached", "--name-only" }))), "t.txt")
  eq(H.await(git.stage.reset(root)), true)
  eq(H.await(git.stage.discard(root, { "t.txt" })), true)
  eq(worktree("t.txt"), { "a" })
  eq(H.await(git.stage.clean(root, { "u.txt", "dir" })), true)
  eq(vim.uv.fs_stat(root .. "/u.txt"), nil)
  eq(vim.uv.fs_stat(root .. "/dir"), nil)
  H.write(root, "w.txt", { "w" })
  eq(H.await(git.stage.add(root)), true)
  eq(vim.trim((H.git(root, { "diff", "--cached", "--name-only" }))), "w.txt")
  local _, err = H.await(git.stage.discard(root, {}))
  eq(err.kind, "validation")
  _, err = H.await(git.stage.discard(root, nil))
  eq(err.kind, "validation")
end

T["reset before the first commit"] = function()
  H.write(root, "x.txt", { "x" })
  H.git(root, { "add", "x.txt" })
  eq(H.await(git.stage.reset(root, { "x.txt" })), true)
  eq(vim.trim((H.git(root, { "status", "--porcelain" }))), "?? x.txt")
end

return T
