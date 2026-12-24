-- The UI's entry points (gg.ui); the client layers define no commands.
--   :GG [subcommand]   the local repository: status (default), log, branches,
--                      blame, diff, commit, fetch, pull, push, stash; and
--                      `gitlab [project]` for the GitLab picker, `dashboard`
--                      for the projects of a folder
--   :Gitlab [project]  the GitLab picker: issues, <Tab> for merge requests,
--                      pipelines and artifacts; outside a repository the
--                      dashboard
--   git signs          in the sign column of every file in a repository
--                      (`signs` in `require("gg.ui").setup()`)
-- Both open in a tab page of their own (option `window`), or where a modifier
-- says: `:vertical GG`, `:botright GG log`, `:tab Gitlab`.
-- Nothing else is loaded until a command runs; the signs load with the
-- first file read.
if vim.g.loaded_gg_ui then
  return
end
vim.g.loaded_gg_ui = true

vim.api.nvim_create_user_command("GG", function(cmd)
  require("gg.ui.git").command(cmd.fargs, cmd.smods)
end, {
  nargs = "*",
  complete = function(arglead, cmdline)
    return require("gg.ui.git").complete(arglead, cmdline)
  end,
  desc = "gg: git status of the current repository; :GG log|branches|blame|diff|commit|fetch|pull|push|stash|gitlab|dashboard",
})

vim.api.nvim_create_user_command("Gitlab", function(cmd)
  require("gg.ui").open({ project = cmd.args ~= "" and cmd.args or nil, place = require("gg.ui.components.frame").place_of(cmd.smods) })
end, {
  nargs = "?",
  desc = "GitLab issues, merge requests, pipelines and artifacts picker: [host/]group/project, default: the git remote; outside a repository the dashboard",
})

-- git signs: attach every file when it is read, written (a new file) or renamed
local signs_group = vim.api.nvim_create_augroup("gg.ui.git.signs", { clear = true })
vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost", "BufFilePost" }, {
  group = signs_group,
  callback = function(ev)
    require("gg.ui.git.signs").attach(ev.buf)
  end,
})
-- loaded late (a plugin manager): the files already open
if vim.v.vim_did_enter == 1 then
  vim.schedule(function()
    require("gg.ui.git.signs").attach_all()
  end)
end
