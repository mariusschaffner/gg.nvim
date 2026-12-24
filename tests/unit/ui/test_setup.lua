-- gg.ui: config, project resolution, highlights, the :Gitlab command.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local highlights = require("gg.ui.highlights")
local project = require("gg.ui.project")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      config.setup()
      H.reset()
    end,
  },
})

T["config: defaults and merge"] = function()
  local c = config.get()
  eq({ c.limit, c.page_size, c.keymaps.next_tab, c.keymaps.next_page, c.keymaps.close }, { 2000, 50, "L", "P", "q" })
  eq(c.on_inspect_issue, nil) -- the detail views replaced the callbacks
  eq({ c.pipeline_refresh_ms, c.pipeline_detail_poll_ms, c.job_log_poll_ms, c.keymaps.inspect_pipeline }, { 10000, 4000, 1500, "i" })
  eq({ c.keymaps.close_all, c.keymaps.detail_next_tab, c.keymaps.open_item, c.keymaps.goto_milestone }, { "Q", "<Tab>", { "i", "<CR>" }, "gm" })
  -- editing keys and merge defaults
  eq({ c.keymaps.edit_title, c.keymaps.edit_labels, c.keymaps.submit, c.keymaps.actions, c.keymaps.retry_pipeline }, { "et", "el", "<C-s>", "a", "gR" })
  eq({ c.merge_squash, c.merge_delete_source_branch }, { nil, nil })
  eq(c.confirm_close, false)
  eq(c.git.commit_body, false)
  -- creation popups
  eq({ c.keymaps.create, c.keymaps.create_milestone, c.keymaps.create_cancel, c.keymaps.create_source, c.keymaps.create_target }, { "c", "C", "<Esc><Esc>", "gB", "gd" })
  eq({ c.keymaps.next_placeholder, c.keymaps.add_variable, c.keymaps.toggle_variable_type, c.keymaps.fill_variables }, { "<C-n>", "a", "t", "gd" })
  -- the artifacts view
  eq(c.artifacts, { show_expired = false, confirm_size = 50 * 1024 * 1024, download_dir = "~/Downloads", open = "tab", icons = false })
  eq({ c.keymaps.toggle_node, c.keymaps.close_parent, c.keymaps.download, c.keymaps.open_file, c.keymaps.yank_path, c.keymaps.yank_url }, { { "<CR>", "l" }, "h", "d", "o", "y", "Y" })
  eq(config.setup({ artifacts = { open = "vsplit" } }), true)
  eq({ config.get().artifacts.open, config.get().artifacts.show_expired }, { "vsplit", false })
  config.setup()
  eq(config.setup({ merge_squash = true, merge_delete_source_branch = false }), true)
  eq({ config.get().merge_squash, config.get().merge_delete_source_branch }, { true, false })
  config.setup()
  eq(config.setup({ pipeline_refresh_ms = 0 }), true) -- 0 turns the live refresh off
  eq({ config.setup({ page_size = 10, keymaps = { close = false, refresh = "r" } }) }, { true, nil })
  c = config.get()
  eq({ c.page_size, c.keymaps.close, c.keymaps.refresh, c.keymaps.next_tab }, { 10, false, "r", "L" })
end

