-- Rebasing from the git screens, against real temporary repositories: the
-- rebase editor (from the log, the branches, :GG rebase), messages in the
-- commit popup, a conflict in the status (continue, skip, abort), the quick
-- actions (fix up, reword, drop), undo, and the force push after a rebase.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local stack = require("gg.ui.runtime.stack")
local eq = MiniTest.expect.equality

local root, s, editor
local saved = {}
local notices
local rview = require("gg.ui.git.rebase.view")
local open_editor = rview.open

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
      editor = nil
      rview.open = function(...)
        editor = open_editor(...)
        return editor
      end
      root = H.git_repo()
      H.write(root, "a.txt", "a\n")
      H.commit_all(root, "first commit")
      H.write(root, "b.txt", "b\n")
      H.commit_all(root, "add b")
      H.write(root, "a.txt", "changed\n")
      H.commit_all(root, "change a")
      H.write(root, "d.txt", "d\n")
      H.commit_all(root, "add d")
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      rview.open = open_editor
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

local function answer(text)
  vim.ui.input = function(_, cb)
    cb(text)
  end
end

local function notice_with(pat)
  for i = #notices, 1, -1 do
    if notices[i].msg:find(pat, 1, true) then
      return notices[i].msg
    end
  end
  return nil
end

local function subjects()
  return vim.split(vim.trim((H.git(root, { "log", "--format=%s" }))), "\n", { plain = true })
end

local function sha(rev)
  return vim.trim((H.git(root, { "rev-parse", rev })))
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

local function on(view, pat)
  local at = row_of(view, pat)
  assert(at, "no row " .. pat .. " in\n" .. table.concat(content(view), "\n"))
  view.h:set_cursor(at)
  return at
end

local function footer(view)
  local f = vim.api.nvim_win_get_config(view.h.content_float.win).footer
  return type(f) == "table" and table.concat(vim.tbl_map(function(x)
    return x[1]
  end, f)) or ""
end

local function log()
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  return v
end

local function status()
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return v.data.status ~= nil
  end)
  return v
end

local function reloaded(view, cond)
  H.wait_for(function()
    return not view.h.scope:busy("load") and cond()
  end, 5000)
end

-- the editor from `r` on the row with `pat` in `view`
local function editor_on(view, pat)
  on(view, pat)
  keys("rr")
  H.wait_for(function()
    return editor ~= nil and s:top() == editor.screen
  end, 4000)
  return editor
end

local function popup()
  local top = s.screens[#s.screens]
  local m = top and top.group and top.group.members
  return m and m.side and m or nil
end

local function write_message(subject, body)
  H.wait_for(function()
    return popup() ~= nil
  end)
  local p = popup()
  vim.cmd("stopinsert")
  vim.api.nvim_buf_set_lines(p.title.buf, 0, -1, false, { subject })
  eq(p.body ~= nil, body ~= nil) -- a box only with `git.commit_body`
  if body then
    vim.api.nvim_buf_set_lines(p.body.buf, 0, -1, false, body)
  end
  keys("<C-s>")
  H.wait_for(function()
    return popup() == nil
  end)
end

local function done()
  return not vim.uv.fs_stat(root .. "/.git/rebase-merge")
end

-- the line of `view` with `pat`
local function at(view, pat)
  local i = row_of(view, pat)
  return i and content(view)[i] or ""
end

local function action_of(view, pat)
  return vim.trim(at(view, pat):sub(1, 9))
end

T["editor: r in the log opens it on the commits above; d, J, S rewrite the history"] = function()
  local v = log()
  local e = editor_on(v, "add b")
  eq(#vim.tbl_filter(function(l)
    return vim.startswith(l, " pick")
  end, content(e)), 2)
  eq(vim.startswith(at(e, "add d"), " pick    ●  "), true)
  eq(row_of(e, "add d") < row_of(e, "change a"), true)
  eq(at(e, "add b"):find("○", 1, true) ~= nil, true)
  eq(lines(e.h.header_float.buf)[1]:find("⎇ main", 1, true) ~= nil, true)
  eq(footer(e):find("[p] Pick", 1, true) ~= nil, true)
  eq(footer(e):find("[J/K] Move", 1, true) ~= nil, true)
  eq(footer(e):find("no changes · [S] Start", 1, true) ~= nil, true)
  s:close()
  -- the root commit: the whole history
  v = log()
  e = nil
  e = editor_on(v, "first commit")
  eq(at(e, "the start of the history") ~= "", true)
  eq(action_of(e, "first commit"), "pick")
  on(e, "add b")
  keys("d")
  eq(vim.startswith(at(e, "add b"), " drop    ╳  "), true)
  -- the bottom commit cannot fold
  on(e, "first commit")
  keys("f")
  eq(notice_with("Nothing below to fold into") ~= nil, true)
  on(e, "add d")
  keys("J")
  eq(row_of(e, "add d") > row_of(e, "change a"), true)
  eq(at(e, "add d"):find("↕", 1, true) ~= nil, true)
  eq(footer(e):find("1 dropped · 1 moved", 1, true) ~= nil, true)
  -- undo and redo
  keys("u")
  eq(row_of(e, "add d") < row_of(e, "change a"), true)
  keys("<C-r>")
  eq(row_of(e, "add d") > row_of(e, "change a"), true)
  keys("S")
  H.wait_for(function()
    return s:top() == v.screen and subjects()[1] == "change a"
  end, 6000)
  eq(subjects(), { "change a", "add d", "first commit" })
  eq(notice_with("Rewrote the history") ~= nil, true)
  eq(vim.uv.fs_stat(root .. "/b.txt"), nil)
  -- the log shows the new history
  H.wait_for(function()
    return not has(v, "add b") and has(v, "add d")
  end, 4000)
