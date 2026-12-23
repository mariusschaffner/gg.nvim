--- Follow a buffer's 'modified' flag on every Neovim version: the event
--- `BufModifiedSet`, or `OptionSet` where Neovim no longer has it.
local M = {}

--- Call `cb` after the 'modified' value of `buf` changed.
---@param group integer the autocommand group
---@param buf integer
---@param cb fun()
---@return integer id for `nvim_del_autocmd`: the autocommand is not always
---  buffer-local, so clearing the buffer's autocommands can leave it behind
function M.watch(group, buf, cb)
  if vim.fn.exists("##BufModifiedSet") == 1 then
    return vim.api.nvim_create_autocmd("BufModifiedSet", {
      group = group,
      buffer = buf,
      callback = function()
        cb()
      end,
    })
  end
  -- OptionSet matches the option's name and has no `<abuf>`: the buffer is
  -- the current one while it runs
  return vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "modified",
    callback = function()
      if vim.api.nvim_get_current_buf() == buf then
        cb()
      end
    end,
  })
end

return M
