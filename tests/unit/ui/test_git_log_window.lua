-- The log in an ordinary window: `git.log_window`, `:tab GG log`; splits,
-- `:edit` and `<C-o>`, the screens over it, what `q` and `:bdelete` do;
-- against real temporary repositories.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local gitui = require("gg.ui.git")
local log = require("gg.ui.git.log.view")
local eq = MiniTest.expect.equality

local root
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify, enter = log.ENTER_MS }
      vim.o.columns, vim.o.lines = 140, 40
      vim.notify = function() end
      log.ENTER_MS = 5
      root = H.git_repo()
      for i = 1, 3 do
        H.write(root, "a.txt", { tostring(i) })
        H.commit_all(root, "c" .. i)
      end
      vim.cmd.edit(vim.fn.fnameescape(root .. "/a.txt"))
    end,
    post_case = function()
      pcall(vim.cmd, "silent! tabonly! | silent! only!")
      vim.cmd("silent! %bwipeout!")
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      vim.notify, log.ENTER_MS = saved.notify, saved.enter
      H.rmrf(root)
      config.setup()
    end,
  },
})

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf or 0, 0, -1, false), "\n")
end

local function floats()
  return #vim.tbl_filter(function(w)
    return vim.api.nvim_win_get_config(w).relative ~= ""
  end, vim.api.nvim_list_wins())
end

-- run `:GG log` and wait for its window
local function open(mods, args)
  gitui.command(vim.list_extend({ "log" }, args or {}), mods)
  local v
  H.wait_for(function()
    v = log.find_window(root, gitui.log_opts(root, args or {}, root .. "/a.txt"))
    return v ~= nil and v.data.status == "ready" and v.placed and vim.api.nvim_get_current_buf() == v.h.group.buf
  end)
  H.flush(30) -- the look at the branch after entering
  return v
end

T["the option is checked; the default stays over the editor"] = function()
  eq(config.get().git.log_window, "float")
  local ok, err = require("gg.ui").setup({ git = { log_window = "left" } })
  eq(ok, false)
  eq(err.details.key, "git.log_window")
  eq(gitui.place_of(nil), nil)
  eq(gitui.place_of({ vertical = false, horizontal = false, tab = -1, split = "" }), nil)
  gitui.command({ "log" }, { vertical = false, tab = -1, split = "" })
  H.wait_for(function()
    return floats() > 0
  end)
  eq(vim.fn.winnr("$") >= 1, true)
  eq(log.find_window(root, {}), nil)
  keys("q")
  eq(floats(), 0)
end