end

T["editor: q asks when the plan has changes; visual ranges"] = function()
  local v = log()
  local e = editor_on(v, "add b")
  on(e, "add d")
  keys("Vjd")
  eq(action_of(e, "add d"), "drop")
  eq(action_of(e, "change a"), "drop")
  answer("n")
  keys("q")
  eq(s:top() == e.screen, true)
  answer("y")
  keys("q")
  eq(s:top() == v.screen, true)
  eq(subjects()[1], "add d")
end

T["editor: the pane shows the resulting commit and what may conflict"] = function()
  local v = log()
  local e = editor_on(v, "first commit")
  local function pane()
    return table.concat(lines(e.h.sidebar_float.buf), "\n")
  end
  -- the cursor set from here: what moving it does
  local function to(pat)
    on(e, pat)
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = e.h:buf("main") })
  end
  H.wait_for(function()
    return e.data.stats ~= nil
  end, 4000)
  -- wider than the detail views' sidebar, the plan keeps its room
  eq(e.h:sidebar_width() > 32, true)
  eq(e.h:content_width() >= require("gg.ui.git.rebase.render").WAS_WIDTH, true)
  to("change a")
  eq(pane():find("After the rebase · 1 file", 1, true) ~= nil, true)
  eq(pane():find("M  a.txt", 1, true) ~= nil, true)
  eq(pane():find("Ends the same as now", 1, true) ~= nil, true)
  -- a fixup: the pane follows the cursor and shows both commits
  to("add d")
  keys("f")
  eq(pane():find("change a", 1, true) ~= nil, true)
  eq(pane():find("add d", 1, true) ~= nil, true)
  eq(pane():find("A  d.txt", 1, true) ~= nil, true)
  keys("u")
  -- "change a" below "first commit": both change a.txt
  to("change a")
  keys("2J")
  eq(pane():find("⚠ 1 file may conflict", 1, true) ~= nil, true)
  eq(lines(e.h.header_float.buf)[2]:find("1 file may conflict", 1, true) ~= nil, true)
  -- dropping "add b" takes b.txt out
  keys("u")
  to("add b")
  keys("d")
  eq(pane():find("Its changes leave the branch", 1, true) ~= nil, true)
  eq(pane():find("Drops the changes to 1 file", 1, true) ~= nil, true)
end

