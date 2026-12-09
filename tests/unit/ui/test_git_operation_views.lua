-- An operation in progress in the git status, against real temporary
-- repositories: a merge, a cherry-pick and a revert that stopped, followed
-- with c / s / x and :GG continue|skip|abort.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local stack = require("gg.ui.components.stack")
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
      -- "first" on main; topic: "topic a", "topic x", "topic a again";
      -- main changes a.txt too, so a.txt conflicts with topic
      H.write(root, "a.txt", "a\n")
      H.commit_all(root, "first")
      H.git(root, { "switch", "-q", "-c", "topic" })
      H.write(root, "a.txt", "t1\n")
      H.commit_all(root, "topic a")
      H.write(root, "x.txt", "x\n")
      H.commit_all(root, "topic x")
      H.write(root, "a.txt", "t3\n")
      H.commit_all(root, "topic a again")
      H.git(root, { "switch", "-q", "main" })
      H.write(root, "a.txt", "m\n")
      H.commit_all(root, "main a")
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

local function wait_notice(pat)
  H.wait_for(function()
    return notice_with(pat) ~= nil
  end, 6000)
end

local function subjects()
  return vim.split(vim.trim((H.git(root, { "log", "--format=%s" }))), "\n", { plain = true })
end

local function sha(rev)
  return vim.trim((H.git(root, { "rev-parse", rev })))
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

local function status()
  s = stack.new()
  local view
  s:push(function(st)
    view = require("gg.ui.git.status.view").open({ stack = st, cfg = config.get(), root = root })
    return view.screen
  end)
  H.wait_for(function()
    return view.data.status ~= nil
  end)
  return view
end

local function reloaded(view, cond)
  H.wait_for(function()
    return not view.tasks.load and cond()
  end, 5000)
end

local function done()
  local gd = root .. "/.git/"
  return not (vim.uv.fs_stat(gd .. "MERGE_HEAD") or vim.uv.fs_stat(gd .. "CHERRY_PICK_HEAD") or vim.uv.fs_stat(gd .. "REVERT_HEAD")
    or vim.uv.fs_stat(gd .. "sequencer"))
end

T["merge: its section, nothing to skip, c commits it once resolved"] = function()
  H.git(root, { "merge", "topic" }, { ok = true })
  local v = status()
  eq(has(v, "Merging topic into main 3 commits"), true)
  eq(has(v, "● "), true)
  eq(row_of(v, "topic a again") < row_of(v, "Conflicts"), true)
  eq(has(v, "conflict · 1 file"), true)
  eq(lines(v.h.header_float.buf)[2]:find("· merging", 1, true) ~= nil, true)
  on(v, "Merging topic")
  eq(footer(v):find("[c] Commit the merge • [x] Abort", 1, true) ~= nil, true)
  eq(footer(v):find("Skip", 1, true), nil)
  keys("s")
  eq(notice_with("A merge has nothing to skip · [x] aborts it") ~= nil, true)
  keys("c")
  eq(notice_with("Resolve 1 conflicted file first") ~= nil, true)
  -- no rebase while it is in progress
  on(v, "main a")
  keys("r")
  wait_notice("A merge is in progress · [c] continue or [x] abort it in the status")
  -- resolve, stage, commit
  H.write(root, "a.txt", "resolved\n")
  on(v, "UU  a.txt")
  keys("s")
  reloaded(v, function()
    return not has(v, "Conflicts") and has(v, "ready to commit")
  end)
  keys("c")
  wait_notice("Merge committed")
  eq(done(), true)
  reloaded(v, function()
    return not has(v, "Merging")
  end)
  eq(subjects()[1], "Merge branch 'topic'")
end

T["cherry-pick: a series in the status; x aborts it"] = function()
  local before = sha("HEAD")
  H.git(root, { "cherry-pick", "topic~1", "topic~2", "topic" }, { ok = true })
  local v = status()
  eq(has(v, "Cherry-picking onto main 2/3"), true)
  eq(has(v, "▶ "), true)
  eq(has(v, "○ "), true)
  eq(lines(v.h.header_float.buf)[2]:find("· cherry-picking 2/3", 1, true) ~= nil, true)
  on(v, "Cherry-picking")
  eq(footer(v):find("[c] Continue • [s] Skip • [x] Abort", 1, true) ~= nil, true)
  answer("y")
  keys("x")
  wait_notice("Cherry-pick aborted")
  eq(done(), true)
  eq(sha("HEAD"), before)
  reloaded(v, function()
    return not has(v, "Cherry-picking")
  end)
end

T["cherry-pick: c goes on to the next stop, s skips it"] = function()
  H.git(root, { "cherry-pick", "topic~1", "topic~2", "topic" }, { ok = true })
  local v = status()
  H.write(root, "a.txt", "resolved\n")
  H.git(root, { "add", "a.txt" })
  v:load()
  reloaded(v, function()
    return not has(v, "Conflicts")
  end)
  keys("c")
  wait_notice("Conflict in")
  eq(notice_with("topic a again") ~= nil, true)
  reloaded(v, function()
    return has(v, "Cherry-picking onto main 3/3")
  end)
  on(v, "▶ ")
  answer("y")
  keys("s")
  wait_notice("Cherry-pick finished")
  eq(done(), true)
  eq(subjects(), { "topic a", "topic x", "main a", "first" })
end

T[":GG continue|skip|abort follow a revert; nothing in progress says so"] = function()
  local gg = require("gg.ui.git")
  vim.cmd("cd " .. vim.fn.fnameescape(root))
  gg.command({ "skip" })
  wait_notice("Nothing in progress")
  H.git(root, { "switch", "-q", "topic" })
  H.git(root, { "revert", "--no-edit", "HEAD~2" }, { ok = true })
  gg.command({ "continue" })
  wait_notice("Resolve 1 conflicted file first")
  H.write(root, "a.txt", "a\n")
  H.git(root, { "add", "a.txt" })
  gg.command({ "continue" })
  wait_notice("Revert finished")
  eq(subjects()[1], 'Revert "topic a"')
  -- an alias under :GG rebase
  H.git(root, { "revert", "--no-edit", "HEAD~1" }, { ok = true })
  answer("y")
  gg.command({ "rebase", "abort" })
  wait_notice("Revert aborted")
  eq(done(), true)
  eq(subjects()[1], 'Revert "topic a"')
  eq(vim.tbl_contains(gg.complete("", "GG "), "continue"), true)
  vim.cmd("cd -")
end

return T
