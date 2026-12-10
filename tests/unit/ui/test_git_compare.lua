-- Comparing commits: the ends of a selection (pure) and `<CR>` on commits
-- selected in visual mode in the log and the status, against real
-- temporary repositories.
local H = require("tests.helpers")
local compare = require("gg.ui.git.compare")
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

-- every line shown in the current tab page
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

return T
