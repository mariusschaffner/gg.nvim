-- Comparing commits: the ends of a selection (pure) and `<CR>` on commits
-- selected in visual mode in the log and the status, against real
-- temporary repositories.
local H = require("tests.helpers")
local compare = require("gg.ui.git.compare")
local actions_menu = require("tests.support.menu")
local config = require("gg.ui.config")
local stack = require("gg.ui.runtime.stack")
local eq = MiniTest.expect.equality

local root, s
local saved = {}
local notices

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify }
      vim.o.columns, vim.o.lines = 140, 40
      notices = {}
      vim.notify = function(msg, level)
        table.insert(notices, { msg = msg, level = level })
      end
      root = H.git_repo()
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      vim.notify = saved.notify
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

-- every line shown in the current tab page, and the titles of the boxes
local function screen_text()
  local out = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    vim.list_extend(out, lines(vim.api.nvim_win_get_buf(w)))
    for _, c in ipairs(vim.api.nvim_win_get_config(w).title or {}) do
      table.insert(out, c[1])
    end
  end
  return table.concat(out, "\n")
end

local function shows(pat)
  return screen_text():find(pat, 1, true) ~= nil
end

-- the diff viewer once its files are listed
local function loaded(title)
  H.wait_for(function()
    return shows(title) and not shows("Loading")
  end)
end

local function open(module)
  s = stack.new()
  local view
  s:push(function(st)
    view = require(module).open({ stack = st, cfg = config.get(), root = root })
    return view.screen
  end)
  return view
end

local function row_of(view, pat)
  for i, l in ipairs(lines(view.h:buf("main"))) do
    if l:find(pat, 1, true) then
      return i
    end
  end
  error("no row " .. pat .. " in\n" .. table.concat(lines(view.h:buf("main")), "\n"))
end

-- select rows `a..b` linewise and press <CR>
local function select_open(view, a, b)
  view.h:set_cursor(a)
  keys("V" .. (b > a and (b - a) .. "j" or "") .. "<CR>")
end

-- c1 adds a.txt, c2 adds b.txt, c3 adds c.txt, c4 adds d.txt
local function history()
  local shas = {}
  for i, f in ipairs({ "a", "b", "c", "d" }) do
    H.write(root, f .. ".txt", { f })
    shas[i] = H.commit_all(root, "c" .. i)
  end
  return shas
end

-- ---------------------------------------------------------------- pure

T["ends and the old side"] = function()
  local a = { sha = ("a"):rep(40), parents = { ("0"):rep(40) } }
  local b = { sha = ("b"):rep(40), parents = {} }
  eq({ compare.ends({ a }) }, {})
  eq({ compare.ends({ a, a }) }, {})
  local top, bottom = compare.ends({ a, { sha = "x" }, b })
  eq({ top.sha, bottom.sha }, { a.sha, b.sha })
  eq(compare.from({ top = b, bottom = a, span = true }), a.sha .. "^")
  eq(compare.from({ top = a, bottom = b, span = true }), compare.EMPTY_TREE[40])
  eq(compare.from({ top = a, bottom = b, span = false }), b.sha)
end

T["the commits of a range"] = function()
  local a = { sha = ("a"):rep(40), parents = { ("0"):rep(40) } }
  local b = { sha = ("b"):rep(40), parents = {} }
  eq(compare.commits_rev({ top = b, bottom = a, span = true }), a.sha .. "^.." .. b.sha)
  eq(compare.commits_rev({ top = a, bottom = b, span = true }), a.sha)
  eq(compare.commits_rev({ top = a, bottom = b, span = false }), nil)
end

T["the Commits pane's rows"] = function()
  local source = require("gg.ui.git.source")
  local c1 = { sha = "1111", short_sha = "1111", subject = "one", committed_at = 0 }
  local c2 = { sha = "2222", short_sha = "2222", subject = "two", committed_at = 0 }
  local d = source.commits_doc({ c2, c1 }, nil, 40, 0)
  eq(d.lines[1], " ▶ All 2 commits")
  eq(vim.startswith(d.lines[2], "   2222 two"), true)
  eq(d.rows[3].commit, c1)
  d = source.commits_doc({ c2, c1 }, c1, 40, 0, true)
  eq(d.lines[1], "   All 2+ commits")
  eq(vim.startswith(d.lines[3], " ▶ 1111 one"), true)
  eq(source.commits_doc(nil, nil, 40, 0).lines[1], " Loading…")
