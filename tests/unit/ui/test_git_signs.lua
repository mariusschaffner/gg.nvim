-- gg.ui.git.signs: the pure model, and the signs of buffers in real
-- temporary repositories (unstaged, staged, untracked, ignored), the
-- options and plugin/gg.lua.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local model = require("gg.ui.git.signs.model")
local eq = MiniTest.expect.equality

local root
local signs

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      signs = require("gg.ui.git.signs")
      root = H.git_repo()
      H.write(root, "a.txt", { "one", "two", "three", "four", "five" })
      H.write(root, ".gitignore", { "*.log" })
      H.commit_all(root, "first")
    end,
    post_case = function()
      signs.detach_all()
      vim.cmd("silent! %bwipeout!")
      H.rmrf(root)
      config.setup()
      signs.reconfigure()
    end,
  },
})

-- { line, text, group } of the signs drawn in `buf`
local function placed(buf)
  return signs.placed(buf or vim.api.nvim_get_current_buf())
end

local function edit(rel)
  vim.cmd("edit " .. vim.fn.fnameescape(root .. "/" .. rel))
  local buf = vim.api.nvim_get_current_buf()
  signs.attach(buf)
  H.wait_for(function()
    local st = signs.state(buf)
    return st ~= nil and st.state ~= "loading"
  end)
  return buf
end

local function set_lines(buf, lines)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
end

-- wait until the signs drawn in `buf` are `want`
local function wait_signs(buf, want)
  local ok = pcall(H.wait_for, function()
    return vim.deep_equal(placed(buf), want)
  end)
  eq(placed(buf), want) -- shows the difference when it did not happen
  eq(ok, true)
end

T["model: join, normalize, binary"] = function()
  eq(model.join({ "a", "b" }), "a\nb\n")
  eq(model.join({ "" }), "")
  eq(model.normalize("a\nb"), "a\nb\n") -- no newline at the end: the same lines
  eq(model.normalize("a\r\nb\r\n", { dos = true }), "a\nb\n")
  eq(model.normalize("a\r\nb\r\n"), "a\r\nb\r\n")
  eq(model.normalize("\239\187\191a\n", { bomb = true }), "a\n")
  eq(model.normalize(""), "")
  eq({ model.binary("a\0b"), model.binary("ab") }, { true, false })
end

T["model: place marks added, changed and removed lines"] = function()
  local old = "1\n2\n3\n4\n5\n"
  local function signs_of(new)
    return model.place(model.hunks(old, new))
  end
  eq(signs_of(old), {})
  eq(signs_of("1\n2\nx\ny\n3\n4\n5\n"), { [3] = "add", [4] = "add" })
  eq(signs_of("1\nX\n3\n4\n5\n"), { [2] = "change" })
  eq(signs_of("1\n2\n4\n5\n"), { [2] = "delete" })
  eq(signs_of("2\n3\n4\n5\n"), { [1] = "topdelete" })
  -- two lines became three: two changed, one added
  eq(signs_of("1\nA\nB\nC\n4\n5\n"), { [2] = "change", [3] = "change", [4] = "add" })
  -- three lines became one: changed, with lines removed below it
  eq(signs_of("1\nX\n5\n"), { [2] = "changedelete" })
  eq(signs_of(""), { [1] = "topdelete" })
  eq(model.untracked(3), { "untracked", "untracked", "untracked" })
end

T["model: staged signs follow the buffer's lines"] = function()
  local head = "1\n2\n3\n4\n5\n"
  local index = "1\nS\n3\n4\n5\n" -- line 2 staged
  local staged = model.hunks(head, index)
  -- two lines added above it in the buffer: the staged sign moves down
  local unstaged = model.hunks(index, "new\nnew\n1\nS\n3\n4\n5\n")
  local taken = model.place(unstaged)
  eq(taken, { [1] = "add", [2] = "add" })
  eq(model.staged(staged, unstaged, taken), { [4] = "change" })
  -- the staged line changed again: the unstaged sign only
  unstaged = model.hunks(index, "1\nU\n3\n4\n5\n")
  eq(model.staged(staged, unstaged, model.place(unstaged)), {})
  -- map: lines before, inside and after a change
  local h = model.hunks("1\n2\n3\n4\n", "1\nx\ny\nz\n4\n")
  eq({ model.map(h, 1), model.map(h, 2), model.map(h, 3), model.map(h, 4), model.map(h, 0) }, { 1, nil, nil, 5, 0 })
  -- a staged removal stays a removal on the line above it
  staged = model.hunks(head, "1\n2\n4\n5\n")
  eq(model.staged(staged, {}, {}), { [2] = "delete" })
