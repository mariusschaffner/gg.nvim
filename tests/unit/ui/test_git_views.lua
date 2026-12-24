-- The git screens against real temporary repositories: status (stage,
-- unstage, discard, inline hunks, commit, stash), the diff viewer source,
-- log, branches, blame and `:GG`.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local confirm = require("gg.ui.components.confirm")
local stack = require("gg.ui.runtime.stack")
local eq = MiniTest.expect.equality

local root, s
local saved = {}
local notices

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify, input = vim.ui.input }
      vim.o.columns, vim.o.lines = 140, 40
      notices = {}
      vim.notify = function(msg, level)
        table.insert(notices, { msg = msg, level = level })
      end
      root = H.git_repo()
      H.write(root, "a.txt", { "one", "two", "three" })
      H.write(root, "keep.txt", { "k" })
      H.commit_all(root, "first commit")
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      vim.notify, vim.ui.input = saved.notify, saved.input
      H.rmrf(root)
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

local function porcelain()
  return vim.trim((H.git(root, { "status", "--porcelain" })))
end

local function answer(text)
  vim.ui.input = function(_, cb)
    cb(text)
  end
end

local function last_notice()
  return notices[#notices] and notices[#notices].msg or ""
end

-- a screen on a new stack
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

local function content(view)
  return lines(view.h:buf("main"))
end

local function row_of(view, pat)
  for i, l in ipairs(content(view)) do
    if l:find(pat, 1, true) then
      return i
    end
  end
  return nil
end

local function has(view, pat)
  return row_of(view, pat) ~= nil
end

local function ends(view, suffix)
  for _, l in ipairs(content(view)) do
    if vim.endswith(l, suffix) then
      return true
    end
  end
  return false
end

local function status()
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return v.data.status ~= nil
  end)
  return v
end

local function on(view, pat)
  local at = row_of(view, pat)
  assert(at, "no row " .. pat .. " in\n" .. table.concat(content(view), "\n"))
  view.h:set_cursor(at)
  return at
end

-- the status after the next reload that satisfies `cond`
local function reloaded(view, cond)
  H.wait_for(function()
    return not view.h.scope:busy("load") and cond()
  end, 4000)
end

-- what key `key` of the menu `prefix` does here; nil: nothing, it is dimmed
local function in_menu(prefix, key)
  keys(prefix)
  local open = require("gg.ui.components.menu").current()
  keys("<Esc>")
  for _, e in ipairs(open.sections[1].entries) do
    if e.key == key then
      return e.enabled and e.desc or nil
    end
  end
end