end

-- the window whose buffer has a line starting with `prefix`
local function win_with(prefix)
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    for i, l in ipairs(lines(vim.api.nvim_win_get_buf(w))) do
      if vim.startswith(l, prefix) then
        return w, i
      end
    end
  end
  return nil
end

-- the files listed in the files pane
local function files_shown(want)
  H.wait_for(function()
    return not shows("Loading") and shows(want)
  end)
end

-- ---------------------------------------------------------------- log

T["log: V on commits, <CR> diffs them: the bottom one's changes included"] = function()
  history()
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  select_open(v, row_of(v, " c3"), row_of(v, " c2"))
  loaded("the selected commits")
  eq(shows("b.txt"), true)
  eq(shows("c.txt"), true)
  eq(shows("a.txt"), false)
  eq(shows("d.txt"), false)
  eq(shows("^ → "), true)
end

T["log: the Commits pane narrows the diff to one commit; [c / ]c step"] = function()
  history()
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  select_open(v, row_of(v, " c3"), row_of(v, " c2"))
  loaded("the selected commits")
  H.wait_for(function()
    return win_with(" ▶ All 2 commits") ~= nil
  end)
  -- numbered oldest first: the newest is commit 2 of 2
  keys("[c")
  files_shown("commit 2 of 2")
  eq(shows("c3"), true)
  eq(shows("c.txt"), true)
  eq(shows("b.txt"), false)
  keys("[c")
  files_shown("commit 1 of 2")
  eq(shows("b.txt"), true)
  eq(shows("c.txt"), false)
  keys("[c")
  eq(notices[#notices].msg, "gg.ui: The oldest commit of the diff")
  keys("]c]c")
  files_shown("the selected commits")
  eq(shows("b.txt") and shows("c.txt"), true)
  -- <CR> on a commit of the pane
  local w = win_with(" ▶ All 2 commits")
  vim.api.nvim_set_current_win(w)
  local _, at = win_with("   " .. vim.trim((H.git(root, { "rev-parse", "--short", "HEAD~2" }))))
  vim.api.nvim_win_set_cursor(w, { at, 0 })
  keys("<CR>")
  files_shown("commit 1 of 2")
  eq(shows("c.txt"), false)
  -- one file: the Commits pane stays, with the focus and the files' room
  local g = s:top().group
  eq({ g.members.sidebar, vim.api.nvim_get_current_win() }, { nil, g.members.commits.win })
  local height = vim.api.nvim_win_get_height(w)
  eq(height, vim.api.nvim_win_get_height(g.members.content.win))
  -- <Tab>: the diff, and back to the commits
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), g.members.content.win)
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), g.members.commits.win)
  -- every commit again: two files, the files pane is back
  vim.api.nvim_win_set_cursor(w, { select(2, win_with("   All 2 commits")), 0 })
  keys("<CR>")
  files_shown("the selected commits")
  eq(g.members.sidebar ~= nil, true)
  eq(vim.api.nvim_win_get_height(w) < height, true)
  eq(vim.api.nvim_get_current_win(), g.members.commits.win)
end

T["log: down to the root commit"] = function()
  history()
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  select_open(v, row_of(v, " c2"), row_of(v, " c1"))
  loaded("the selected commits")
  eq(shows("a.txt"), true)
  eq(shows("b.txt"), true)
  eq(shows("c.txt"), false)
end

T["log: commits on two branches are compared directly"] = function()
  history()
  H.git(root, { "switch", "-q", "-c", "side", "HEAD~2" })
  H.write(root, "s.txt", { "s" })
  H.commit_all(root, "side work")
  H.git(root, { "switch", "-q", "main" })
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  v:toggle_all()
  H.wait_for(function()
    return v.data.status == "ready" and #v.data.commits == 5
  end)
  -- c4 (main) above side work: not an ancestor of it
  local a, b = row_of(v, " c4"), row_of(v, " side work")
  select_open(v, math.min(a, b), math.max(a, b))
  loaded("compared directly")
  eq(shows("s.txt"), true)
  eq(shows("c.txt"), true)
  eq(shows("d.txt"), true)
end

T["log: one commit selected opens that commit"] = function()
  history()
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  local at = row_of(v, " c3")
  select_open(v, at, at)
  loaded("c.txt")
  eq(shows("the selected commits"), false)
  eq(shows("b.txt"), false)