end

T["unstaged: the buffer against the index, again while it is edited"] = function()
  local buf = edit("a.txt")
  eq(placed(buf), {})
  set_lines(buf, { "one", "TWO", "three", "added", "four", "five" })
  wait_signs(buf, {
    { 2, "~", "GitlabGitSignChange" },
    { 4, "+", "GitlabGitSignAdd" },
  })
  set_lines(buf, { "one", "two", "four", "five" })
  wait_signs(buf, { { 2, "_", "GitlabGitSignDelete" } })
  set_lines(buf, { "one", "TWO", "five" })
  wait_signs(buf, { { 2, "^", "GitlabGitSignChangeDelete" } })
  set_lines(buf, { "two", "three", "four", "five" })
  wait_signs(buf, { { 1, "‾", "GitlabGitSignTopDelete" } })
  set_lines(buf, { "one", "two", "three", "four", "five" })
  wait_signs(buf, {})
end

T["staged: dimmer signs until they are committed; the git directory is watched"] = function()
  local buf = edit("a.txt")
  set_lines(buf, { "one", "TWO", "three", "four", "five" })
  vim.cmd("silent write")
  wait_signs(buf, { { 2, "~", "GitlabGitSignChange" } })
  -- staged outside Neovim: the watcher reads the file again
  H.git(root, { "add", "a.txt" })
  wait_signs(buf, { { 2, "┃", "GitlabGitSignStagedChange" } })
  -- an unstaged change on another line: both kinds
  set_lines(buf, { "one", "TWO", "three", "four", "FIVE" })
  wait_signs(buf, {
    { 2, "┃", "GitlabGitSignStagedChange" },
    { 5, "~", "GitlabGitSignChange" },
  })
  set_lines(buf, { "one", "TWO", "three", "four", "five" })
  wait_signs(buf, { { 2, "┃", "GitlabGitSignStagedChange" } })
  H.git(root, { "commit", "-q", "-m", "two" })
  wait_signs(buf, {})
  -- the staged colour is the unstaged one, dimmed
  local add = vim.api.nvim_get_hl(0, { name = "GitlabGitSignChange", link = false }).fg
  local staged = vim.api.nvim_get_hl(0, { name = "GitlabGitSignStagedChange", link = false }).fg
  eq(add ~= nil and staged ~= nil and add ~= staged, true)
  -- `staged = false`: no staged signs
  config.setup({ signs = { staged = false } })
  signs.reconfigure()
  set_lines(buf, { "one", "TWO", "THREE", "four", "five" })
  vim.cmd("silent write")
  H.git(root, { "add", "a.txt" })
  set_lines(buf, { "one", "TWO", "THREE", "four", "FIVE" })
  wait_signs(buf, { { 5, "~", "GitlabGitSignChange" } })
end

T["a new file: staged as added; untracked: every line; ignored: nothing"] = function()
  H.write(root, "new.txt", { "a", "b" })
  local buf = edit("new.txt")
  eq(signs.state(buf).state, "untracked")
  eq(placed(buf), { { 1, "┆", "GitlabGitSignUntracked" }, { 2, "┆", "GitlabGitSignUntracked" } })
  H.git(root, { "add", "new.txt" })
  wait_signs(buf, { { 1, "┃", "GitlabGitSignStagedAdd" }, { 2, "┃", "GitlabGitSignStagedAdd" } })
  -- `untracked = false`
  H.write(root, "other.txt", { "x" })
  config.setup({ signs = { untracked = false } })
  signs.reconfigure()
  buf = edit("other.txt")
  eq({ signs.state(buf).state, placed(buf) }, { "untracked", {} })
  -- ignored
  H.write(root, "debug.log", { "x" })
  buf = edit("debug.log")
  eq({ signs.state(buf).state, placed(buf) }, { "off", {} })
end

