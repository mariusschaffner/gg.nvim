-- The operation in progress as status rows and notices (pure): a rebase
-- (recorded rebase-merge files), a merge, a cherry-pick and a revert
-- (recorded git files, tests/fixtures/git/operation).
local H = require("tests.helpers")
local parse_op = require("gg.git.parse.operation")
local parse_rebase = require("gg.git.parse.rebase")
local progress = require("gg.ui.git.operation.progress")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function rebase_fixture(dir)
  local out = {}
  for _, n in ipairs({ "head-name", "onto", "orig-head", "done", "git-rebase-todo", "stopped-sha" }) do
    local ok, s = pcall(H.read, "tests/fixtures/git/rebase/" .. dir .. "/" .. n)
    out[n] = ok and s or nil
  end
  return out
end

local function op_fixture(dir)
  local out = {}
  for _, n in ipairs({ "HEAD", "MERGE_HEAD", "MERGE_MSG", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer_todo", "sequencer_head" }) do
    local ok, s = pcall(H.read, "tests/fixtures/git/operation/" .. dir .. "/" .. n)
    out[n] = ok and s or nil
  end
  return out
end

-- an operation as gg.git.operation.state completes it
local function operation(dir, extra)
  local p = parse_op.state(op_fixture(dir))
  local op = vim.tbl_extend("force", { incoming = {}, incoming_total = 0, done = 0, total = 0 }, p, extra or {})
  op.sequence_head = nil
  return op
end

local function states(items)
  return vim.tbl_map(function(i)
    return i.state
  end, items)
end

T["rebase: the steps of a stopped rebase, why it stopped"] = function()
  local op = progress.from_rebase(parse_rebase.state("merge", rebase_fixture("stopped")))
  eq(progress.title(op), "Rebasing main onto a5fd33f")
  eq(progress.count(op), "2/3")
  eq(progress.status_word(op), "rebasing 2/3")
  local items = progress.items(op, 1)
  eq(states(items), { "done", "current", "todo" })
  eq(items[2].reason, "conflict · 1 file")
  eq(progress.line(items[1], 60):result(), "    ✓ e069a32  add b (new message)")
  local l = progress.line(items[2], 60):result()
  eq(vim.startswith(l, "    ▶ 2dad838  change a  "), true)
  eq(vim.endswith(l, "conflict · 1 file"), true)
  eq(progress.line(items[3], 60):result(), "    ○ e0881f4  fixup  add d")
  eq(progress.at(op), "2dad838 change a")
  -- a rebase started outside gg: edit and exec steps
  op = progress.from_rebase(parse_rebase.state("merge", rebase_fixture("edit")))
  items = progress.items(op, 0)
  eq(items[2].reason, "stopped to edit")
  eq(progress.line(items[3], 60):result(), "    ○ exec  make test")
  eq(progress.reason("rebase", nil, 2), "conflict · 2 files")
end

T["merge: the commits it brings in, the first one says why it stopped"] = function()
  local op = operation("merge", {
    incoming = { { sha = "342cc0538c68", subject = "topic a again" }, { sha = "aaaaaaa1", subject = "topic x" } },
    incoming_total = 2,
  })
  eq(progress.title(op), "Merging topic into main")
  eq(progress.count(op), "2 commits")
  eq(progress.status_word(op), "merging")
  local items = progress.items(op, 1)
  eq(states(items), { "incoming", "incoming" })
  local l = progress.line(items[1], 60):result()
  eq(vim.startswith(l, "    ● 342cc05  topic a again  "), true)
  eq(vim.endswith(l, "conflict · 1 file"), true)
  eq(progress.line(items[2], 60):result(), "    ● aaaaaaa  topic x")
  eq(progress.items(op, 0)[1].reason, "ready to commit")
  eq(progress.at(op), nil)
  -- nothing read about the commits: the merged head alone
  op = operation("merge", { name = false })
  op.name = nil
  eq(progress.title(op), "Merging 342cc05 into main")
  items = progress.items(op, 0)
  eq(states(items), { "current" })
  eq(progress.count(op), "0 commits")
end

T["cherry-pick and revert: the commit it stopped at, then the rest"] = function()
  local op = operation("cherry_pick_series", { done = 1, total = 3 })
  eq(progress.title(op), "Cherry-picking onto main")
  eq(progress.count(op), "2/3")
  eq(progress.status_word(op), "cherry-picking 2/3")
  local items = progress.items(op, 1)
  eq(states(items), { "current", "todo" })
  local l = progress.line(items[1], 60):result()
  eq(vim.startswith(l, "    ▶ d85fa63  topic a  "), true)
  eq(progress.line(items[2], 60):result(), "    ○ 342cc05  topic a again")
  eq(progress.at(op), "d85fa63 topic a")
  eq(progress.items(op, 0)[1].reason, "ready to continue")
  -- a single cherry-pick
  op = operation("cherry_pick", { total = 1 })
  op.current.subject = "topic a"
  eq(progress.count(op), "1/1")
  -- a revert shows what it does
  op = operation("revert_series", { done = 1, total = 2 })
  eq(progress.title(op), "Reverting on topic")
  eq(vim.startswith(progress.line(progress.items(op, 1)[1], 60):result(), "    ▶ d85fa63  revert  topic a  "), true)
  -- the commit was made by hand: nothing stopped, the next one is next
  op = { kind = "cherry_pick", branch = "main", heads = {}, incoming = {}, todo = { { action = "pick", sha = "1a2b3c4", subject = "one" } }, done = 1, total = 2 }
  items = progress.items(op, 0)
  eq(items[1].reason, "next")
  eq(progress.count(op), "1/2")
end

T["notices: stopped, finished"] = function()
  local op = operation("cherry_pick_series", { done = 1, total = 3 })
  eq(progress.stop_notice({ stopped = true, conflict = true, state = op }, "c"), "Conflict in d85fa63 topic a: resolve it, then [c] continue in the status")
  eq(progress.stop_notice({ stopped = true, message = "empty", state = op }, nil), "The cherry-pick stopped at d85fa63 topic a: empty · continue in the status")
  op = operation("merge")
  eq(progress.stop_notice({ stopped = true, conflict = true, state = op }, "c"), "Conflict in the merge: resolve it, then [c] continue in the status")
  eq(progress.done_notice("rebase"), "Rebase finished")
  eq(progress.done_notice("merge"), "Merge committed")
  eq(progress.done_notice("cherry_pick"), "Cherry-pick finished")
  eq(progress.done_notice("revert"), "Revert finished")
end

return T