T["status: header, sections and the first file under the cursor"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.write(root, "new.txt", "n\n")
  H.write(root, "b.txt", "b\n")
  H.git(root, { "add", "b.txt" })
  local v = status()
  local header = lines(v.h.header_float.buf)
  eq(header[1]:find("^ Head      main  %x+ first commit +just now$") ~= nil, true)
  eq(header[2], " Upstream  none")
  local c = content(v)
  eq(c[1], "")
  eq(c[2], " ▾ Untracked 1")
  eq(c[3], "  ▸ ?   new.txt")
  eq(has(v, " ▾ Unstaged 1"), true)
  eq(has(v, " M   a.txt"), true)
  eq(has(v, " ▾ Staged 1"), true)
  eq(has(v, " A   b.txt"), true)
  eq(has(v, " ▾ Recent commits 1"), true)
  -- the cursor starts on the first file
  local info = v.h:current()
  eq(info.item.key, "untracked:new.txt")
  local footer = vim.api.nvim_win_get_config(v.h.content_float.win).footer
  local ft = table.concat(vim.tbl_map(function(x)
    return x[1]
  end, footer))
  eq(ft:find("[s] Stage", 1, true) ~= nil, true)
  eq(ft:find("[P] Push", 1, true) ~= nil, true)
end

T["status: the recent commits fill the window"] = function()
  for i = 1, 60 do
    H.git(root, { "commit", "-q", "--allow-empty", "-m", "c" .. i })
  end
  local v = status()
  local height = vim.api.nvim_win_get_height(v.h.content_float.win)
  H.wait_for(function()
    return has(v, "c60")
  end)
  local c = content(v)
  -- the blank first line, the clean-tree note and a blank, the title, the commits
  eq(#c, height)
  eq(has(v, " ▾ Recent commits " .. (height - 4)), true)
  eq(height - 4 > 10, true)
end

T["status: clean tree"] = function()
  local v = status()
  eq(has(v, " Nothing to commit, working tree clean"), true)
end

T["status: s stages, u unstages, the cursor keeps its line"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.write(root, "keep.txt", { "K" })
  local v = status()
  on(v, " M   a.txt")
  keys("s")
  reloaded(v, function()
    return porcelain():find("M  a.txt", 1, true) ~= nil and has(v, " ▾ Staged 1")
  end)
  eq(porcelain(), "M  a.txt\n M keep.txt")
  -- the cursor is on the next unstaged file now (same line)
  eq(v.h:current().item.key, "unstaged:keep.txt")
  on(v, " M   a.txt")
  eq(v.h:current().item.section, "staged")
  keys("u")
  reloaded(v, function()
    return porcelain() == "M a.txt\n M keep.txt" and has(v, " ▾ Unstaged 2")
  end)
  -- a section header stages every file in it
  on(v, " ▾ Unstaged 2")
  keys("s")
  reloaded(v, function()
    return porcelain() == "M  a.txt\nM  keep.txt" and has(v, " ▾ Staged 2")
  end)
  keys("U")
  reloaded(v, function()
    return porcelain() == "M a.txt\n M keep.txt" and has(v, " ▾ Unstaged 2")
  end)
  keys("S")
  reloaded(v, function()
    return porcelain() == "M  a.txt\nM  keep.txt" and has(v, " ▾ Staged 2")
  end)
end

T["status: keys that do not apply say why"] = function()
  H.write(root, "b.txt", "b\n")
  H.git(root, { "add", "b.txt" })
  local v = status()
  on(v, " A   b.txt")
  keys("x")
  eq(last_notice(), "gg.ui: Unstage it first ([u])")
  keys("s")
  eq(last_notice(), "gg.ui: Already staged")
  on(v, " ▾ Recent commits")
  keys("u")
  eq(last_notice(), "gg.ui: Nothing to unstage here")
end

T["status: x discards after asking, deletes untracked files"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.write(root, "new.txt", "n\n")
  local v = status()
  on(v, " M   a.txt")
  answer("n")
  keys("x")
  H.flush(50)
  eq(porcelain(), "M a.txt\n?? new.txt")
  answer("y")
  keys("x")
  reloaded(v, function()
    return porcelain() == "?? new.txt"
  end)
  eq(H.read(root .. "/a.txt"), "one\ntwo\nthree\n")
  on(v, " ?   new.txt")
  keys("x")
  reloaded(v, function()
    return porcelain() == ""
  end)
  eq(vim.uv.fs_stat(root .. "/new.txt"), nil)
end

T["status: inline diff, stage one hunk and selected lines"] = function()
  local many = {}
  for i = 1, 30 do
    table.insert(many, "l" .. i)
  end
  H.write(root, "a.txt", many)
  H.commit_all(root, "thirty lines")
  local changed = vim.deepcopy(many)
  changed[2] = "L2"
  changed[25] = "L25"
  changed[26] = "L26"
  H.write(root, "a.txt", changed)
  local v = status()
  on(v, " M   a.txt")
  keys("=")
  H.wait_for(function()
    return has(v, "    @@ -1,5 +1,5 @@")
  end)
  eq(has(v, "- l2"), true)
  eq(has(v, "+ L2"), true)
  -- the first hunk only
  on(v, "+ L2")
  keys("s")
  reloaded(v, function()
    return (H.git(root, { "diff", "--cached" })):find("+L2", 1, true) ~= nil and has(v, " ▾ Staged 1")
  end)
  local cached = H.git(root, { "diff", "--cached" })
  eq(cached:find("L25", 1, true), nil)
  -- the inline diff stays open and follows the file
  H.wait_for(function()
    return has(v, "- l25") and not ends(v, "- l2")
  end)
  -- one line of the second hunk, in visual mode
  local first = row_of(v, "- l25")
  local last = row_of(v, "+ L25")
  v.h:set_cursor(first)
  keys("V" .. (last - first) .. "js")
  reloaded(v, function()
    return (H.git(root, { "diff", "--cached" })):find("+L25", 1, true) ~= nil
  end)
  local wt = H.git(root, { "diff" })
  eq(wt:find("+L26", 1, true) ~= nil, true)
  eq(wt:find("+L25", 1, true), nil)
  -- = hides it again
  on(v, " M   a.txt")
  keys("=")
  eq(has(v, "    @@"), false)
end

-- the footer's text
local function footer(view)
  return table.concat(vim.tbl_map(function(x)
    return x[1]
  end, vim.api.nvim_win_get_config(view.h.content_float.win).footer))
end

-- keys, then CursorMoved as the main loop sends it (keys typed with
-- feedkeys "x" do not reach it)
local function move(k)
  keys(k)
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_get_current_buf() })
end

-- move the cursor to the row with `pat`
local function go(view, pat)
  local at = row_of(view, pat)
  assert(at, "no row " .. pat .. " in\n" .. table.concat(content(view), "\n"))
  move(at .. "G")
  return at
end

T["status: <Tab> shows a file's diff and folds a section"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  local v = status()
  go(v, " M   a.txt")
  keys("<Tab>")
  H.wait_for(function()
    return has(v, "    @@ -1,3 +1,3 @@")
  end)
  eq(has(v, "▾ M   a.txt"), true)
  eq(has(v, "+ TWO"), true)
  -- on a line of the diff, <Tab> hides it and the cursor goes back to the file
  go(v, "+ TWO")
  keys("<Tab>")
  eq(has(v, "    @@"), false)
  eq(v.h:current().kind, "item")
  -- on a section's title it folds the section
  go(v, " ▾ Unstaged 1")
  keys("<Tab>")
  eq(has(v, " ▸ Unstaged 1"), true)
  eq(has(v, " M   a.txt"), false)
  keys("<Tab>")
  eq(has(v, " M   a.txt"), true)
  -- = still works
  go(v, " M   a.txt")
  keys("=")
  H.wait_for(function()
    return has(v, "    @@ -1,3 +1,3 @@")
  end)
  -- not on a commit
  go(v, " ▾ Recent commits")
  keys("j<Tab>")
  eq(last_notice(), "gg.ui: Open it with [i]")
end

T["status: the hints follow the row under the cursor"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.write(root, "b.txt", "b\n")
  H.git(root, { "add", "b.txt" })
  local v = status()
  go(v, " M   a.txt")
  local f = footer(v)
  eq(f:find("[s] Stage", 1, true) ~= nil, true)
  eq(f:find("[x] Discard", 1, true) ~= nil, true)
  eq(f:find("[<Tab>] Diff", 1, true) ~= nil, true)
  eq(f:find("[o] Edit", 1, true) ~= nil, true)
  eq(f:find("[u] Unstage", 1, true), nil)
  -- commit only with something staged
  eq(f:find("[c] Commit", 1, true) ~= nil, true)
  go(v, " A   b.txt")
  f = footer(v)
  eq(f:find("[u] Unstage", 1, true) ~= nil, true)
  eq(f:find("[s] Stage", 1, true), nil)
  -- a line of an inline diff: hunks and lines
  go(v, " M   a.txt")
  keys("<Tab>")
  H.wait_for(function()
    return has(v, "+ TWO")
  end)
  go(v, "+ TWO")
  f = footer(v)
  eq(f:find("[s] Stage hunk", 1, true) ~= nil, true)
  eq(f:find("[x] Discard hunk", 1, true) ~= nil, true)
  eq(f:find("[<Tab>] Hide diff", 1, true) ~= nil, true)
  -- the recent commits: nothing about staging
  go(v, " ▾ Recent commits")
  f = footer(v)
  eq(f:find("[l] Log", 1, true) ~= nil, true)
  eq(f:find("Fold", 1, true) ~= nil, true)
  eq(f:find("Stage", 1, true), nil)
  move("j")
  f = footer(v)
  eq(f:find("[i] Diff", 1, true) ~= nil, true)
  eq(f:find("[l] Log", 1, true) ~= nil, true)
  eq(f:find("Stage", 1, true), nil)
  eq(f:find("Discard", 1, true), nil)
  -- rebasing is the log's
  eq(f:find("Rebase", 1, true), nil)
  eq(f:find("Fix up", 1, true), nil)
  -- fetch always; push for a branch never pushed; nothing to pull
  eq(f:find("[f] Fetch", 1, true) ~= nil, true)
  eq(f:find("[P] Push", 1, true) ~= nil, true)
  eq(f:find("[p] Pull", 1, true), nil)
  -- the screen's own hints too
  eq(v:hints("item:stashes")[2], { key = "Z", desc = "Stash…" })
  eq(v:hints("item:conflicts")[1], { key = "i", desc = "Resolve" })
  eq(v:hints("item:conflicts")[2], { key = "o", desc = "Edit" })
  eq(f:find("[?] Help", 1, true) ~= nil, true)
end

-- the commit popup's floats: title, body, side (nil while it is not open)
local function commit_popup()
  local top = s.screens[#s.screens]
  local m = top and top.group and top.group.members
  return m and m.side and m or nil
end

local function popup_text(name)
  return table.concat(lines(commit_popup()[name].buf), "\n")
end

local function label(win, key)
  local chunks = vim.api.nvim_win_get_config(win)[key]
  return type(chunks) == "table" and table.concat(vim.tbl_map(function(c)
    return c[1]
  end, chunks)) or ""
end

T["status: c commits in the popup above the staged changes, C amends"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  local v = status()
  keys("cc")
  eq(last_notice(), "gg.ui: Nothing staged · [s] stages the file under the cursor")
  on(v, " M   a.txt")
  keys("s")
  reloaded(v, function()
    return has(v, " ▾ Staged 1")
  end)
  keys("cc")
  H.wait_for(function()
    return commit_popup() ~= nil
  end)
  local p = commit_popup()
  -- the message and the changes, no body
  eq(p.body, nil)
  eq(vim.api.nvim_get_current_win(), p.title.win)
  local title = label(p.title.win, "title")
  eq(title:find("● Commit ⎇ main", 1, true) ~= nil, true)
  eq(title:find("0/50", 1, true) ~= nil, true)
  -- the changes below the message, as wide
  local tc, sc = vim.api.nvim_win_get_config(p.title.win), vim.api.nvim_win_get_config(p.side.win)
  eq(sc.row > tc.row, true)
  eq({ sc.col, sc.width }, { tc.col, tc.width })
  H.wait_for(function()
    return popup_text("side"):find("+ TWO", 1, true) ~= nil
  end)
  eq(popup_text("side"):find("Staged · 1 file", 1, true) ~= nil, true)
  eq(label(p.side.win, "title"):find("1 file  +1 −1", 1, true) ~= nil, true)
  -- the hints and the submit state are on the changes' bottom border
  eq(label(p.side.win, "footer"):find("[<C-s>] Commit", 1, true) ~= nil, true)
  eq(label(p.side.win, "footer"):find("Message ⇄ changes", 1, true) ~= nil, true)
  vim.cmd("stopinsert")
  -- <Tab> goes to the changes and back
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), p.side.win)
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), p.title.win)
  -- no message: refused, nothing committed
  keys("<C-s>")
  eq(last_notice(), "gg.ui: Write the commit message")
  vim.api.nvim_buf_set_lines(p.title.buf, 0, -1, false, { "feat: second" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = p.title.buf })
  eq(label(p.title.win, "title"):find("12/50", 1, true) ~= nil, true)
  keys("<C-s>")
  H.wait_for(function()
    return (H.git(root, { "log", "-1", "--format=%s" })):find("feat: second", 1, true) ~= nil
  end, 4000)
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B" }))), "feat: second")
  H.wait_for(function()
    return commit_popup() == nil
  end)
  eq(last_notice():find("^gg.ui: Committed %x+ feat: second") ~= nil, true)
  reloaded(v, function()
    return has(v, "feat: second") and not has(v, "Staged")
  end)
  -- amend: the subject to change, the body kept, the commit's changes below
  H.git(root, { "commit", "-q", "--amend", "-m", "feat: second\n\nthe body\nmore" })
  v:load()
  reloaded(v, function()
    return true
  end)
  keys("ca")
  H.wait_for(function()
    return commit_popup() ~= nil and lines(commit_popup().title.buf)[1] == "feat: second"
  end)
  p = commit_popup()
  eq(label(p.title.win, "title"):find("● Amend ", 1, true) ~= nil, true)
  H.wait_for(function()
    return popup_text("side"):find("Already in", 1, true) ~= nil and popup_text("side"):find("+ TWO", 1, true) ~= nil
  end)
  eq(popup_text("side"):find("The message's body (2 lines) stays as it is", 1, true) ~= nil, true)
  eq(popup_text("side"):find("Nothing staged", 1, true) ~= nil, true)
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(p.title.buf, 0, -1, false, { "feat: reworded" })
  keys("<C-s>")
  H.wait_for(function()
    return (H.git(root, { "log", "-1", "--format=%s" })):find("feat: reworded", 1, true) ~= nil
  end, 4000)
  eq(vim.trim((H.git(root, { "rev-list", "--count", "HEAD" }))), "2")
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B" }))), "feat: reworded\n\nthe body\nmore")
end

T["status: with git.commit_body the commit popup has a box for the body"] = function()
  config.setup({ git = { commit_body = true } })
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.git(root, { "add", "a.txt" })
  local v = status()
  keys("cc")
  H.wait_for(function()
    return commit_popup() ~= nil
  end)
  local p = commit_popup()
  vim.cmd("stopinsert")
  eq(vim.api.nvim_get_current_win(), p.title.win)
  -- the hints and the submit state are on the body's border
  eq(label(p.body.win, "footer"):find("[<C-s>] Commit", 1, true) ~= nil, true)
  -- <Tab>: message, body, changes
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), p.body.win)
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), p.side.win)
  vim.api.nvim_buf_set_lines(p.title.buf, 0, -1, false, { "feat: second" })
  vim.api.nvim_buf_set_lines(p.body.buf, 0, -1, false, { "why", "", "more", "" })
  keys("<C-s>")
  H.wait_for(function()
    return commit_popup() == nil
  end, 4000)
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B" }))), "feat: second\n\nwhy\n\nmore")
  reloaded(v, function()
    return has(v, "feat: second") and not has(v, "Staged")
  end)
  -- amend: the body to change, the cursor in the subject; emptied, it goes
  keys("ca")
  H.wait_for(function()
    return commit_popup() ~= nil and lines(commit_popup().title.buf)[1] == "feat: second"
  end)
  p = commit_popup()
  vim.cmd("stopinsert")
  eq(vim.api.nvim_get_current_win(), p.title.win)
  eq(lines(p.body.buf), { "why", "", "more" })
  eq(popup_text("side"):find("stays as it is", 1, true), nil)
  vim.api.nvim_buf_set_lines(p.body.buf, 0, -1, false, {})
  keys("<C-s>")
  H.wait_for(function()
    return commit_popup() == nil
  end, 4000)
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B" }))), "feat: second")
end