T["editor: without git.commit_body a reword and a squash keep the body"] = function()
  H.git(root, { "commit", "-q", "--amend", "-m", "add d\n\nits body" })
  local v = log()
  local e = editor_on(v, "first commit")
  on(e, "add d")
  keys("r")
  H.wait_for(function()
    return popup() ~= nil and lines(popup().title.buf)[1] == "add d"
  end)
  eq(table.concat(lines(popup().side.buf), "\n"):find("The message's body (1 line) stays as it is", 1, true) ~= nil, true)
  write_message("Add D")
  -- a squash: the subject to change, the other commit's message is the body
  on(e, "change a")
  keys("s")
  write_message("A and B")
  keys("S")
  H.wait_for(function()
    return done() and subjects()[1] == "Add D"
  end, 6000)
  eq(subjects(), { "Add D", "A and B", "first commit" })
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B" }))), "Add D\n\nits body")
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B", "HEAD~1" }))), "A and B\n\nchange a")
end

T["editor: reword and squash messages are written in the commit popup"] = function()
  config.setup({ git = { commit_body = true } })
  local v = log()
  local e = editor_on(v, "first commit")
  on(e, "add b")
  keys("r")
  H.wait_for(function()
    return popup() ~= nil and lines(popup().title.buf)[1] == "add b"
  end)
  write_message("Add B", { "why" })
  eq(action_of(e, "Add B"), "reword")
  eq(has(e, "was: add b"), true)
  -- a squash into "change a" asks for its message; cancelled, it goes too
  on(e, "add d")
  keys("s")
  H.wait_for(function()
    return popup() ~= nil
  end)
  eq(lines(popup().title.buf)[1], "change a")
  vim.cmd("stopinsert")
  keys("<Esc><Esc>")
  H.wait_for(function()
    return popup() == nil and action_of(e, "add d") == "pick"
  end)
  -- now for real
  on(e, "add d")
  keys("s")
  write_message("A and D", {})
  eq(vim.startswith(at(e, "add d"), " squash  ┃"), true)
  eq(has(e, "A and D"), true)
  keys("S")
  H.wait_for(function()
    return subjects()[1] == "A and D"
  end, 6000)
  eq(subjects(), { "A and D", "Add B", "first commit" })
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B" }))), "A and D")
  eq(vim.trim((H.git(root, { "log", "-1", "--format=%B", "HEAD~1" }))), "Add B\n\nwhy")
  eq(H.read(root .. "/d.txt"), "d\n")
end

-- "other" changes a.txt too: rebasing main onto it stops on "change a"
local function conflicting_branch()
  local first = sha("HEAD~3")
  H.git(root, { "branch", "other", first })
  H.git(root, { "switch", "-q", "other" })
  H.write(root, "a.txt", "other\n")
  H.commit_all(root, "other a")
  H.git(root, { "switch", "-q", "main" })
end

-- the status after `o` on "other" in the branches view and `S`: stopped
local function stopped_status()
  notices = {}
  conflicting_branch()
  local v = status()
  keys("bb")
  H.wait_for(function()
    local b = s:top()
    return b ~= v.screen
  end)
  local bview
  -- the branches view is the top screen; find its buffer
  H.wait_for(function()
    local buf = vim.api.nvim_get_current_buf()
    for i, l in ipairs(lines(buf)) do
      if l:find("other", 1, true) then
        vim.api.nvim_win_set_cursor(0, { i, 0 })
        bview = buf
        return true
      end
    end
    return false
  end, 4000)
  eq(bview ~= nil, true)
  keys("ro")
  H.wait_for(function()
    return editor ~= nil and s:top() == editor.screen
  end, 4000)
  eq(lines(editor.h.header_float.buf)[1]:find("onto %x+ other") ~= nil, true)
  keys("S")
  H.wait_for(function()
    return s:top() ~= editor.screen
  end, 6000)
  eq(notice_with("Conflict in") ~= nil, true)
  -- back to the status
  keys("q")
  reloaded(v, function()
    return has(v, "Rebasing main onto")
  end)
  return v
end

T["status: a conflict stops the rebase; c continues once resolved"] = function()
  local v = stopped_status()
  eq(has(v, "conflict · 1 file"), true)
  eq(has(v, "▶ "), true)
  eq(lines(v.h.header_float.buf)[1]:find("rebasing 2/3", 1, true) ~= nil, true)
  on(v, "Rebasing main")
  eq(footer(v):find("[cc] Continue • [s] Skip • [x] Abort", 1, true) ~= nil, true)
  keys("cc")
  eq(notice_with("Resolve 1 conflicted file first") ~= nil, true)
  H.write(root, "a.txt", "resolved\n")
  on(v, "UU  a.txt")
  keys("s")
  reloaded(v, function()
    return not has(v, "Conflicts")
  end)
  keys("cc")
  H.wait_for(done, 6000)
  reloaded(v, function()
    return not has(v, "Rebasing")
  end)
  eq(subjects(), { "add d", "change a", "add b", "other a", "first commit" })
  eq(H.read(root .. "/a.txt"), "resolved\n")