end

-- ---------------------------------------------------------------- status

T["status: V on the recent commits, <CR> diffs them; files refused"] = function()
  history()
  H.write(root, "a.txt", { "changed" })
  local v = open("gg.ui.git.status.view")
  H.wait_for(function()
    return v.data.status ~= nil and #lines(v.h:buf("main")) > 1 and pcall(row_of, v, " c1")
  end)
  local f = row_of(v, "a.txt")
  select_open(v, f, f)
  eq(notices[#notices].msg, "gg.ui: Select recent commits to compare")
  select_open(v, row_of(v, " c4"), row_of(v, " c3"))
  loaded("the selected commits")
  eq(shows("c.txt"), true)
  eq(shows("d.txt"), true)
  eq(shows("b.txt"), false)
end

-- ---------------------------------------------------------------- branches

T["branches: d compares a branch with the current one, since their merge base"] = function()
  H.write(root, "a.txt", { "a" })
  H.commit_all(root, "base")
  H.git(root, { "switch", "-q", "-c", "topic" })
  H.write(root, "t1.txt", { "t" })
  H.commit_all(root, "topic one")
  H.write(root, "t2.txt", { "t" })
  H.commit_all(root, "topic two")
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "m.txt", { "m" })
  H.commit_all(root, "main moves on")
  local v = open("gg.ui.git.branches.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  v.h:set_cursor(row_of(v, "  topic"))
  keys("dc")
  files_shown("2 commits on topic that main does not have")
  eq(shows("topic  compared with main"), true)
  eq(shows("t1.txt") and shows("t2.txt"), true)
  eq(shows("m.txt"), false)
  eq(win_with(" ▶ All 2 commits") ~= nil, true)
  keys("[c")
  files_shown("commit 2 of 2")
  eq(shows("t1.txt"), false)
  eq(shows("t2.txt"), true)
end

T["log: m marks a commit, m on another diffs the two"] = function()
  history()
  local v = open("gg.ui.git.log.view")
  H.wait_for(function()
    return v.data.status == "ready" and v.placed
  end)
  -- mark the older one first: the order on screen decides the sides
  v.h:set_cursor(row_of(v, " c2"))
  keys("dm")
  eq(notices[#notices].msg:find("Marked ", 1, true) ~= nil, true)
  eq(vim.startswith(lines(v.h:buf("main"))[row_of(v, " c2")], "▌"), true)
  -- the menu says what the key does here
  local function mark_label()
    keys("d")
    local first = actions_menu.offered()[1]
    keys("q")
    return first
  end
  eq(mark_label(), "m Unmark")
  v.h:set_cursor(row_of(v, " c4"))
  eq(mark_label(), "m Compare with " .. v.data.marked.short_sha)
  keys("dm")
  loaded("the selected commits")
  eq(shows("b.txt") and shows("c.txt") and shows("d.txt"), true)
  eq(shows("a.txt"), false)
  eq(v.data.marked, nil)
  -- m twice on one commit: unmarked
  keys("q")
  v.h:set_cursor(row_of(v, " c3"))
  keys("dmdm")
  eq(v.data.marked, nil)
end

T["branches: D compares a branch with one picked from a list"] = function()
  H.write(root, "a.txt", { "a" })
  H.commit_all(root, "base")
  H.git(root, { "tag", "v1" })
  H.git(root, { "switch", "-q", "-c", "topic" })
  H.write(root, "t.txt", { "t" })
  H.commit_all(root, "topic work")
  H.git(root, { "switch", "-q", "main" })
  H.write(root, "m.txt", { "m" })
  H.commit_all(root, "main moves on")
  local v = open("gg.ui.git.branches.view")
  H.wait_for(function()
    return v.data.status == "ready"
  end)
  local offered
  local confirm = require("gg.ui.components.confirm")
  local select = confirm.select
  confirm.select = function(items, _, cb)
    offered = vim.deepcopy(items)
    cb("v1")
  end
  v.h:set_cursor(row_of(v, "● main"))
  keys("dw")
  confirm.select = select
  eq(vim.tbl_contains(offered, "topic") and vim.tbl_contains(offered, "v1"), true)
  eq(vim.tbl_contains(offered, "main"), false)
  files_shown("main  compared with v1")
  eq(shows("m.txt"), true)
  eq(shows("t.txt"), false)
end

return T
