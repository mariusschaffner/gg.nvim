-- gg.diff: the shared unified-diff parser (one file) and splitter (git diff).
local diff = require("gg.diff")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function lines(t)
  return table.concat(t, "\n") .. "\n"
end

T["parse: line numbers per side, no newline marker"] = function()
  local hunks = diff.parse(lines({
    "@@ -1,2 +1,2 @@ fn",
    " a",
    "-b",
    "+c",
    "\\ No newline at end of file",
  }))
  eq(#hunks, 1)
  eq(hunks[1].section, "fn")
  eq(hunks[1].lines, {
    { kind = "context", old_line = 1, new_line = 1, text = "a" },
    { kind = "delete", old_line = 2, text = "b" },
    { kind = "add", new_line = 2, text = "c", no_newline = true },
  })
end

T["count_lines skips the file headers"] = function()
  eq({ diff.count_lines(lines({ "--- a/x", "+++ b/x", "@@ -1 +1,2 @@", "-a", "+b", "+c" })) }, { 2, 1 })
end

T["unquote: C-style escapes and octal bytes"] = function()
  eq(diff.unquote('"a\\tb"'), "a\tb")
  eq(diff.unquote('"sp\\303\\244ce \\"q\\""'), 'späce "q"')
  eq(diff.unquote("plain path"), "plain path")
end

T["split: modified, added, deleted, renamed, binary, mode change"] = function()
  local text = lines({
    "diff --git a/lua/x.lua b/lua/x.lua",
    "index 1111111..2222222 100644",
    "--- a/lua/x.lua",
    "+++ b/lua/x.lua",
    "@@ -1,2 +1,2 @@",
    " keep",
    "-old",
    "+new",
    "diff --git a/new file.txt b/new file.txt",
    "new file mode 100644",
    "index 0000000..3333333",
    "--- /dev/null",
    "+++ b/new file.txt",
    "@@ -0,0 +1 @@",
    "+hello",
    "diff --git a/gone.txt b/gone.txt",
    "deleted file mode 100644",
    "index 4444444..0000000",
    "--- a/gone.txt",
    "+++ /dev/null",
    "@@ -1 +0,0 @@",
    "-bye",
    "diff --git a/old.md b/docs/new.md",
    "similarity index 90%",
    "rename from old.md",
    "rename to docs/new.md",
    "index 5555555..6666666 100644",
    "--- a/old.md",
    "+++ b/docs/new.md",
    "@@ -3 +3 @@",
    "-x",
    "+y",
    "diff --git a/img.png b/img.png",
    "index 7777777..8888888 100644",
    "Binary files a/img.png and b/img.png differ",
    "diff --git a/run.sh b/run.sh",
    "old mode 100644",
    "new mode 100755",
  })
  local s = diff.split(text)
  eq(#s, 6)
  eq({ s[1].status, s[1].old_path, s[1].new_path, s[1].additions, s[1].deletions }, { "M", "lua/x.lua", "lua/x.lua", 1, 1 })
  eq(s[1].diff, lines({ "@@ -1,2 +1,2 @@", " keep", "-old", "+new" }))
  eq(#diff.parse(s[1].diff)[1].lines, 3)
  eq({ s[2].status, s[2].new_path, s[2].new_mode, s[2].additions }, { "A", "new file.txt", "100644", 1 })
  eq({ s[3].status, s[3].old_path, s[3].deletions }, { "D", "gone.txt", 1 })
  eq({ s[4].status, s[4].old_path, s[4].new_path, s[4].similarity }, { "R", "old.md", "docs/new.md", 90 })
  eq({ s[5].binary, s[5].diff }, { true, "" })
  eq({ s[6].status, s[6].old_mode, s[6].new_mode, s[6].diff }, { "M", "100644", "100755", "" })
end

T["split: quoted paths"] = function()
  local s = diff.split(lines({
    'diff --git "a/tab\\there" "b/tab\\there"',
    "new file mode 100644",
    "--- /dev/null",
    '+++ "b/tab\\there"',
    "@@ -0,0 +1 @@",
    "+x",
  }))
  eq(s[1].new_path, "tab\there")
end

T["split: empty input"] = function()
  eq(diff.split(""), {})
  eq(diff.split(nil), {})
end

return T
