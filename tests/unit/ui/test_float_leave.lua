-- A file opened while a screen has the focus (`:edit`, `<C-o>`) must not end
-- up inside its floats: the screens close and the file is shown in the
-- ordinary window under them, looking like any other.
local D = require("tests.support.mr_data")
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
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify }
      vim.o.columns, vim.o.lines = 140, 40
      vim.notify = function() end
      root = H.git_repo()
      for i = 1, 2 do
        H.write(root, "a.txt", { tostring(i) })
        H.write(root, "b.txt", { "one", "two " .. i, "three" })
        H.commit_all(root, "c" .. i)
      end
      vim.o.number, vim.o.signcolumn = true, "yes"
      vim.cmd.edit(vim.fn.fnameescape(root .. "/a.txt"))
    end,
    post_case = function()
      pcall(vim.cmd, "silent! tabonly! | silent! only!")
      vim.cmd("silent! %bwipeout!")
      vim.cmd("set number& signcolumn&")
      vim.o.columns, vim.o.lines, vim.notify = saved.columns, saved.lines, saved.notify
      H.rmrf(root)
      config.setup()
    end,
  },
})

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function floats()
  return #vim.tbl_filter(function(w)
    return vim.api.nvim_win_get_config(w).relative ~= ""
  end, vim.api.nvim_list_wins())
end

local function edit(name, args)
  vim.cmd(("edit %s %s"):format(args or "", vim.fn.fnameescape(root .. "/" .. name)))
end

-- `name` is in the ordinary window `win`, and nothing is left of the floats
local function shown(name, win)
  H.wait_for(function()
    return floats() == 0
  end)
  H.flush()
  eq({ vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.api.nvim_get_current_win() }, { name, win })
  eq({ vim.wo.number, vim.wo.signcolumn, vim.wo.wrap, vim.wo.winhighlight, vim.wo.winbar }, { true, "yes", true, "", "" })
  eq(vim.api.nvim_win_get_config(0).relative, "")
end

local function open(args)
  gitui.command(args)
  H.wait_for(function()
    return floats() > 1
  end)
  H.flush(50)
end

T["the log and the status: the file goes to the window they started from"] = function()
  local win = vim.api.nvim_get_current_win()
  for _, args in ipairs({ { "log" }, { "status" }, { "branches" } }) do
    open(args)
    -- as the pipeline view does, after its windows are open
    vim.wo.foldtext, vim.wo.fillchars = "", "fold: ,eob: "
    edit("b.txt", "+2")
    shown("b.txt", win)
    eq(vim.api.nvim_win_get_cursor(0)[1], 2)
    eq({ vim.wo.foldtext, vim.wo.fillchars }, { vim.go.foldtext, vim.go.fillchars })
    edit("a.txt")
  end
end

T["a filetype's own window options stay"] = function()
  local id = vim.api.nvim_create_autocmd("BufReadPost", {
    pattern = "b.txt",
    callback = function()
      vim.opt_local.spell = true
    end,
  })
  open({ "log" })
  edit("b.txt")
  H.wait_for(function()
    return floats() == 0
  end)
  eq({ vim.wo.spell, vim.wo.number }, { true, true })
  vim.api.nvim_del_autocmd(id)
end

T["a diff over the log in a window: the file takes the log's place, <C-o> brings it back"] = function()
  gitui.command({ "log" }, { vertical = true })
  local v
  H.wait_for(function()
    v = log.find_window(root, {})
    return v ~= nil and v.data.status == "ready" and v.placed
  end)
  local win = vim.api.nvim_get_current_win()
  keys("<CR>")
  H.wait_for(function()
    return floats() > 1 and v.ctx.stack:depth() == 2
  end)
  H.flush(50)
  edit("b.txt")
  shown("b.txt", win)
  eq({ v.h.closed, v.ctx.stack:depth() }, { false, 1 })
  keys("<C-o>")
  H.wait_for(function()
    return vim.api.nvim_get_current_buf() == v.h.group.buf
  end)
  eq(vim.wo.winbar ~= "", true)
end

T["the picker"] = function()
  local win = vim.api.nvim_get_current_win()
  H.fake():add(D.all())
  local v = require("gg.ui.merge_requests.view").open({ host = D.HOST, project = D.PROJECT, config = config.get() })
  H.wait_for(function()
    return v.status == "ready"
  end)
  edit("b.txt")
  shown("b.txt", win)
  eq({ v.closed, v.scope.closed }, { true, true })
end

T["what the screens show themselves stays: tabs, the file in edit mode"] = function()
  local float = require("gg.ui.components.float")
  local f = float.open({ rect = { row = 1, col = 1, width = 20, height = 3 }, enter = true })
  eq(float.foreign(f.win), nil)
  local own = vim.api.nvim_create_buf(false, true)
  float.show(f.win, own, { wrap = false })
  eq({ float.foreign(f.win), vim.wo[f.win].wrap }, { nil, false })
  local other = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(f.win, other)
  eq(float.foreign(f.win), other)
  vim.api.nvim_win_close(f.win, true)
end

return T
