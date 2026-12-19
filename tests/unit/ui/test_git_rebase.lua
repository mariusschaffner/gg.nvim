-- The rebase editor's plan and rows (pure).
local model = require("gg.ui.git.rebase.model")
local parse = require("gg.git.parse.rebase")
local render = require("gg.ui.git.rebase.render")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local NOW = 1700000000

local function commit(n, subject, body)
  local sha = string.rep(tostring(n), 40):sub(1, 40)
  return { sha = sha, short_sha = sha:sub(1, 7), parents = { "p" }, subject = subject, body = body or "", committed_at = NOW - 3600 * n, refs = {}, author = { name = "T", email = "" } }
end

-- newest first: 1 "fourth" … 4 "first"
local function commits()
  return { commit(1, "fourth"), commit(2, "third", "body of third"), commit(3, "second"), commit(4, "first") }
end

local function actions(plan)
  return vim.tbl_map(function(r)
    return r.action .. " " .. r.commit.subject
  end, plan.rows)
end

local function data(plan, extra)
  return vim.tbl_extend("force", {
    root = "/tmp/repo",
    mode = "onto",
    onto_name = "main",
    range = {
      branch = "topic",
      commits = {},
      merges = {},
      left_out = {},
      pushed = {},
      onto = commit(9, "the base"),
    },
    plan = plan,
    dirty = false,
    now = NOW,
  }, extra or {})
end

local function texts(d)
  return d.lines
end

-- ---------------------------------------------------------------- model

