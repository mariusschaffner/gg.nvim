-- Minimal init for the headless test run (`make test`).
-- Puts the repository and the pinned mini.nvim checkout on the runtimepath.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
root = root:gsub("\\", "/")

vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:prepend(root .. "/deps/mini.nvim")
package.path = table.concat({ root .. "/?.lua", root .. "/?/init.lua", package.path }, ";")

vim.o.swapfile = false
vim.o.shadafile = "NONE"

require("mini.test").setup()

-- Closing the UI asks "Close gg?" (`confirm_close`); headless, nobody
-- answers, so the tests that close it answer yes. A test that stubs
-- `vim.ui.input` itself sees the question too.
local input = vim.ui.input
vim.ui.input = function(opts, on_confirm)
  if opts and opts.prompt == "Close gg? [y/N]: " then
    return on_confirm("y")
  end
  return input(opts, on_confirm)
end