T["status: <Esc><Esc> leaves the commit popup, asking when something was written"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.git(root, { "add", "a.txt" })
  local v = status()
  keys("cc")
  H.wait_for(function()
    return commit_popup() ~= nil
  end)
  vim.cmd("stopinsert")
  keys("<Esc><Esc>")
  H.wait_for(function()
    return commit_popup() == nil
  end)
  keys("cc")
  H.wait_for(function()
    return commit_popup() ~= nil
  end)
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(commit_popup().title.buf, 0, -1, false, { "wip" })
  answer("n")
  local asked

  local ask = confirm.ask
  confirm.ask = function(q)
    asked = q
  end
  keys("<Esc><Esc>")
  confirm.ask = ask
  eq(asked, "Discard changes?")
  eq(commit_popup() ~= nil, true)
  eq(v.data.status ~= nil, true)
end

T["status: stash, apply, pop and drop"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  local v = status()
  answer("my wip")
  keys("Zz")
  reloaded(v, function()
    return has(v, " ▾ Stashes 1")
  end)
  eq(porcelain(), "")
  eq(has(v, "On main: my wip"), true)
  on(v, "On main: my wip")
  keys("Za")
  -- the notice comes once `git stash apply` has exited: only then may the
  -- test write to the repository itself
  reloaded(v, function()
    return last_notice() == "gg.ui: Applied stash@{0}" and porcelain() == "M a.txt"
  end)
  eq(has(v, " ▾ Stashes 1"), true)
  H.git(root, { "checkout", "--", "a.txt" })
  v:load()
  reloaded(v, function()
    return not has(v, "Unstaged")
  end)
  on(v, "On main: my wip")
  keys("Zp")
  reloaded(v, function()
    return porcelain() == "M a.txt" and not has(v, "Stashes")
  end)
  answer("")
  keys("Zz")
  reloaded(v, function()
    return has(v, " ▾ Stashes 1")
  end)
  on(v, "stash@{0}")
  answer("y")
  keys("x")
  reloaded(v, function()
    return not has(v, "Stashes")
  end)
  eq(vim.trim((H.git(root, { "stash", "list" }))), "")
end

T["status: stash a file, a section, a selection; branch from and rename a stash"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.write(root, "keep.txt", { "K" })
  H.write(root, "b.txt", { "staged" })
  H.git(root, { "add", "b.txt" })
  local v = status()
  -- the unstaged section: the staged file stays
  on(v, "Unstaged")
  answer("unstaged only")
  keys("Zz")
  reloaded(v, function()
    return has(v, "On main: unstaged only")
  end)
  eq(porcelain(), "A  b.txt")
  H.git(root, { "stash", "pop" })
  -- a selection of two unstaged files: only those
  H.write(root, "new.txt", { "untracked" })
  v:load()
  reloaded(v, function()
    return has(v, " M   keep.txt") and has(v, "new.txt")
  end)
  local a, b = row_of(v, " M   a.txt"), row_of(v, " M   keep.txt")
  v.h:set_cursor(a)
  answer("")
  keys("V" .. (b - a) .. "jZz")
  reloaded(v, function()
    return has(v, " ▾ Stashes 1")
  end)
  eq(last_notice(), "gg.ui: Stashed 2 files")
  eq(vim.split(porcelain(), "\n"), { "A  b.txt", "?? new.txt" })
  -- rename, then a branch from it
  on(v, "stash@{0}")
  answer("renamed")
  keys("Zr")
  reloaded(v, function()
    return has(v, "renamed")
  end)
  eq(vim.trim((H.git(root, { "stash", "list", "--format=%gs" }))), "renamed")
  H.git(root, { "stash", "push", "--include-untracked", "-m", "clear" })
  H.git(root, { "stash", "drop", "stash@{0}" })
  v:load()
  reloaded(v, function()
    return not has(v, "Staged") and has(v, "renamed")
  end)
  on(v, "renamed")
  answer("from-stash")
  keys("Zb")
  reloaded(v, function()
    return vim.trim((H.git(root, { "branch", "--show-current" }))) == "from-stash" and not has(v, "Stashes")
  end)
  -- `stash branch` restores the index the stash recorded too
  eq(porcelain(), "M a.txt\nA  b.txt\n M keep.txt")
end

T["status: refreshes after a write while on top"] = function()
  local v = status()
  eq(has(v, "Nothing to commit"), true)
  H.write(root, "a.txt", { "changed" })
  vim.api.nvim_exec_autocmds("BufWritePost", { pattern = "*" })
  H.wait_for(function()
    return has(v, " M   a.txt")
  end, 3000)
end

T["status: <CR> opens the diff viewer; s there stages a hunk"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.write(root, "new.txt", { "n1", "n2" })
  local v = status()
  on(v, " M   a.txt")
  keys("<CR>")
  local top = s:top()
  H.wait_for(function()
    return top ~= v.screen
  end)
  local dvbuf = vim.api.nvim_get_current_buf()
  H.wait_for(function()
    return table.concat(lines(dvbuf), "\n"):find("TWO", 1, true) ~= nil
  end)
  local text = lines(dvbuf)
  local at
  for i, l in ipairs(text) do
    if l:find("+ TWO", 1, true) then
      at = i
    end
  end
  assert(at, table.concat(text, "\n"))
  vim.api.nvim_win_set_cursor(0, { at, 0 })
  keys("s")
  H.wait_for(function()
    return porcelain():find("M  a.txt", 1, true) ~= nil
  end)
  -- back: the status refreshed
  keys("q")
  reloaded(v, function()
    return has(v, " ▾ Staged 1")
  end)
  -- the untracked file is shown whole in the worktree diff
  on(v, " ?   new.txt")
  keys("<CR>")
  H.wait_for(function()
    return table.concat(lines(vim.api.nvim_get_current_buf()), "\n"):find("+ n2", 1, true) ~= nil
  end)
end

-- main against origin/main: one commit not pulled ("remote work"), one not
-- pushed ("local work"); returns the bare remote
local function diverged()
  local bare = H.git_repo({ bare = true })
  H.git(root, { "remote", "add", "origin", bare })
  H.git(root, { "push", "-q", "-u", "origin", "main" })
  H.commit_all(root, "remote work")
  H.git(root, { "push", "-q", "origin", "main" })
  H.git(root, { "reset", "-q", "--hard", "HEAD~1" })
  H.commit_all(root, "local work")
  return bare
end

-- the row with `pat`, from its first non-blank cell
local function row_text(view, pat)
  local at = row_of(view, pat)
  assert(at, "no row " .. pat .. " in\n" .. table.concat(content(view), "\n"))
  return content(view)[at]
end

T["status: push only with commits not pushed; l on a file is its history"] = function()
  -- every commit is on a remote branch: nothing to push, upstream or not
  H.git(root, { "update-ref", "refs/remotes/origin/main", "HEAD" })
  local v = status()
  H.write(root, "a.txt", { "changed" })
  v:load()
  reloaded(v, function()
    return has(v, " M   a.txt")
  end)
  eq(footer(v):find("[P] Push", 1, true), nil)
  H.commit_all(root, "not pushed")
  v:load()
  reloaded(v, function()
    return has(v, "not pushed") and not has(v, "Unstaged")
  end)
  go(v, "not pushed")
  eq(footer(v):find("[P] Push", 1, true) ~= nil, true)
  -- l on a file: its history; on an untracked one: none
  H.write(root, "keep.txt", { "K" })
  H.write(root, "new.txt", { "n" })
  v:load()
  reloaded(v, function()
    return has(v, " M   keep.txt") and has(v, "new.txt")
  end)
  go(v, " M   keep.txt")
  go(v, "new.txt")
  keys("l")
  eq(last_notice(), "gg.ui: The file is not tracked yet: it has no history")
  go(v, " M   keep.txt")
  keys("l")
  local log = s.screens[#s.screens]
  H.wait_for(function()
    local buf = log.group and log.group.members.content and log.group.members.content.buf
    return buf and table.concat(lines(buf), "\n"):find("first commit", 1, true) ~= nil
  end)
  local text = table.concat(lines(log.group.members.content.buf), "\n")
  eq(text:find("not pushed", 1, true), nil)
  eq(table.concat(lines(log.group.members.header.buf), "\n"):find("keep.txt  its history", 1, true) ~= nil, true)
end

T["status: commits not pulled come down into HEAD, commits not pushed branch away"] = function()
  local bare = diverged()
  local v = status()
  H.wait_for(function()
    return has(v, "remote work")
  end)
  eq(has(v, " ▾ Recent commits 3"), true)
  eq(row_text(v, "remote work"):match("^%s*(%S+)"), "◌──")
  eq(vim.startswith(vim.trim(row_text(v, "local work")), "●┄┴── main ↑1 "), true)
  eq(vim.startswith(vim.trim(row_text(v, "first commit")), "●─╯ "), true)
  -- the rows are in that order, the cursor starts on HEAD
  local r, l, f = row_of(v, "remote work"), row_of(v, "local work"), row_of(v, "first commit")
  eq(r < l and l < f, true)
  eq(v.h:current().item.commit.subject, "local work")
  eq(v.h:current().item.incoming, nil)
  -- diverged: pull and push
  eq(footer(v):find("[p] Pull", 1, true) ~= nil, true)
  eq(footer(v):find("[P] Push", 1, true) ~= nil, true)
  -- up to date: neither
  H.git(root, { "reset", "-q", "--hard", "origin/main" })
  keys("R")
  reloaded(v, function()
    return not has(v, "local work")
  end)
  eq(footer(v):find("[P] Push", 1, true), nil)
  eq(footer(v):find("[p] Pull", 1, true), nil)
  eq(footer(v):find("[f] Fetch", 1, true) ~= nil, true)
  H.rmrf(bare)
end

T["log: the branch against its upstream; every branch only marks them"] = function()
  local bare = diverged()
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready" and v.data.upstream ~= nil and has(v, "remote work")
  end)
  local c = content(v)
  eq(vim.startswith(c[2], "     ◌── origin/main "), true)
  eq(c[2]:find("remote work", 1, true) ~= nil, true)
  eq(vim.startswith(c[3], "   ●┄┴── main ↑1 "), true)
  eq(vim.startswith(c[4], " ●─╯   "), true)
  eq(c[4]:find("first commit", 1, true) ~= nil, true)
  eq(v:commit().subject, "local work")
  -- every branch: git's own layout, the remote's commit still marked
  keys("va")
  H.wait_for(function()
    return v.data.all and v.data.status == "ready" and v.data.upstream ~= nil
  end)
  local r = row_text(v, "remote work")
  eq(r:find("◌", 1, true) ~= nil, true)
  eq(r:find("┄", 1, true), nil)
  H.rmrf(bare)
end

T["log: commits, more, <CR> opens a commit"] = function()
  for i = 1, 3 do
    H.write(root, "a.txt", { "v" .. i })
    H.commit_all(root, "commit " .. i)
  end
  local logv = require("gg.ui.git.log.view")
  local per = logv.PER_PAGE
  logv.PER_PAGE = 2
  local ok, err = pcall(function()
    local v = open("gg.ui.git.log.view")
    H.wait_for(function()
      return v.data.status == "ready"
    end)
    local c = content(v)
    eq(c[2]:find("commit 3", 1, true) ~= nil, true)
    eq(vim.startswith(c[2], " ●── main "), true)
    eq(c[4], " [P] more")
    keys("P")
    H.wait_for(function()
      return #v.data.commits == 4
    end)
    eq(has(v, "first commit"), true)
    eq(has(v, "[P] more"), false)
    on(v, "commit 2")
    keys("y")
    eq(#vim.fn.getreg('"'), 40)
    keys("<CR>")
    H.wait_for(function()
      return table.concat(lines(vim.api.nvim_get_current_buf()), "\n"):find("+ v2", 1, true) ~= nil
    end)
  end)
  logv.PER_PAGE = per
  assert(ok, err)
end

T["log: the commit graph; a shows every branch; hints follow the row"] = function()
  H.git(root, { "switch", "-q", "-c", "topic" })
  H.write(root, "b.txt", "b\n")
  H.commit_all(root, "topic work")
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "a.txt", { "main" })
  H.commit_all(root, "main work")
  H.git(root, { "merge", "-q", "--no-ff", "-m", "merge topic", "topic" })
  H.git(root, { "switch", "-q", "-c", "lonely" })
  H.commit_all(root, "lonely work")
  H.git(root, { "switch", "-q", "main" })
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  local c = content(v)
  -- the merge opens a lane for the topic, the fork point closes it
  eq(vim.startswith(c[2], " ○─┬── main "), true)
  eq(c[2]:find("merge topic", 1, true) ~= nil, true)
  eq(vim.startswith(c[3], " ● │ ") or vim.startswith(c[3], " │ ●── topic "), true)
  eq(vim.startswith(c[4], " ● │ ") or vim.startswith(c[4], " │ ●── topic "), true)
  eq(vim.startswith(c[5], " ●─╯ "), true)
  eq(c[5]:find("first commit", 1, true) ~= nil, true)
  eq(has(v, "lonely work"), false)
  local f = footer(v)
  eq(f:find("[i] Diff", 1, true) ~= nil, true)
  eq(f:find("[v] View…", 1, true) ~= nil, true)
  eq(in_menu("v", "a"), "All branches")
  -- no GitLab project: no merge request
  eq(f:find("GitLab", 1, true), nil)
  keys("va")
  H.wait_for(function()
    return v.data.status == "ready" and has(v, "lonely work")
  end)
  eq(in_menu("v", "a"), "Current branch")
  local title = table.concat(vim.tbl_map(function(x)
    return x[1]
  end, vim.api.nvim_win_get_config(v.h.content_float.win).title or {}))
  local htitle = table.concat(vim.tbl_map(function(x)
    return x[1]
  end, vim.api.nvim_win_get_config(v.h.header_float.win).title or {}))
  eq((title .. htitle):find("all branches", 1, true) ~= nil, true)
  keys("va")
  H.wait_for(function()
    return v.data.status == "ready" and not has(v, "lonely work") and has(v, "merge topic")
  end)
end

T["log: o orders by date, the cursor stays on its commit; the working tree's row"] = function()
  local now = os.time()
  local function commit_at(msg, days)
    local at = ("%d +0000"):format(now - days * 86400)
    vim.env.GIT_COMMITTER_DATE, vim.env.GIT_AUTHOR_DATE = at, at
    H.commit_all(root, msg)
    vim.env.GIT_COMMITTER_DATE, vim.env.GIT_AUTHOR_DATE = nil, nil
  end
  commit_at("base", 40)
  H.git(root, { "switch", "-q", "-c", "topic" })
  commit_at("topic old", 30)
  commit_at("topic new", 10)
  H.git(root, { "switch", "-q", "main" })
  commit_at("main middle", 20)
  H.write(root, "a.txt", { "changed" })
  local v = open("gg.ui.git.log.view", { all = true })
  H.wait_for(function()
    return v.placed
  end)
  local function order()
    local out = {}
    for _, r in ipairs({ "topic new", "main middle", "topic old" }) do
      table.insert(out, row_of(v, r))
    end
    return out
  end
  local c = content(v)
  eq(vim.startswith(c[2], " ◌──── working tree "), true)
  eq(c[2]:find("1 unstaged", 1, true) ~= nil, true)
  -- a branch's commits together; the cursor on a commit, not on the tree
  eq(order(), { 3, 5, 4 })
  eq(v:commit().subject, "topic new")
  eq(in_menu("v", "o"), "By date")
  on(v, "main middle")
  keys("vo")
  H.wait_for(function()
    return v.placed
  end)
  local o = order()
  eq(o[1] < o[2] and o[2] < o[3], true)
  eq(has(v, " Last 30 days "), true)
  eq(v:commit().subject, "main middle")
  eq(in_menu("v", "o"), "By branch")
  keys("vo")
  H.wait_for(function()
    return v.placed
  end)
  eq(order(), { 3, 5, 4 })
  eq(has(v, " Last 30 days "), false)
  eq(v:commit().subject, "main middle")
  -- a clean tree has no row; the cursor stays on the commit
  H.git(root, { "checkout", "-q", "a.txt" })
  keys("R")
  H.wait_for(function()
    return v.data.status == "ready" and not has(v, "working tree")
  end)
  eq(v:commit().subject, "main middle")
  -- <CR> on the row: the changes
  H.write(root, "a.txt", { "changed" })
  keys("R")
  H.wait_for(function()
    return has(v, "working tree")
  end)
  on(v, "working tree")
  eq(v:commit(), nil)
  keys("<CR>")
  H.wait_for(function()
    return table.concat(lines(vim.api.nvim_get_current_buf()), "\n"):find("changed", 1, true) ~= nil
  end)
  eq(#s.screens, 2)
end

T["branches: the hints follow the row"] = function()
  H.git(root, { "branch", "other" })
  H.git(root, { "tag", "v1" })
  local v = open("gg.ui.git.branches.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  local function hint_of(pat)
    go(v, pat)
    return footer(v)
  end
  local cur = hint_of("main")
  eq(cur:find("Switch", 1, true), nil)
  -- what applies to the row is lit in the menu, the rest is dimmed
  eq({ in_menu("b", "d"), in_menu("b", "r") }, { nil, "Rename" })
  local other = hint_of("other")
  eq(other:find("Switch", 1, true) ~= nil, true)
  eq(other:find("[b] Branch… • [r] Rebase… • [d] Compare…", 1, true) ~= nil, true)
  eq(in_menu("b", "d"), "Delete")
  local tag = hint_of("v1")
  eq(tag:find("Check out", 1, true) ~= nil, true)
  eq({ in_menu("b", "r"), in_menu("b", "u"), in_menu("b", "n") }, { nil, nil, "New from here" })
  local sec = vim.tbl_map(function(x)
    return x.desc
  end, v:hints("section"))
  eq(sec, { "Branch…", "Fold", "Fetch", "Help" })
end

T["branches: marks merged and gone branches; X deletes them after one confirm"] = function()
  H.git(root, { "branch", "done" })
  H.git(root, { "switch", "-q", "-c", "open" })
  H.write(root, "o.txt", { "o" })
  H.commit_all(root, "open work")
  H.git(root, { "switch", "-q", "-c", "gone" })
  H.write(root, "g.txt", { "g" })
  H.commit_all(root, "gone work")
  H.git(root, { "switch", "-q", "main" })
  H.git(root, { "remote", "add", "origin", root .. "/nowhere" })
  H.git(root, { "config", "branch.gone.remote", "origin" })
  H.git(root, { "config", "branch.gone.merge", "refs/heads/gone" })
  local v = open("gg.ui.git.branches.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  eq(v.data.default_local, "main")
  local function row(name)
    return content(v)[row_of(v, " " .. name .. " ")]
  end
  eq(row("done"):find("merged", 1, true) ~= nil, true)
  eq(row("main"):find("default", 1, true) ~= nil, true)
  eq(row("open"):find("merged", 1, true), nil)
  eq(row("gone"):find("gone", 1, true) ~= nil, true)
  local asked
  local ask = confirm.ask
  confirm.ask = function(q, yes)
    asked = q
    yes()
  end
  keys("bc")
  confirm.ask = ask
  eq(vim.split(asked, "\n"), { "Delete 2 branches?", "  done  (merged)", "  gone  (upstream gone, not merged into main)" })
  H.wait_for(function()
    return not has(v, "  done ") and not has(v, "  gone ")
  end)
  eq(vim.trim((H.git(root, { "branch", "--format=%(refname:short)" }))), "main\nopen")
  eq(last_notice(), "gg.ui: Deleted 2 branches")
  keys("bc")
  eq(last_notice(), "gg.ui: No merged or gone branches")
end

T["branches: create, switch, rename, delete"] = function()
  local v = open("gg.ui.git.branches.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  eq(content(v)[2], " ▾ Local 1")
  eq(vim.startswith(content(v)[3], " ● main"), true)
  answer("topic")
  keys("bn")
  H.wait_for(function()
    return vim.trim((H.git(root, { "branch", "--show-current" }))) == "topic"
  end)
  H.wait_for(function()
    return has(v, " ● topic")
  end)
  on(v, "  main")
  keys("<CR>")
  H.wait_for(function()
    return vim.trim((H.git(root, { "branch", "--show-current" }))) == "main"
  end)
  H.wait_for(function()
    return has(v, " ● main")
  end)
  on(v, "  topic")
  answer("renamed")
  keys("br")
  H.wait_for(function()
    return has(v, "  renamed")
  end)
  on(v, "  renamed")
  answer("y")
  keys("x")
  H.wait_for(function()
    return not has(v, "renamed")
  end)
  eq(vim.trim((H.git(root, { "branch", "--list", "renamed" }))), "")
  on(v, " ● main")
  keys("x")
  eq(last_notice(), "gg.ui: Switch to another branch first")
end

-- the file in the current window, and the blame column beside it
local function blame_column(path)
  vim.cmd("only")
  vim.cmd.edit(vim.fn.fnameescape(root .. "/" .. path))
  local file_win = vim.api.nvim_get_current_win()
  local v = require("gg.ui.git.blame.view").open({ root = root, path = path, cfg = config.get() })
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  return v, file_win
end

T["blame: a column beside the file, bound to it; the run under the cursor"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.commit_all(root, "second")
  local v, file_win = blame_column("a.txt")
  -- left of the file, bound to it
  eq(vim.api.nvim_win_get_position(v.win)[2] < vim.api.nvim_win_get_position(file_win)[2], true)
  eq(vim.wo[v.win].scrollbind and vim.wo[v.win].cursorbind, true)
  eq(vim.wo[file_win].scrollbind and vim.wo[file_win].cursorbind, true)
  eq(vim.api.nvim_get_current_win(), file_win)
  local c = lines(v.buf)
  eq(#c, 3)
  eq(c[1]:find("^╶ %x+ Test User  %d%d%d%d%-%d%d%-%d%d$") ~= nil, true)
  eq(c[2]:find("^╶ %x+ Test User") ~= nil, true)
  eq(c[3]:find("^╶ ") ~= nil, true)
  eq(v:row(2).commit.summary, "second")
  -- the run under the cursor is highlighted on both sides
  vim.api.nvim_win_set_cursor(file_win, { 2, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_win_get_buf(file_win) })
  local ns = vim.api.nvim_create_namespace("gg.ui.git.blame.current")
  local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(file_win), ns, 0, -1, {})
  eq(#marks, 1)
  eq(marks[1][2], 1)
  -- the statusline holds the keys
  eq(vim.wo[v.win].statusline:find("[i]%#GitlabHintText# Diff", 1, true) ~= nil, true)
  -- q closes it and gives the options back
  vim.api.nvim_set_current_win(v.win)
  keys("q")
  eq(vim.api.nvim_win_is_valid(v.win), false)
  eq(vim.wo[file_win].scrollbind, false)
  eq(vim.wo[file_win].cursorbind, false)
end

T["blame: follows unsaved text and writes; <CR> opens the commit"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.commit_all(root, "second")
  local v, file_win = blame_column("a.txt")
  vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(file_win), 3, 3, false, { "four" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = vim.api.nvim_win_get_buf(file_win) })
  H.wait_for(function()
    return #lines(v.buf) == 4 and lines(v.buf)[4]:find("Not committed yet", 1, true) ~= nil
  end)
  vim.cmd("silent write")
  H.wait_for(function()
    return lines(v.buf)[4]:find("Not committed yet", 1, true) ~= nil and not v.scope:busy("blame")
  end)
  vim.api.nvim_set_current_win(v.win)
  vim.api.nvim_win_set_cursor(v.win, { 4, 0 })
  keys("<CR>")
  eq(last_notice(), "gg.ui: The line is not committed yet")
  vim.api.nvim_win_set_cursor(v.win, { 2, 0 })
  keys("<CR>")
  H.wait_for(function()
    return table.concat(lines(vim.api.nvim_get_current_buf()), "\n"):find("+ TWO", 1, true) ~= nil
  end)
  keys("Q")
  -- :GG blame on the file again closes the column
  vim.api.nvim_set_current_win(file_win)
  require("gg.ui.git.blame.view").toggle({ root = root, path = "a.txt", cfg = config.get() })
  eq(vim.api.nvim_win_is_valid(v.win), false)
  vim.cmd("only")
end

T["blame: B in the status edits the file with the column beside it"] = function()
  H.write(root, "a.txt", { "one", "TWO", "three" })
  H.commit_all(root, "second")
  H.write(root, "a.txt", { "one", "TWO", "three", "x" })
  local v = status()
  on(v, " M   a.txt")
  keys("B")
  local col
  H.wait_for(function()
    col = require("gg.ui.git.blame.view").get()
    return col ~= nil and col.data.status == "ready"
  end)
  eq(vim.api.nvim_buf_get_name(col.file_buf), vim.uv.fs_realpath(root .. "/a.txt"))
  col:close()
  vim.cmd("only")
end

T[":GG opens the status of the current buffer's repository"] = function()
  vim.cmd("runtime plugin/gg.lua")
  H.write(root, "a.txt", { "changed" })
  vim.cmd("edit " .. vim.fn.fnameescape(root .. "/keep.txt"))
  vim.cmd("GG")
  H.wait_for(function()
    return vim.bo[vim.api.nvim_get_current_buf()].filetype == "gg_ui_detail_git_status"
      and table.concat(lines(vim.api.nvim_get_current_buf()), "\n"):find("a.txt", 1, true) ~= nil
  end)
  keys("Q")
  eq(vim.api.nvim_buf_get_name(0), root .. "/keep.txt")
  local complete = require("gg.ui.git").complete
  eq(complete("b", "GG b"), { "branches", "blame" })
  eq(complete("", "GG diff "), { "--staged" })
  eq(complete("", "GG log "), { "--all" })
  vim.cmd("GG nope")
  H.wait_for(function()
    return last_notice():find("unknown subcommand", 1, true) ~= nil
  end)
  vim.cmd("bwipeout!")
  -- the plugin file also attaches the git signs: off again for the other tests
  H.signs_off()
end

return T