end

T["status: s on the rebase skips the commit, x aborts"] = function()
  local v = stopped_status()
  local before = vim.trim((H.git(root, { "rev-parse", "ORIG_HEAD" })))
  on(v, "Rebasing main")
  answer("y")
  keys("x")
  H.wait_for(done, 6000)
  reloaded(v, function()
    return not has(v, "Rebasing")
  end)
  eq(sha("HEAD"), before)
  eq(subjects()[1], "add d")
  -- again, then skip
  s:close()
  editor = nil
  H.git(root, { "branch", "-D", "other" })
  v = stopped_status()
  on(v, "▶ ")
  answer("y")
  keys("s")
  H.wait_for(done, 6000)
  eq(subjects(), { "add d", "add b", "other a", "first commit" })
end

T["quick actions: F fixes up, w rewords, d drops, gu undoes"] = function()
  local v = log()
  -- nothing staged
  on(v, "add b")
  keys("rf")
  H.wait_for(function()
    return notice_with("Nothing staged · stage the changes to fold into") ~= nil
  end)
  H.write(root, "b.txt", "b fixed\n")
  H.git(root, { "add", "b.txt" })
  keys("rf")
  H.wait_for(function()
    return notice_with("Fixed up") ~= nil
  end, 6000)
  eq(subjects(), { "add d", "change a", "add b", "first commit" })
  eq(vim.trim((H.git(root, { "show", "HEAD~2:b.txt" }))), "b fixed")
  -- reword an older commit
  H.wait_for(function()
    return v.data.status == "ready" and has(v, "change a")
  end, 4000)
  on(v, "change a")
  keys("rw")
  H.wait_for(function()
    return popup() ~= nil and lines(popup().title.buf)[1] == "change a"
  end, 4000)
  write_message("Change A")
  H.wait_for(function()
    return subjects()[2] == "Change A"
  end, 6000)
  -- reword HEAD: an amend that leaves the staged changes alone
  H.write(root, "s.txt", "staged\n")
  H.git(root, { "add", "s.txt" })
  H.wait_for(function()
    return v.data.status == "ready" and has(v, "Change A")
  end, 4000)
  on(v, "add d")
  keys("rw")
  H.wait_for(function()
    return popup() ~= nil and lines(popup().title.buf)[1] == "add d"
  end, 4000)
  write_message("Add D")
  H.wait_for(function()
    return subjects()[1] == "Add D"
  end, 6000)
  eq(vim.trim((H.git(root, { "diff", "--cached", "--name-only" }))), "s.txt")
  H.git(root, { "reset", "-q", "s.txt" })
  vim.fn.delete(root .. "/s.txt")
  -- drop, then undo it
  local before = sha("HEAD")
  H.wait_for(function()
    return v.data.status == "ready" and has(v, "Add D")
  end, 4000)
  on(v, "add b")
  answer("y")
  keys("rd")
  H.wait_for(function()
    return notice_with("Dropped") ~= nil
  end, 6000)
  eq(subjects(), { "Add D", "Change A", "first commit" })
  keys("ru")
  H.wait_for(function()
    return notice_with("main is back at") ~= nil
  end, 6000)
  eq(sha("HEAD"), before)
  keys("ru")
  H.wait_for(function()
    return notice_with("The last change to the branch was not a rebase") ~= nil
  end, 4000)
end

