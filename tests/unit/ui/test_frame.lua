-- gg in an ordinary window: its boxes live in a named window that can be left,
-- split beside, `:edit`ed over and come back to; against real temporary
-- repositories and the fake GitLab.
local D = require("tests.support.mr_data")
local H = require("tests.helpers")
local config = require("gg.ui.config")
local frame = require("gg.ui.components.frame")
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
      config.setup({ window = "tab" })
      root = H.git_repo()
      for i = 1, 3 do
        H.write(root, "a.txt", { tostring(i) })
        H.write(root, "b.txt", { "b" })
        H.commit_all(root, "c" .. i)
      end
      vim.cmd.edit(vim.fn.fnameescape(root .. "/a.txt"))
    end,
    post_case = function()
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        local at = vim.api.nvim_buf_is_valid(b) and frame.find(vim.api.nvim_buf_get_name(b))
        if at then
          at.on.closed()
        end
      end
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

local function is_float(w)
  return vim.api.nvim_win_get_config(w).relative ~= ""
end

local function wins(floats)
  return vim.tbl_filter(function(w)
    return is_float(w) == floats and not (floats and vim.api.nvim_win_get_config(w).hide)
  end, vim.api.nvim_tabpage_list_wins(0))
end

-- the name of the buffer in the current window, without its directory
local function here()
  return vim.fs.basename(vim.api.nvim_buf_get_name(0))
end

local function text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf or 0, 0, -1, false), "\n")
end

local function settle()
  H.flush(30)
end

-- run `:GG <args>` and wait for the screen; its frame and view
local function open(args, mods, name)
  gitui.command(args, mods)
  local f
  H.wait_for(function()
    f = frame.find("gg://" .. root .. "//" .. name)
    return f ~= nil and f.owner ~= nil and f:visible() and vim.w.gg_frame == f.name and is_float(0)
  end)
  local v = f.owner
  H.wait_for(function()
    return v.data.status ~= "loading" and v.data.status ~= nil and (name ~= "log/HEAD" or v.placed)
  end)
  settle()
  return v, f
end

local function open_log(mods)
  return open({ "log" }, mods, "log/HEAD")
end

-- every box is inside the frame's window
local function inside(f)
  local a = f:area()
  for _, w in ipairs(wins(true)) do
    local c = vim.api.nvim_win_get_config(w)
    if c.row < a.row or c.col < a.col or c.row + c.height + 2 > a.row + a.lines or c.col + c.width + 2 > a.col + a.columns then
      return ("%d,%d %dx%d in %s"):format(c.row, c.col, c.height, c.width, vim.inspect(a):gsub("%s+", " "))
    end
  end
  return true
end

T["options: where gg opens; modifiers win"] = function()
  config.setup()
  eq(config.get().window, "float") -- (what the tests start from)
  local ok, err = require("gg.ui").setup({ window = "left" })
  eq({ ok, err.details.key }, { false, "window" })
  ok, err = require("gg.ui").setup({ git = { log_window = "left" } })
  eq({ ok, err.details.key }, { false, "git.log_window" })
  eq(frame.place_of(nil), nil)
  eq(frame.place_of({ vertical = false, horizontal = false, tab = -1, split = "" }), nil)
  eq(frame.place_of({ vertical = true, tab = -1, split = "botright" }).split, "botright")
end