T["config: validation keeps the previous options"] = function()
  config.setup({ page_size = 7 })
  local bad = {
    { { bogus = 1 }, "ui.bogus" },
    { { limit = 0 }, "ui.limit" },
    { { page_size = 1.5 }, "ui.page_size" },
    { { keymaps = { nope = "x" } }, "ui.keymaps.nope" },
    { { keymaps = { close = true } }, "ui.keymaps.close" },
    { { keymaps = { close = "" } }, "ui.keymaps.close" },
    { { order = { top = "x" } }, "ui.order.top" },
    { { order = { other = function() end } }, "ui.order.other" },
    { { on_inspect_issue = function() end }, "ui.on_inspect_issue" }, -- removed: unknown
    { { keymaps = { log_follow = 1 } }, "ui.keymaps.log_follow" },
    { { job_log_poll_ms = -1 }, "ui.job_log_poll_ms" },
    { { merge_squash = "yes" }, "ui.merge_squash" },
    { { confirm_close = "yes" }, "ui.confirm_close" },
    { { git = { commit_body = "yes" } }, "ui.git.commit_body" },
    { { keymaps = { edit_title = 1 } }, "ui.keymaps.edit_title" },
    { { pipeline_detail_poll_ms = 1.5 }, "ui.pipeline_detail_poll_ms" },
    { { pipeline_refresh_ms = -1 }, "ui.pipeline_refresh_ms" },
    { { pipeline_refresh_ms = 1.5 }, "ui.pipeline_refresh_ms" },
    { { pipeline_refresh_ms = 600001 }, "ui.pipeline_refresh_ms" },
    { { artifacts = "x" }, "ui.artifacts" },
    { { artifacts = { nope = 1 } }, "ui.artifacts.nope" },
    { { artifacts = { open = "float" } }, "ui.artifacts.open" },
    { { artifacts = { confirm_size = -1 } }, "ui.artifacts.confirm_size" },
    { { artifacts = { show_expired = "yes" } }, "ui.artifacts.show_expired" },
    { { artifacts = { download_dir = "" } }, "ui.artifacts.download_dir" },
    { { keymaps = { download = 1 } }, "ui.keymaps.download" },
    { { projects = "~/work" }, "ui.projects" },
    { { projects = { "" } }, "ui.projects[1]" },
    { { keymaps = { todo_done = 1 } }, "ui.keymaps.todo_done" },
    { "string", "ui.opts" },
  }
  for _, case in ipairs(bad) do
    local ok, err = config.setup(case[1])
    eq(ok, false)
    eq(err.kind, "validation")
    eq(vim.startswith(err.message, case[2]), true)
  end
  eq(config.get().page_size, 7)
end

T["config: the folders of the dashboard are replaced, not merged"] = function()
  eq(config.get().projects, {})
  config.setup({ projects = { "~/a", "~/b" } })
  eq(config.get().projects, { "~/a", "~/b" })
  config.setup({ projects = { "~/c" } })
  eq(config.get().projects, { "~/c" })
end

T["project.parse: group/project, host/group/project, URLs"] = function()
  local one = { ["gitlab.example.com"] = { aliases = { "ssh.example.com" } } }
  eq(project.parse("infra/ops", one), { host = "gitlab.example.com", project = "infra/ops" })
  eq(project.parse("/infra/sub/ops.git/", one), { host = "gitlab.example.com", project = "infra/sub/ops" })
  eq(project.parse("gitlab.example.com/infra/ops", one), { host = "gitlab.example.com", project = "infra/ops" })
  eq(project.parse("ssh.example.com/infra/ops", one), { host = "gitlab.example.com", project = "infra/ops" })
  local two = { ["gitlab.example.com"] = {}, ["gl.example.org"] = {} }
  eq(project.parse("gl.example.org/a/b", two), { host = "gl.example.org", project = "a/b" })
  local _, err = project.parse("a/b", two)
  eq(err.message:find("several hosts", 1, true) ~= nil, true)
  _, err = project.parse("a/b", {})
  eq(err.message:find("no GitLab host is configured", 1, true) ~= nil, true)
  _, err = project.parse("justone", one)
  eq(err.kind, "validation")
  _, err = project.parse("", one)
  eq(err.kind, "validation")
end

T["project.parse: remote URLs need a configured host"] = function()
  H.fake()
  eq(project.parse("git@gitlab.example.com:infra/ops.git"), { host = "gitlab.example.com", project = "infra/ops" })
  eq(project.parse("https://gitlab.example.com/infra/ops"), { host = "gitlab.example.com", project = "infra/ops" })
  local _, err = project.parse("git@other.example.net:infra/ops.git")
  eq(err.message:find("not configured", 1, true) ~= nil, true)