T["a split: the log, its title above and its keys below"] = function()
  config.setup({ git = { log_window = "split" } })
  local v = open()
  local win = vim.api.nvim_get_current_win()
  eq({ floats(), #vim.api.nvim_tabpage_list_wins(0) }, { 0, 2 })
  eq(vim.api.nvim_buf_get_name(0), "gg://" .. root .. "//log/HEAD")
  eq({ vim.bo.buftype, vim.bo.modifiable, vim.bo.filetype }, { "nofile", false, "gg_ui_detail_git_log" })
  eq(text():find("c3", 1, true) ~= nil and text():find("c1", 1, true) ~= nil, true)
  eq(vim.wo[win].winbar:find("log", 1, true) ~= nil, true)
  eq(vim.wo[win].statusline:find("Diff", 1, true) ~= nil, true)
  -- the cursor is on the newest commit
  eq(v:commit().subject, "c3")
  -- the file's window has its own options
  local other = vim.fn.win_getid(vim.fn.winnr("#"))
  eq({ vim.wo[other].winbar, vim.wo[other].statusline }, { "", vim.go.statusline })
  keys("q")
  eq({ #vim.api.nvim_tabpage_list_wins(0), vim.fs.basename(vim.api.nvim_buf_get_name(0)) }, { 1, "a.txt" })
  eq({ v.h.closed, v.h.scope.closed, log.find_window(root, {}) }, { true, true, nil })
end

T["modifiers say where: a tab, a vertical split; the same log is not opened twice"] = function()
  local v = open({ tab = 1 })
  eq({ vim.fn.tabpagenr("$"), vim.fn.winnr("$") }, { 2, 1 })
  local buf = vim.api.nvim_get_current_buf()
  -- another log is another buffer
  local all = open({ vertical = true }, { "--all" })
  eq(vim.fn.winnr("$"), 2)
  eq(vim.api.nvim_buf_get_name(0), "gg://" .. root .. "//log/--all")
  eq(all ~= v, true)
  keys("q")
  eq(vim.fn.winnr("$"), 1)
  -- in another tab page the buffer is shown again
  vim.cmd("tabfirst")
  open({ tab = 1 })
  eq({ vim.api.nvim_get_current_buf(), log.find_window(root, {}) == v }, { buf, true })
  -- q: every window opened for it is gone, the file's tab is left
  keys("q")
  eq({ vim.fn.tabpagenr("$"), vim.fs.basename(vim.api.nvim_buf_get_name(0)) }, { 1, "a.txt" })
end

T["the current window: q brings the file back; :edit and <C-o> work"] = function()
  config.setup({ git = { log_window = "current" } })
  H.write(root, "b.txt", { "b" })
  local v = open()
  local buf = vim.api.nvim_get_current_buf()
  eq(vim.fn.winnr("$"), 1)
  v.h:set_cursor(vim.api.nvim_win_get_cursor(0)[1] + 1)
  local at = vim.api.nvim_win_get_cursor(0)[1]
  vim.cmd.edit(vim.fn.fnameescape(root .. "/b.txt"))
  -- not shown anywhere: it rests, and the file's window is an ordinary one
  eq({ v.h.scope.suspended, v.h.closed, vim.wo.winbar }, { true, false, "" })
  keys("<C-o>")
  eq(vim.api.nvim_get_current_buf(), buf)
  eq({ v.h.scope.suspended, vim.api.nvim_win_get_cursor(0)[1] }, { false, at })
  eq(vim.wo.winbar ~= "", true)
  keys("q")
  eq(vim.fs.basename(vim.api.nvim_buf_get_name(0)), "a.txt")
  eq(vim.api.nvim_buf_is_valid(buf), false)
end

T["the diff opens over it and closes without it"] = function()
  local v = open({ vertical = true })
  local win = vim.api.nvim_get_current_win()
  local function diff()
    keys("<CR>")
    H.wait_for(function()
      return floats() > 0 and v.ctx.stack:depth() == 2
    end)
    eq(v.h.scope.suspended, true)
  end
  diff()
  keys("q") -- back
  eq({ floats(), vim.api.nvim_get_current_win(), v.h.scope.suspended }, { 0, win, false })
  diff()
  keys("Q") -- "close all": the screens, not the user's window
  eq({ floats(), vim.api.nvim_get_current_win(), v.h.closed }, { 0, win, false })
  diff()
  -- the user goes to another window: the diff closes, the log stays
  local other = vim.tbl_filter(function(w)
    return w ~= win and vim.api.nvim_win_get_config(w).relative == ""
  end, vim.api.nvim_tabpage_list_wins(0))[1]
  vim.api.nvim_set_current_win(other)
  H.wait_for(function()
    return floats() == 0
  end)
  H.flush()
  eq({ vim.api.nvim_get_current_win(), v.h.closed, v.ctx.stack:depth(), v.h.scope.suspended }, { other, false, 1, false })
end

T["q and Q do not ask \"Close gg?\": it is the user's window"] = function()
  local asked = 0
  local real = vim.ui.input
  vim.ui.input = function(_, cb)
    asked = asked + 1
    cb("n")
  end
  local v = open({ vertical = true })
  keys("<CR>")
  H.wait_for(function()
    return floats() > 0 and v.ctx.stack:depth() == 2
  end)
  keys("Q")
  eq({ floats(), v.h.closed }, { 0, false })
  keys("q")
  vim.ui.input = real
  eq({ v.h.closed, asked }, { true, 0 })
end

T["split by the user: both show it; the width follows the window"] = function()
  local v = open({ tab = 1 })
  local wide = v.h:content_width()
  vim.cmd("vsplit")
  H.flush(30)
  eq(#vim.fn.win_findbuf(v.h.group.buf), 2)
  eq(v.h:content_width() < wide, true)
  vim.cmd("close")
  eq(v.h.closed, false)
  eq(text():find("c3", 1, true) ~= nil, true)
end

T["entered again after a commit: the new one is there, the cursor stays"] = function()
  local v = open({ split = "belowright" })
  v.h:set_cursor(vim.api.nvim_win_get_cursor(0)[1] + 1)
  eq(v:commit().subject, "c2")
  vim.cmd("wincmd p")
  H.write(root, "a.txt", { "4" })
  H.commit_all(root, "c4")
  vim.cmd("wincmd p")
  H.wait_for(function()
    return text(v.h.group.buf):find("c4", 1, true) ~= nil and v.placed
  end)
  eq(v:commit().subject, "c2")
end

T[":bdelete ends it"] = function()
  local v = open({ split = "belowright" })
  vim.cmd("bdelete")
  H.wait_for(function()
    return v.h.closed
  end)
  eq({ v.h.scope.closed, log.find_window(root, {}) }, { true, nil })
end

T[":GG in its window is about the log's repository"] = function()
  open({ split = "belowright" })
  local got
  gitui.resolve(nil, function(r)
    got = r
  end)
  H.wait_for(function()
    return got ~= nil
  end)
  eq(got, root)
end

return T
