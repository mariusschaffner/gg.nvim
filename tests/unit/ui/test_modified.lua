-- Following a buffer's 'modified' flag, whichever event Neovim has for it.
local H = require("tests.helpers")
local modified = require("gg.ui.components.modified")
local eq = MiniTest.expect.equality

local group, bufs

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      group = vim.api.nvim_create_augroup("gg.test.modified", { clear = true })
      bufs = {}
      for i = 1, 2 do
        bufs[i] = vim.api.nvim_create_buf(true, false)
      end
    end,
    post_case = function()
      vim.api.nvim_del_augroup_by_id(group)
      for _, buf in ipairs(bufs) do
        vim.api.nvim_buf_delete(buf, { force = true })
      end
      H.reset()
    end,
  },
})

T["calls back for its own buffer only, until the autocommand is deleted"] = function()
  local calls = { 0, 0 }
  local ids = {}
  for i, buf in ipairs(bufs) do
    ids[i] = modified.watch(group, buf, function()
      calls[i] = calls[i] + 1
    end)
  end
  local function set(i, value)
    vim.api.nvim_buf_call(bufs[i], function()
      vim.bo.modified = value
      -- raised when Neovim redraws or waits for input: do it here
      if vim.fn.exists("##BufModifiedSet") == 1 then
        vim.api.nvim_exec_autocmds("BufModifiedSet", { buffer = bufs[i] })
      else
        vim.api.nvim_exec_autocmds("OptionSet", { pattern = "modified" })
      end
    end)
  end
  set(1, true)
  eq(calls[1] > 0, true)
  eq(calls[2], 0)
  vim.api.nvim_del_autocmd(ids[1])
  local before = calls[1]
  set(1, false)
  set(2, true)
  eq(calls[1], before)
  eq(calls[2] > 0, true)
  eq(#vim.api.nvim_get_autocmds({ group = group }), 1)
end

return T