T["a tab of its own, with the boxes in it; q gives it back"] = function()
  local v, f = open_log()
  eq({ vim.fn.tabpagenr("$"), #wins(false), #wins(true) }, { 2, 1, 2 })
  eq(vim.api.nvim_buf_get_name(f.buf), "gg://" .. root .. "//log/HEAD")
  eq(inside(f), true)
  eq(text():find("c3", 1, true) ~= nil and text():find("c1", 1, true) ~= nil, true)
  eq(v:commit().subject, "c3")
  -- the other tab knows nothing of it
  vim.cmd("tabfirst")
  eq({ here(), #wins(true), v.h.scope.suspended }, { "a.txt", 0, true })
  vim.cmd("tabnext")
  settle()
  eq({ #wins(true), v.h.scope.suspended, vim.api.nvim_get_current_buf() }, { 2, false, v.h:buf("main") })
  keys("q")
  eq({ vim.fn.tabpagenr("$"), here(), #wins(true) }, { 1, "a.txt", 0 })
  eq({ v.h.closed, frame.find(f.name), vim.api.nvim_buf_is_valid(f.buf) }, { true, nil, false })
end

T["beside a file: the boxes stay in their half and follow its size"] = function()
  local v, f = open_log({ vertical = true })
  eq({ #wins(false), inside(f) }, { 2, true })
  local width = v.h:content_width()
  eq(width < 75, true)
  vim.api.nvim_win_set_width(f.win, 100)
  -- (the event comes from the main loop, which a test does not run)
  vim.api.nvim_exec_autocmds("WinResized", {})
  settle()
  eq({ v.h:content_width() > width, inside(f) }, { true, true })
  -- a window opened above moves it down
  vim.cmd("topleft 5split")
  settle()
  eq({ f:area().row >= 5, inside(f) }, { true, true })
  vim.o.columns = 120
  settle()
  eq(inside(f), true)
end

T["the focus comes and goes: <C-w> keys, and from outside into the boxes"] = function()
  local v, f = open_log({ vertical = true, split = "belowright" })
  local box = vim.api.nvim_get_current_win()
  local file = vim.tbl_filter(function(w)
    return w ~= f.win
  end, wins(false))[1]
  keys("<C-w>h")
  settle()
  -- the file has the focus, and gg stays
  eq({ vim.api.nvim_get_current_win(), v.h.closed, #wins(true) }, { file, false, 2 })
  vim.cmd("wincmd l")
  settle()
  eq(vim.api.nvim_get_current_win(), box)
  keys("<C-w>w")
  settle()
  eq(vim.api.nvim_get_current_win(), file)
  vim.cmd("wincmd w")
  settle()
  eq(vim.api.nvim_get_current_win(), box)
  -- nowhere to go: still in the box
  keys("<C-w>j")
  settle()
  eq(vim.api.nvim_get_current_win(), box)
  keys("<C-w>o")
  settle()
  eq({ #wins(false), #wins(true), vim.api.nvim_get_current_win() }, { 1, 2, box })
end

T["one place at a time: a split of it gets the file from before"] = function()
  local v, f = open_log({ vertical = true })
  local box = vim.api.nvim_get_current_win()
  keys("<C-w>v")
  settle()
  eq({ #wins(false), here() }, { 3, "a.txt" })
  vim.api.nvim_set_current_win(box)
  vim.cmd("split")
  settle()
  eq({ #wins(false), here(), inside(f), v.h.closed }, { 4, "a.txt", true, false })
  -- `:split <file>` is what it says
  vim.api.nvim_set_current_win(box)
  vim.cmd("split " .. vim.fn.fnameescape(root .. "/b.txt"))
  settle()
  eq({ here(), v.h.closed }, { "b.txt", false })
end

T[":edit takes its place, <C-o> brings it back"] = function()
  local v, f = open_log()
  v.h:set_cursor(vim.api.nvim_win_get_cursor(0)[1] + 1)
  eq(v:commit().subject, "c2")
  vim.cmd.edit(vim.fn.fnameescape(root .. "/b.txt"))
  settle()
  eq({ here(), vim.api.nvim_get_current_win(), #wins(true) }, { "b.txt", f.win, 0 })
  eq({ v.h.closed, v.h.scope.suspended, f:visible() }, { false, true, false })
  keys("<C-o>")
  H.wait_for(function()
    return #wins(true) == 2
  end)
  settle()
  eq({ v.h.scope.suspended, v:commit().subject, inside(f) }, { false, "c2", true })
  -- and again, from the status' and the log's own key for it
  require("gg.ui.git.act").edit_file(v.ctx.stack, root, "b.txt", 1)
  settle()
  eq({ here(), #wins(true) }, { "b.txt", 0 })
  keys("<C-o>")
  H.wait_for(function()
    return #wins(true) == 2
  end)
  keys("q")
  eq(vim.fn.tabpagenr("$"), 1)
end

T["a file in its place has the user's window options, and its filetype's"] = function()
  local number = vim.go.number
  vim.go.number = true
  vim.cmd("filetype plugin on")
  local id = vim.api.nvim_create_autocmd("FileType", { pattern = "ggtest", command = "setlocal spell" })
  vim.filetype.add({ extension = { ggtest = "ggtest" } })
  H.write(root, "x.ggtest", { "x" })
  open_log()
  vim.cmd.edit(vim.fn.fnameescape(root .. "/x.ggtest"))
  settle()
  eq({ here(), vim.wo.number, vim.wo.spell, vim.wo.fillchars:find("eob: ", 1, true) }, { "x.ggtest", true, true, nil })
  vim.api.nvim_del_autocmd(id)
  vim.go.number = number
end

T["<C-o> in it: the screen below, then what the window showed before"] = function()
  local v, f = open_log({ vertical = true })
  local stack = v.ctx.stack
  keys("<CR>")
  H.wait_for(function()
    return stack:depth() == 2
  end)
  settle()
  eq(inside(f), true)
  keys("<C-o>")
  settle()
  eq({ stack:depth(), #wins(true) }, { 1, 2 })
  keys("<C-o>")
  settle()
  eq({ here(), f:visible(), v.h.closed }, { "a.txt", false, false })
  vim.cmd('execute "normal! 1\\<C-i>"')
  settle()
  eq({ f:visible(), #wins(true) }, { true, 2 })
end

T["the same screen is not opened twice; :GG in it is about its repository"] = function()
  local v, f = open_log()
  vim.cmd("tabfirst")
  gitui.command({ "log" })
  H.wait_for(function()
    return vim.api.nvim_get_current_tabpage() == f.tab
  end)
  settle()
  eq({ vim.fn.tabpagenr("$"), frame.find(f.name) == f, vim.api.nvim_get_current_buf() }, { 2, true, v.h:buf("main") })
  local got
  gitui.resolve(nil, function(r)
    got = r
  end)
  H.wait_for(function()
    return got ~= nil
  end)
  eq(got, root)
  -- with a file in its place it comes back
  vim.cmd.edit(vim.fn.fnameescape(root .. "/b.txt"))
  settle()
  gitui.command({ "log" })
  H.wait_for(function()
    return f:visible() and #wins(true) == 2
  end)
  -- another log is another window
  open({ "log", "--all" }, nil, "log/--all")
  eq(vim.fn.tabpagenr("$"), 3)
end

T["closing its window, in any way, is the end of it"] = function()
  for _, how in ipairs({
    function()
      vim.cmd("close") -- the box with the focus
    end,
    function(f)
      vim.api.nvim_win_close(f.win, true)
    end,
    function(f)
      vim.cmd("bdelete " .. f.buf)
    end,
    function()
      keys("<C-w>c")
    end,
    function()
      keys("Q")
    end,
  }) do
    local v, f = open_log({ vertical = true })
    how(f)
    H.wait_for(function()
      return v.h.closed and f.closed
    end)
    settle()
    eq({ #wins(false), #wins(true), here(), frame.find(f.name) }, { 1, 0, "a.txt", nil })
  end
  -- the tab with it
  local v = open_log()
  vim.cmd("tabclose")
  H.wait_for(function()
    return v.h.closed
  end)
  eq({ vim.fn.tabpagenr("$"), #wins(true) }, { 1, 0 })
end

T["the current window: q brings the file back"] = function()
  config.setup({ window = "current" })
  local _, f = open({ "status" }, nil, "status")
  eq({ vim.fn.tabpagenr("$"), #wins(false), inside(f) }, { 1, 1, true })
  keys("q")
  settle()
  eq({ here(), #wins(false), #wins(true) }, { "a.txt", 1, 0 })
end

T["git.log_window: the log somewhere else than the rest"] = function()
  config.setup({ window = "tab", git = { log_window = "vsplit" } })
  open_log()
  eq({ vim.fn.tabpagenr("$"), #wins(false) }, { 1, 2 })
end

T["entered again after a commit: the new one is there, the cursor stays"] = function()
  local v = open_log({ vertical = true })
  v.h:set_cursor(vim.api.nvim_win_get_cursor(0)[1] + 1)
  eq(v:commit().subject, "c2")
  keys("<C-w>w")
  settle()
  eq(here(), "a.txt")
  H.write(root, "a.txt", { "4" })
  H.commit_all(root, "c4")
  vim.cmd("wincmd w")
  H.wait_for(function()
    return text(v.h:buf("main")):find("c4", 1, true) ~= nil and v.placed
  end)
  eq(v:commit().subject, "c2")
end

T["menus, the help and popups open in it and come back to it"] = function()
  local menu = require("gg.ui.components.menu")
  local v = open_log({ vertical = true })
  local box = vim.api.nvim_get_current_win()
  keys("r")
  eq(menu.current().title, "Rebase")
  keys("<Esc>?")
  eq(menu.current().title, "Help · log")
  keys("<Esc>")
  settle()
  eq({ menu.current(), vim.api.nvim_get_current_win(), v.h.closed }, { nil, box, false })
end

T["the GitLab tables and a detail view: in one window, with the sidebar"] = function()
  local fake = H.fake()
  fake:add(D.all())
  local v = require("gg.ui.merge_requests.view").open({ host = D.HOST, project = D.PROJECT })
  local f = v.shell.stack.frame
  H.wait_for(function()
    return v.status == "ready" and v.selected_id ~= nil
  end)
  settle()
  eq({ vim.fn.tabpagenr("$"), #wins(true), inside(f) }, { 2, 2, true })
  -- filter and back
  keys("/")
  settle()
  eq(vim.api.nvim_get_current_win(), v.filter_float.win)
  vim.cmd("stopinsert")
  v.shell:focus_table()
  -- elsewhere and back: on the table again
  vim.cmd("tabfirst")
  vim.cmd("tabnext")
  settle()
  eq(vim.api.nvim_get_current_win(), v.table_float.win)
  keys("<CR>")
  H.wait_for(function()
    return v.shell.stack:depth() == 2
  end)
  settle()
  local top = v.shell.stack:top()
  eq({ top.group.members.sidebar ~= nil, inside(f) }, { true, true })
  -- opened while the user is in another tab: its boxes are still in this one
  vim.cmd("tabfirst")
  vim.o.columns = 90 -- no room for the sidebar
  settle()
  vim.o.columns = 140
  settle()
  eq(#wins(true), 0)
  vim.cmd("tabnext")
  settle()
  eq({ top.group.members.sidebar ~= nil, inside(f) }, { true, true })
  keys("q")
  settle()
  eq({ v.shell.stack:depth(), vim.api.nvim_get_current_win() }, { 1, v.table_float.win })
  -- the same project again: the same window
  eq(require("gg.ui.merge_requests.view").open({ host = D.HOST, project = D.PROJECT }) == v, true)
  keys("q")
  settle()
  eq({ v.closed, vim.fn.tabpagenr("$") }, { true, 1 })
end

T["a screen that opens later brings gg back first"] = function()
  local v, f = open_log()
  vim.cmd.edit(vim.fn.fnameescape(root .. "/b.txt"))
  settle()
  vim.cmd("tabfirst")
  gitui.branches({ stack = v.ctx.stack, cfg = config.get(), root = root })
  settle()
  eq({ vim.api.nvim_get_current_tabpage(), f:visible(), v.ctx.stack:depth(), inside(f) }, { f.tab, true, 2, true })
end

return T
