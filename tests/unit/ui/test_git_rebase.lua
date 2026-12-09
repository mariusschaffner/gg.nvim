-- The rebase editor's plan, rows and the rebase in progress (pure).
local H = require("tests.helpers")
local model = require("gg.ui.git.rebase.model")
local parse = require("gg.git.parse.rebase")
local progress = require("gg.ui.git.rebase.progress")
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

-- ---------------------------------------------------------------- progress

local function fixture(dir)
  local out = {}
  for _, n in ipairs({ "head-name", "onto", "done", "git-rebase-todo", "stopped-sha" }) do
    out[n] = H.read("tests/fixtures/git/rebase/" .. dir .. "/" .. n)
  end
  return out
end

T["progress: the steps of a stopped rebase, why it stopped"] = function()
  local st = parse.state("merge", fixture("stopped"))
  eq(progress.title(st), "Rebasing main onto a5fd33f")
  eq(progress.count(st), "2/3")
  local items = progress.items(st, 1)
  eq(vim.tbl_map(function(i)
    return i.state
  end, items), { "done", "current", "todo" })
  eq(items[2].reason, "conflict · 1 file")
  local l = progress.line(items[1], 60):result()
  eq(l, "    ✓ e069a32  add b (new message)")
  l = progress.line(items[2], 60):result()
  eq(vim.startswith(l, "    ▶ 2dad838  change a  "), true)
  eq(vim.endswith(l, "conflict · 1 file"), true)
  l = progress.line(items[3], 60):result()
  eq(l, "    ○ e0881f4  fixup  add d")
  -- a rebase started outside gg: edit and exec steps
  st = parse.state("merge", fixture("edit"))
  items = progress.items(st, 0)
  eq(items[2].reason, "stopped to edit")
  eq(progress.line(items[3], 60):result(), "    ○ exec  make test")
  eq(progress.reason(nil, 2), "conflict · 2 files")
end

return T
