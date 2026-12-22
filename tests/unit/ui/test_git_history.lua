-- A file's history: `:GG log` words, the log of one file across renames,
-- its commits' diffs limited to the file and `[c` / `]c` stepping through
-- its changes, `l` in blame; against real temporary repositories.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local gitui = require("gg.ui.git")
local stack = require("gg.ui.components.stack")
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

local function screen_text()
  local out = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    vim.list_extend(out, lines(vim.api.nvim_win_get_buf(w)))
  end
  return table.concat(out, "\n")
end

local function shows(pat)
  return screen_text():find(pat, 1, true) ~= nil
end

local function open(module, opts)
  s = stack.new()
  local view
  s:push(function(st)
    view = require(module).open({ stack = st, cfg = config.get(), root = root }, opts)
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

-- a.txt: added, changed, renamed to b.txt, changed again; other.txt
-- changes in between
local function history()
  H.write(root, "a.txt", { "1" })
  H.write(root, "other.txt", { "o" })
  H.commit_all(root, "add a")
  H.write(root, "a.txt", { "1", "2" })
  H.write(root, "other.txt", { "o", "o2" })
  H.commit_all(root, "change a and other")
  H.git(root, { "mv", "a.txt", "b.txt" })
  H.commit_all(root, "rename a to b")
  H.write(root, "b.txt", { "1", "2", "3" })
  H.commit_all(root, "change b")
end

local function ready(v)
  H.wait_for(function()
    return v.data.status == "ready"
  end)
end

T[":GG log words: rev, --all, %, a path, --"] = function()
  H.write(root, "a.txt", { "1" })
  H.commit_all(root, "c")
  eq(gitui.log_opts(root, {}), {})
  eq(gitui.log_opts(root, { "main", "--all" }), { rev = "main", all = true })
  eq(gitui.log_opts(root, { "%" }, root .. "/a.txt"), { paths = { "a.txt" } })
  eq(gitui.log_opts(root, { "main", "./a.txt" }), { rev = "main", paths = { "a.txt" } })
  eq(gitui.log_opts(root, { "--", "gone.txt" }), { paths = { "gone.txt" } })
  local opts, why = gitui.log_opts(root, { "%" }, "/elsewhere/x.txt")
  eq({ opts, why }, { nil, "The current buffer is not a file of the repository" })
  opts, why = gitui.log_opts(root, { "one", "two" })
  eq({ opts, why }, { nil, "Not a revision or a file of the repository: two" })
end

T["history: the file's commits across the rename"] = function()
  history()
  local v = open("gg.ui.git.log.view", { paths = { "b.txt" } })
  ready(v)
  local c = lines(v.h:buf("main"))
  eq(#c, 5) -- a blank row, then the commits
  eq(c[2]:find("change b", 1, true) ~= nil, true)
  eq(c[3]:find("rename a to b +← a%.txt  Test User") ~= nil, true)
  eq(c[4]:find("change a and other", 1, true) ~= nil, true)
  eq(c[5]:find("add a", 1, true) ~= nil, true)
  eq(shows("its history, across renames"), true)
  local _, title = require("gg.ui.git.log.render").header(v.data, 80)
  eq(table.concat(vim.tbl_map(function(c)
    return c[1]
  end, title)):find("› history", 1, true) ~= nil, true)
end

T["history: no rebase, no every branch (git loses commits there)"] = function()
  history()
  local v = open("gg.ui.git.log.view", { paths = { "b.txt" } })
  ready(v)
  local descs = vim.tbl_map(function(x)
    return x.desc
  end, v:hints("commit"))
  eq(descs, { "Diff", "Select to compare", "Mark to compare", "By date" })
  keys("a")
  eq(notices[#notices].msg, "gg.ui: A file's history follows the current branch only")
  keys("r")
  eq(notices[#notices].msg, "gg.ui: Rebase from the full log: a file's history shows only the file's commits")
  -- the full log: rebase, every branch, no sha hint, no branches
  s:close()
  local full = vim.tbl_map(function(x)
    return x.desc
  end, open("gg.ui.git.log.view"):hints("commit"))
  eq(full, { "Diff", "Select to compare", "Mark to compare", "Rebase from here", "Fix up", "Reword", "Drop", "All branches", "By date" })
  -- `--all` with a file: no follow
  s:close()
  eq(open("gg.ui.git.log.view", { paths = { "b.txt" }, all = true }).data.follow, nil)
end

T["history: drawn as one line, the rows keep the real commits"] = function()
  local render = require("gg.ui.git.log.render")
  local function c(sha, parents)
    return { sha = sha, short_sha = sha, parents = parents, refs = {}, subject = sha, author = { name = "a" }, committed_at = 0 }
  end
  -- git does not rewrite parents with --follow: b's parent x is not listed
  local data = { root = "/r", follow = true, paths = { "f" }, status = "ready", now = 0, commits = { c("a", { "b" }), c("b", { "x" }), c("d", { "e" }) } }
  local commits = render.graph_input(data)
  eq(vim.tbl_map(function(x)
    return x.parents
  end, commits), { { "b" }, { "d" }, {} })
  local d = render.content(data, 80)
  eq(d.rows[2].commit.parents, { "x" })
  for _, l in ipairs(d.lines) do
    eq(l:find("╮", 1, true), nil)
  end
end

T["history: <CR> shows only the file; [c / ]c step through its changes"] = function()
  history()
  local v = open("gg.ui.git.log.view", { paths = { "b.txt" } })
  ready(v)
  v.h:set_cursor(row_of(v, "change a and other"))
  keys("<CR>")
  H.wait_for(function()
    return shows("change 2 of 4") and shows("+ 2")
  end)
  eq(shows("other.txt"), false)
  -- newer: the rename
  keys("]c")
  H.wait_for(function()
    return shows("change 3 of 4")
  end)
  eq(shows("← a.txt"), true)
  keys("]c")
  H.wait_for(function()
    return shows("change 4 of 4") and shows("+ 3")
  end)
  keys("]c")
  eq(notices[#notices].msg, "gg.ui: The file's latest change")
  -- back to the first one
  keys("[c[c[c")
  H.wait_for(function()
    return shows("change 1 of 4") and shows("+ 1")
  end)
  keys("[c")
  eq(notices[#notices].msg, "gg.ui: The file's first change")
  -- `y` copies the sha, without a hint
  local footers = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    for _, c in ipairs(vim.api.nvim_win_get_config(w).footer or {}) do
      table.insert(footers, c[1])
    end
  end
  eq(table.concat(footers):find("[[c] Older", 1, true) ~= nil, true)
  eq(table.concat(footers):find("Copy the sha", 1, true), nil)
end

T["history: l in the blame column opens the file's history"] = function()
  history()
  vim.cmd("only")
  vim.cmd.edit(vim.fn.fnameescape(root .. "/b.txt"))
  local v = require("gg.ui.git.blame.view").open({ root = root, path = "b.txt", cfg = config.get() })
  ready(v)
  vim.api.nvim_set_current_win(v.win)
  keys("l")
  H.wait_for(function()
    return shows("its history, across renames") and shows("add a")
  end)
  keys("Q")
  v:close()
  vim.cmd("only")
end

return T
