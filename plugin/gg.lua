-- The UI's entry points (gg.ui); the client layers define no commands.
--   :GG [subcommand]   the local repository: status (default), log, branches,
--                      blame, diff, commit, fetch, pull, push, stash; and
--                      `gitlab [project]` for the GitLab picker
--   :Gitlab [project]  the GitLab picker: issues, <Tab> for merge requests,
--                      pipelines and artifacts
-- Nothing is loaded until a command runs.
if vim.g.loaded_gg_ui then
  return
end
vim.g.loaded_gg_ui = true

vim.api.nvim_create_user_command("GG", function(cmd)
  require("gg.ui.git").command(cmd.fargs)
end, {
  nargs = "*",
  complete = function(arglead, cmdline)
    return require("gg.ui.git").complete(arglead, cmdline)
  end,
  desc = "gg: git status of the current repository; :GG log|branches|blame|diff|commit|fetch|pull|push|stash|gitlab",
})

vim.api.nvim_create_user_command("Gitlab", function(cmd)
  require("gg.ui").open({ project = cmd.args ~= "" and cmd.args or nil })
end, {
  nargs = "?",
  desc = "GitLab issues, merge requests, pipelines and artifacts picker: [host/]group/project, default: the git remote",
})