T["no commit yet: every line staged as added"] = function()
  local fresh = H.git_repo()
  H.write(fresh, "f.txt", { "x", "y" })
  H.git(fresh, { "add", "f.txt" })
  vim.cmd("edit " .. vim.fn.fnameescape(fresh .. "/f.txt"))
  local buf = vim.api.nvim_get_current_buf()
  signs.attach(buf)
  local ok = pcall(wait_signs, buf, { { 1, "┃", "GitlabGitSignStagedAdd" }, { 2, "┃", "GitlabGitSignStagedAdd" } })
  signs.detach(buf)
  H.rmrf(fresh)
  eq(ok, true)
end

T["only files in a repository; detach, options, max_lines"] = function()
  -- a scratch buffer and a file outside any repository: nothing
  local scratch = vim.api.nvim_create_buf(false, true)
  eq(signs.attach(scratch), nil)
  local outside = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(outside, "p")
  H.write(outside, "f.txt", { "x" })
  vim.cmd("edit " .. vim.fn.fnameescape(outside .. "/f.txt"))
  local t = signs.attach(0)
  H.await(t)
  H.flush(50)
  eq(signs.state(vim.api.nvim_get_current_buf()), nil)
  vim.cmd("bwipeout!")
  H.rmrf(outside)
  -- turned off: every buffer is cleared, nothing attaches
  local buf = edit("a.txt")
  set_lines(buf, { "x" })
  H.wait_for(function()
    return #placed(buf) > 0
  end)
  config.setup({ signs = { enabled = false } })
  signs.reconfigure()
  eq({ signs.state(buf), placed(buf), signs.attach(buf) }, { nil, {}, nil })
  -- on again, with other glyphs and a line limit
  config.setup({ signs = { text = { change = "c" }, max_lines = 5 } })
  signs.reconfigure()
  H.wait_for(function()
    local st = signs.state(buf)
    return st ~= nil and st.state == "tracked"
  end)
  set_lines(buf, { "x", "two", "three", "four", "five" })
  wait_signs(buf, { { 1, "c", "GitlabGitSignChange" } })
  set_lines(buf, { "x", "two", "three", "four", "five", "six" }) -- over the limit
  wait_signs(buf, {})
  -- wiping the buffer detaches it
  vim.cmd("bwipeout!")
  eq(signs.state(buf), nil)
end

T["options are validated"] = function()
  local bad = {
    { { signs = 1 }, "ui.signs" },
    { { signs = { nope = true } }, "ui.signs.nope" },
    { { signs = { enabled = "yes" } }, "ui.signs.enabled" },
    { { signs = { max_lines = 0 } }, "ui.signs.max_lines" },
    { { signs = { text = { add = "" } } }, "ui.signs.text.add" },
    { { signs = { text = { add = "abc" } } }, "ui.signs.text.add" },
    { { signs = { text = { other = "x" } } }, "ui.signs.text.other" },
    { { signs = { staged_text = { add = "abc" } } }, "ui.signs.staged_text.add" },
    { { signs = { staged_text = 1 } }, "ui.signs.staged_text" },
  }
  for _, case in ipairs(bad) do
    local ok, err = config.setup(case[1])
    eq({ ok, err.message:sub(1, #case[2]) }, { false, case[2] })
  end
  local c = config.get().signs
  eq({ c.enabled, c.staged, c.untracked, c.max_lines, c.priority }, { true, true, true, 40000, 6 })
  eq(c.text, { add = "+", change = "~", delete = "_", topdelete = "‾", changedelete = "^", untracked = "┆" })
  eq(c.staged_text, { add = "┃", change = "┃", delete = "_", topdelete = "‾", changedelete = "~", untracked = "┆" })
end

T["plugin/gg.lua attaches every file read; gg.ui.setup turns them off"] = function()
  vim.g.loaded_gg_ui = nil
  vim.cmd("source " .. H.path("plugin/gg.lua"))
  H.write(root, "a.txt", { "one", "CHANGED", "three", "four", "five" })
  vim.cmd("edit " .. vim.fn.fnameescape(root .. "/a.txt"))
  local buf = vim.api.nvim_get_current_buf()
  local ok = pcall(wait_signs, buf, { { 2, "~", "GitlabGitSignChange" } })
  require("gg.ui").setup({ signs = { enabled = false } })
  local cleared = vim.deep_equal(placed(buf), {})
  H.signs_off()
  eq({ ok, cleared }, { true, true })
end

return T