end

T["project.resolve: from the git remote of a directory (async)"] = function()
  H.fake()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.system({ "git", "-C", dir, "init", "-q" })
  vim.fn.system({ "git", "-C", dir, "remote", "add", "origin", "git@gitlab.example.com:infra/ops.git" })
  local target, err = H.await(project.resolve({ cwd = dir }), 5000)
  eq(err, nil)
  eq(target, { host = "gitlab.example.com", project = "infra/ops" })
  -- no remote
  local empty = vim.fn.tempname()
  vim.fn.mkdir(empty, "p")
  vim.fn.system({ "git", "-C", empty, "init", "-q" })
  local _, err2 = H.await(project.resolve({ cwd = empty }), 5000)
  eq(err2.message:find("no git remote", 1, true) ~= nil, true)
  -- an explicit argument wins and needs no git
  eq(H.await(project.resolve({ arg = "a/b", cwd = empty })), { host = "gitlab.example.com", project = "a/b" })
  vim.fn.delete(dir, "rf")
  vim.fn.delete(empty, "rf")
end

T["project.locate: the project with its clone, or false when it is another one's"] = function()
  H.fake()
  local root = H.git_repo()
  H.git(root, { "remote", "add", "origin", "git@gitlab.example.com:infra/ops.git" })
  eq(H.await(project.locate({ cwd = root }), 5000), { host = "gitlab.example.com", project = "infra/ops", root = root })
  eq(H.await(project.locate({ arg = "infra/ops", cwd = root }), 5000).root, root)
  eq(H.await(project.locate({ arg = "web/api", cwd = root }), 5000), { host = "gitlab.example.com", project = "web/api", root = false })
  -- what is not cloned here has no branch and is not pushed from elsewhere
  eq(H.await(project.current_branch(false)), false)
  eq(select(2, H.await(project.push("main", false))).message:find("not cloned here", 1, true) ~= nil, true)
  eq(H.await(project.clone(false)), false)
  eq(H.await(project.clone(root)), root)
  H.rmrf(root)
end