T["model: actions, targets of folds, the bottom row cannot fold"] = function()
  local plan = model.new(commits())
  eq(actions(plan), { "pick fourth", "pick third", "pick second", "pick first" })
  eq(model.set(plan, 4, 4, "fixup"), "Nothing below to fold into")
  eq(plan.rows[4].action, "pick")
  eq(#plan.undos, 0)
  eq(model.set(plan, 1, 1, "fixup"), nil)
  eq(model.target(plan, 1), 2)
  eq(model.set(plan, 2, 2, "drop"), nil)
  -- past the drop, into "second"
  eq(model.target(plan, 1), 3)
  eq(model.folded(plan, 3), { 1 })
  eq(model.needs_message(plan, 3), false)
  eq(model.set(plan, 1, 1, "squash"), nil)
  eq(model.needs_message(plan, 3), true)
  eq(model.draft(plan, 3), "second\n\nfourth")
  eq(model.validate(plan), "Write the message of 3333333 ([m])")
  eq(model.set_message(plan, 3, "second and fourth"), nil)
  eq(model.validate(plan), nil)
  eq(model.steps(plan), {
    { action = "pick", sha = commit(4).sha, subject = "first" },
    { action = "pick", sha = commit(3).sha, subject = "second", message = "second and fourth" },
    { action = "drop", sha = commit(2).sha, subject = "third" },
    { action = "squash", sha = commit(1).sha, subject = "fourth" },
  })
  eq(parse.check(model.steps(plan)), nil)
end

T["model: reword, draft from the message and body"] = function()
  local plan = model.new(commits())
  eq(model.draft(plan, 2), "third\n\nbody of third")
  eq(model.set_message(plan, 2, "Third, better", "reword"), nil)
  eq(model.new_message(plan, 2), "Third, better")
  eq(model.draft(plan, 2), "Third, better")
  -- back to pick: the message is no longer used
  model.set(plan, 2, 2, "pick")
  eq(model.new_message(plan, 2), nil)
  eq(model.steps(plan)[3].message, nil)
end

T["model: move, moved marks only the moved commit, undo, redo, reset"] = function()
  local plan = model.new(commits())
  local to = model.move(plan, 1, 1, 2)
  eq(to, 3)
  eq(actions(plan), { "pick third", "pick second", "pick fourth", "pick first" })
  eq(model.moved(plan), { [3] = true })
  -- clamped at the ends
  eq(model.move(plan, 4, 4, 5), 4)
  eq(model.move(plan, 1, 2, -3), 1)
  -- a block
  to = model.move(plan, 1, 2, 1)
  eq(to, 2)
  eq(actions(plan), { "pick fourth", "pick third", "pick second", "pick first" })
  eq(model.moved(plan), {})
  eq(model.undo(plan), true)
  eq(actions(plan), { "pick third", "pick second", "pick fourth", "pick first" })
  eq(model.redo(plan), true)
  eq(actions(plan), { "pick fourth", "pick third", "pick second", "pick first" })
  eq(model.redo(plan), false)
  model.set(plan, 1, 2, "drop")
  model.move(plan, 4, 4, -3)
  eq(model.summary_text(model.summary(plan)), "2 dropped · 1 moved")
  eq(model.changed(plan), true)
  model.reset(plan)
  eq(actions(plan), { "pick fourth", "pick third", "pick second", "pick first" })
  eq(model.summary_text(model.summary(plan)), "no changes")
  eq(model.undo(plan), true)
  eq(model.changed(plan), true)
end

T["model: which pushed commits a plan rewrites"] = function()
  local plan = model.new(commits())
  local pushed = { [commit(3).sha] = true, [commit(4).sha] = true }
  eq(model.rewrites_pushed(plan, pushed, false), 0)
  eq(model.rewrites_pushed(plan, pushed, true), 2)
  model.set(plan, 1, 1, "drop")
  eq(model.rewrites_pushed(plan, pushed, false), 0)
  model.set(plan, 3, 3, "drop")
  eq(model.rewrites_pushed(plan, pushed, false), 1)
end

-- ---------------------------------------------------------------- render

T["render: rows, actions, glyphs, the base"] = function()
  local plan = model.new(commits())
  model.set(plan, 1, 1, "fixup")
  model.set(plan, 3, 3, "drop")
  model.move(plan, 4, 4, -1)
  local d = render.content(data(plan, { range = vim.tbl_extend("force", data(plan).range, { pushed = { [commit(2).sha] = true } }) }), 80)
  local l = texts(d)
  eq(#l, 5)
  eq(vim.startswith(l[1], " fixup   ┃  1111111  fourth"), true)
  eq(vim.startswith(l[2], " pick    ●  2222222  third"), true)
  eq(l[2]:find("⇡", 1, true) ~= nil, true)
  eq(vim.startswith(l[3], " pick    ● ↕4444444  first"), true)
  eq(vim.startswith(l[4], " drop    ╳  3333333  second"), true)
  eq(l[5]:find("○  9999999  main  the base", 1, true) ~= nil, true)
  eq(d.rows[1], { kind = "row", index = 1 })
  eq(d.rows[5], { kind = "base" })
  -- every row is exactly the width
  eq(vim.fn.strdisplaywidth(l[1]), 80)
  eq(vim.endswith(l[1], "1h"), true)
end

T["render: a new message, the old one below on a wide window"] = function()
  local plan = model.new(commits())
  model.set_message(plan, 2, "Third, better\n\nbody", "reword")
  local l = texts(render.content(data(plan), 120))
  eq(l[2]:find("Third, better", 1, true) ~= nil, true)
  eq(l[3]:find("was: third", 1, true) ~= nil, true)
  l = texts(render.content(data(plan), 80))
  eq(l[3]:find("was:", 1, true), nil)
  -- a squash target without its message yet
  plan = model.new(commits())
  model.set(plan, 1, 1, "squash")
  l = texts(render.content(data(plan), 100))
  eq(l[2]:find("third (no message yet)", 1, true) ~= nil, true)
end

T["render: header lines and border title"] = function()
  local plan = model.new(commits())
  local dt = data(plan, { dirty = true })
  dt.range.pushed = { [commit(2).sha] = true }
  dt.range.upstream_branch = "origin/topic"
  dt.range.left_out = { commit(7, "already there") }
  local d, title = render.header(dt, 120)
  eq(d.lines[1], " ⎇ topic  4 commits onto 9999999 main · 1 pushed to origin/topic ⚠")
  eq(d.lines[2], " 1 commit already in main is left out: 7777777 already there")
  eq(d.lines[3], " Local changes are stashed during the rebase and restored after (autostash)")
  local t = table.concat(vim.tbl_map(function(c)
    return c[1]
  end, title))
  eq(t:find("rebase", 1, true) ~= nil, true)
  eq(t:find("topic onto main", 1, true) ~= nil, true)
  eq(render.target_label(data(plan, { mode = "above" })), "topic · history above 9999999")
  eq(render.target_label(data(plan, { mode = "root" })), "topic · every commit")
  local above = render.header(data(plan, { mode = "above" }), 120)
  eq(above.lines[1], " ⎇ topic  4 commits above 9999999 the base")
end

T["render: the footer's summary and start key"] = function()
  local plan = model.new(commits())
  local function text(chunks)
    return table.concat(vim.tbl_map(function(c)
      return c[1]
    end, chunks))
  end
  eq(text(render.footer_right(data(plan), "S")), " no changes · [S] Start ")
  model.set(plan, 1, 1, "drop")
  eq(text(render.footer_right(data(plan), "S")), " 1 dropped · [S] Start ")
  eq(text(render.footer_right(data(plan, { busy = true }), "S")), " rebasing… ")
  eq(text(render.footer_right(data(plan, { err = "Rebase failed: x" }), "S")), " Rebase failed: x · [S] Start ")
end


-- --------------------------------------------------------------- effect

local function f(status, path, added, removed, old_path)
  return { status = status, path = path, old_path = old_path, added = added, removed = removed, binary = false }
end

-- the files of commits() by sha: first adds a.txt, second changes it and
-- adds b.txt, third changes b.txt, fourth adds c.txt
local function stats()
  local c = commits()
  return {
    [c[4].sha] = { f("A", "a.txt", 2, 0) },
    [c[3].sha] = { f("M", "a.txt", 1, 1), f("A", "b.txt", 3, 0) },
    [c[2].sha] = { f("M", "b.txt", 1, 0) },
    [c[1].sha] = { f("A", "c.txt", 5, 0) },
  }
end

local function paths(files)
  return vim.tbl_map(function(x)
    return ("%s %s +%d -%d"):format(x.status, x.path, x.added, x.removed)
  end, files)
end

T["effect: the commit a row ends up in, its files summed"] = function()
  local effect = require("gg.ui.git.rebase.effect")
  local plan = model.new(commits())
  model.set(plan, 1, 1, "fixup")
  local r = effect.result(plan, 1, stats())
  eq({ r.target, r.rows, r.dropped }, { 2, { 2, 1 }, false })
  eq(paths(r.files), { "M b.txt +1 -0", "A c.txt +5 -0" })
  eq({ r.added, r.removed }, { 6, 0 })
  eq(effect.result(plan, 2, stats()).rows, { 2, 1 })
  -- folds into "second" past a drop: the dropped row is not part of it
  model.set(plan, 2, 2, "drop")
  r = effect.result(plan, 1, stats())
  eq({ r.target, r.rows }, { 3, { 3, 1 } })
  eq(paths(r.files), { "M a.txt +1 -1", "A b.txt +3 -0", "A c.txt +5 -0" })
  r = effect.result(plan, 2, stats())
  eq({ r.target, r.rows, r.dropped }, { nil, { 2 }, true })
  eq(paths(r.files), { "M b.txt +1 -0" })
  -- without stats: the rows, no files
  eq(effect.result(plan, 1, nil).files, nil)
  -- a file added, then renamed: one added file under its new name
  local c = commits()
  local merged = effect.merge(model.new(c), { 2, 1 }, {
    [c[2].sha] = { f("A", "x.txt", 2, 0) },
    [c[1].sha] = { f("R", "y.txt", 1, 0, "x.txt") },
  })
  eq(paths(merged), { "A y.txt +3 -0" })
  eq(merged[1].rows, { 2, 1 })
end

T["effect: dropped changes and where git may stop"] = function()
  local effect = require("gg.ui.git.rebase.effect")
  local plan = model.new(commits())
  eq(effect.net(plan, nil, nil), { dropped = {}, lost = 0, risks = {} })
  local net = effect.net(plan, stats(), {})
  eq({ net.lost, net.risks }, { 0, {} })
  -- dropping "second": a.txt and b.txt lose its changes; "third" builds on b.txt
  model.set(plan, 3, 3, "drop")
  net = effect.net(plan, stats(), nil)
  eq(net.lost, 2)
  eq(#net.dropped, 1)
  eq(net.risks, { { path = "b.txt", kind = "dropped", row = 3, other = 2 } })
  eq(effect.risky_files(net), 1)
  model.undo(plan)
  -- "first" above "second": both change a.txt
  model.move(plan, 4, 4, -1)
  net = effect.net(plan, stats(), nil)
  eq(net.risks, { { path = "a.txt", kind = "moved", row = 3, other = 4 } })
  -- onto changed c.txt too
  net = effect.net(plan, stats(), { f("M", "c.txt", 1, 1), f("M", "other.txt", 1, 0) })
  eq(vim.tbl_map(function(r)
    return r.kind .. " " .. r.path
  end, net.risks), { "moved a.txt", "upstream c.txt" })
  eq(effect.risky_files(net), 2)
end

T["render: the pane of the row and the code, the header's effect line"] = function()
  local plan = model.new(commits())
  local d = data(plan)
  -- still reading
  local text = table.concat(texts(render.pane(d, 1, 50)), "\n")
  eq(text:find("Reading the changes", 1, true) ~= nil, true)
  eq(render.effect_line(d), nil)
  d.stats = stats()
  local effect = require("gg.ui.git.rebase.effect")
  d.net = effect.net(plan, d.stats, {})
  text = table.concat(texts(render.pane(d, 3, 50)), "\n")
  eq(text:find("After the rebase · 2 files", 1, true) ~= nil, true)
  eq(text:find("3333333  second", 1, true) ~= nil, true)
  eq(text:find("A  b.txt", 1, true) ~= nil, true)
  eq(text:find("The same changes, on top of main", 1, true) ~= nil, true)
  eq(text:find("Swapped commits share no file", 1, true) ~= nil, true)
  eq(render.effect_line(d), nil)
  -- a fixup shows its target and itself
  model.set(plan, 1, 1, "fixup")
  d.net = effect.net(plan, d.stats, {})
  text = table.concat(texts(render.pane(d, 1, 50)), "\n")
  eq(text:find("2222222  third", 1, true) ~= nil, true)
  eq(text:find("┃ 1111111  fourth", 1, true) ~= nil, true)
  -- a dropped commit, a move: the risks
  model.set(plan, 3, 3, "drop")
  d.net = effect.net(plan, d.stats, {})
  text = table.concat(texts(render.pane(d, 3, 50)), "\n")
  eq(text:find("Dropped", 1, true) ~= nil, true)
  eq(text:find("Its changes leave the branch", 1, true) ~= nil, true)
  eq(text:find("Drops the changes to 2 files", 1, true) ~= nil, true)
  eq(text:find("╳ 3333333  second" .. string.rep(" ", 25) .. "2 files", 1, true) ~= nil, true)
  eq(text:find("⚠ 1 file may conflict", 1, true) ~= nil, true)
  eq(text:find("2222222 builds on dropped 3333333", 1, true) ~= nil, true)
  local l = render.effect_line(d)
  eq((l:result()), " ⚠ 1 file may conflict · drops the changes to 2 files")
  -- long paths keep their end
  d.stats[commits()[1].sha] = { f("M", "a/very/long/directory/name/file.lua", 1, 0) }
  text = table.concat(texts(render.pane(d, 1, 30)), "\n")
  eq(text:find("…/name/file.lua", 1, true) ~= nil, true)
end

T["render: hints make room for the start key"] = function()
  local hints = { { key = "p", desc = "Pick" }, { key = "r", desc = "Reword" }, { key = "i", desc = "Diff" } }
  local right = { { " no changes · [S] Start " } }
  eq(#render.fit_hints(hints, right, 200), 3)
  eq(#render.fit_hints(hints, right, 50), 2)
  eq(#render.fit_hints(hints, right, 10), 1)
end

return T