T["refusals: merges, nothing to rebase, not on the branch"] = function()
  H.git(root, { "switch", "-q", "-c", "side", "HEAD~2" })
  H.write(root, "s.txt", "s\n")
  H.commit_all(root, "side work")
  H.git(root, { "switch", "-q", "main" })
  H.git(root, { "merge", "-q", "--no-edit", "side" })
  local v = log()
  on(v, "first commit")
  keys("rr")
  H.wait_for(function()
    return notice_with("The commits contain merges") ~= nil
  end, 4000)
  eq(editor, nil)
  on(v, "add d")
  keys("rd")
  H.wait_for(function()
    return notice_with("contain merges") ~= nil
  end, 4000)
  -- the newest commit: nothing above it
  local first = row_of(v, " ")
  v.h:set_cursor(first)
  keys("rr")
  H.wait_for(function()
    return notice_with("Nothing above") ~= nil
  end, 4000)
  -- a commit of another branch
  keys("a")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  H.git(root, { "switch", "-q", "-c", "lonely", "HEAD~1" })
  H.commit_all(root, "lonely work")
  H.git(root, { "switch", "-q", "main" })
  s:close()
  v = open("gg.ui.git.log.view", { all = true })
  H.wait_for(function()
    return v.data.status == "ready" and has(v, "lonely work")
  end)
  on(v, "lonely work")
  keys("rr")
  H.wait_for(function()
    return notice_with("is not on main") ~= nil or notice_with("Nothing above") ~= nil
  end, 4000)
  -- detached
  s:close()
  H.git(root, { "switch", "-q", "--detach", "HEAD" })
  v = log()
  on(v, "first commit")
  keys("rr")
  H.wait_for(function()
    return notice_with("Not on a branch") ~= nil
  end, 4000)
end

T["P force-pushes a branch that diverged after a rebase, after asking"] = function()
  local remote = H.git_repo({ bare = true })
  H.git(root, { "remote", "add", "origin", remote })
  H.git(root, { "push", "-q", "-u", "origin", "main" })
  local v = log()
  local e = editor_on(v, "add b")
  eq(lines(e.h.header_float.buf)[1]:find("2 pushed to origin/main ⚠", 1, true) ~= nil, true)
  eq(at(e, "add d"):find("⇡", 1, true) ~= nil, true)
  on(e, "change a")
  keys("d")
  answer("n")
  keys("S")
  eq(s:top() == e.screen, true)
  answer("y")
  keys("S")
  H.wait_for(function()
    return subjects()[1] == "add d" and #subjects() == 3
  end, 6000)
  H.wait_for(function()
    return notice_with("push with [P] (force)") ~= nil
  end, 4000)
  s:close()
  local st = status()
  reloaded(st, function()
    return st.data.status.branch.behind == 2 and st.data.status.branch.ahead == 1
  end)
  answer("n")
  keys("P")
  H.wait_for(function()
    return #notices > 0
  end)
  eq(vim.trim((H.git(remote, { "log", "-1", "--format=%s", "main" }))), "add d")
  eq(#vim.split(vim.trim((H.git(remote, { "log", "--format=%s", "main" }))), "\n"), 4)
  answer("y")
  keys("P")
  H.wait_for(function()
    return notice_with("Force-pushed main to origin") ~= nil
  end, 6000)
  eq(vim.trim((H.git(remote, { "rev-parse", "main" }))), sha("HEAD"))
  H.rmrf(remote)
end

T[":GG rebase <ref> opens the editor over the status; :GG rebase abort, continue"] = function()
  conflicting_branch()
  local gg = require("gg.ui.git")
  vim.cmd("cd " .. vim.fn.fnameescape(root))
  gg.command({ "rebase", "other" })
  H.wait_for(function()
    return editor ~= nil
  end, 4000)
  s = editor.ctx.stack
  eq(s:depth(), 2)
  keys("S")
  H.wait_for(function()
    return vim.uv.fs_stat(root .. "/.git/rebase-merge") ~= nil and s:top() ~= editor.screen
  end, 6000)
  gg.command({ "rebase", "continue" })
  H.wait_for(function()
    return notice_with("Resolve 1 conflicted file first") ~= nil
  end, 4000)
  answer("y")
  gg.command({ "rebase", "abort" })
  H.wait_for(done, 6000)
  eq(subjects()[1], "add d")
  H.wait_for(function()
    return notice_with("Rebase aborted") ~= nil
  end, 4000)
  gg.command({ "rebase" })
  H.wait_for(function()
    return notice_with("Usage: :GG rebase") ~= nil
  end, 4000)
  eq(gg.complete("", "GG rebase "), { "continue", "skip", "abort", "undo", "-i" })
  vim.cmd("cd -")
end

return T