T["highlights: default links, label groups, re-defined on ColorScheme"] = function()
  highlights.setup()
  -- the graph's lanes: no two alike, a filled label for what is checked out
  local lanes, seen = highlights.lane_groups(), {}
  eq(#lanes, 6)
  for i, name in ipairs(lanes) do
    eq(vim.api.nvim_get_hl(0, { name = "GitlabGitGraph" .. i }).link, name)
    seen[vim.api.nvim_get_hl(0, { name = name, link = false }).fg or name] = true
  end
  eq(vim.tbl_count(seen) >= 5, true)
  eq(vim.api.nvim_get_hl(0, { name = "GitlabGitLabelHead1" }).reverse, true)
  for _, pair in ipairs(highlights.LINKS) do
    eq(vim.api.nvim_get_hl(0, { name = pair[1] }).link, pair[2])
  end
  -- hints: blue bold key, gray description
  vim.cmd("highlight clear") -- like a colourscheme switch
  vim.api.nvim_set_hl(0, "Function", { fg = "#0000ff" })
  vim.api.nvim_set_hl(0, "Comment", { fg = "#808080", italic = true })
  vim.api.nvim_set_hl(0, "Normal", { fg = "#eeeeee", bg = "#111111" })
  highlights.define()
  -- Normal's foreground without its background, so the row highlight shows through
  for _, name in ipairs({ "GitlabIssueTitle", "GitlabDue" }) do
    local hl = vim.api.nvim_get_hl(0, { name = name })
    eq({ hl.fg, hl.bg }, { 0xeeeeee, nil })
  end
  local key, desc = vim.api.nvim_get_hl(0, { name = "GitlabHintKey" }), vim.api.nvim_get_hl(0, { name = "GitlabHintText" })
  eq({ key.fg, key.bold, desc.fg, desc.italic }, { 0x0000ff, true, 0x808080, nil })
  eq(highlights.label("#FF9E64"), "GitlabLabel_ff9e64")
  eq(vim.api.nvim_get_hl(0, { name = "GitlabLabel_ff9e64" }).fg, 0xff9e64)
  eq(highlights.label("#abc"), "GitlabLabel_aabbcc")
  eq(highlights.label(nil), "GitlabLabelFallback")
  eq(highlights.label("red"), "GitlabLabelFallback")
  -- user overrides win (default = true)
  vim.api.nvim_set_hl(0, "GitlabIid", { fg = "#010203" })
  highlights.define()
  eq(vim.api.nvim_get_hl(0, { name = "GitlabIid" }).fg, 0x010203)
  vim.cmd("highlight clear")
  vim.api.nvim_exec_autocmds("ColorScheme", {})
  eq(vim.api.nvim_get_hl(0, { name = "GitlabIid" }).link, "Comment")
end

T["highlights: the tints of a diff come from the colourscheme"] = function()
  local names = { "GitlabDiffAddLine", "GitlabDiffDeleteLine", "GitlabDiffAddText", "GitlabDiffDeleteText" }
  local function get(name)
    return vim.api.nvim_get_hl(0, { name = name })
  end
  local function rgb(c)
    return { math.floor(c / 65536), math.floor(c / 256) % 256, c % 256 }
  end
  local background = vim.o.background
  vim.o.background = "dark"
  vim.cmd("highlight clear")
  -- pale text colours still give a red and a green
  vim.api.nvim_set_hl(0, "Normal", { fg = "#eeeeee", bg = "#101010" })
  vim.api.nvim_set_hl(0, "DiagnosticOk", { fg = "#c0f0c8" })
  vim.api.nvim_set_hl(0, "DiagnosticError", { fg = "#ffc8c0" })
  vim.api.nvim_set_hl(0, "DiffDelete", { ctermfg = 9, ctermbg = 52, fg = "#ff0000", bold = true })
  highlights.setup()
  for i, name in ipairs(names) do
    local hl = get(name)
    -- a background and nothing else: the code keeps its own colours
    eq({ hl.fg, hl.bold, hl.link }, {})
    local c, main = rgb(hl.bg), i % 2 == 1 and 2 or 1
    for k = 1, 3 do
      eq(k == main or c[main] > c[k] + 20, true)
    end
  end
  -- the changed words stand out from their line
  eq(rgb(get(names[3]).bg)[2] > rgb(get(names[1]).bg)[2] + 20, true)
  eq(rgb(get(names[4]).bg)[1] > rgb(get(names[2]).bg)[1] + 20, true)
  -- without `termguicolors`: the colourscheme's own
  eq({ get(names[2]).ctermfg, get(names[2]).ctermbg }, { 9, 52 })
  -- they follow the background, a user's own group does not change
  vim.api.nvim_set_hl(0, "GitlabDiffAddText", { bg = "#010203" })
  local dark = get(names[2]).bg
  vim.api.nvim_set_hl(0, "Normal", { fg = "#111111", bg = "#f0f0f0" })
  vim.api.nvim_exec_autocmds("OptionSet", { pattern = "background" })
  eq(get(names[2]).bg ~= dark and rgb(get(names[2]).bg)[1] > 180, true)
  eq(get(names[3]).bg, 0x010203)
  vim.o.background = background
  vim.cmd("highlight clear")
  vim.api.nvim_exec_autocmds("ColorScheme", {})
end

T[":Gitlab is registered by plugin/gg.lua"] = function()
  vim.g.loaded_gg_ui = nil
  vim.cmd("source " .. H.path("plugin/gg.lua"))
  local cmd = vim.api.nvim_get_commands({}).Gitlab
  eq(cmd ~= nil, true)
  eq(cmd.nargs, "?")
  H.signs_off()
end

return T
