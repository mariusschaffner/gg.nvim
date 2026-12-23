-- The commit graph layout (pure): lanes, merges, fork points, colours.
local graph = require("gg.ui.git.graph")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function c(sha, ...)
  return { sha = sha, parents = { ... } }
end

-- the rows as text, trailing blanks dropped
local function draw(commits, opts)
  local out = {}
  for _, r in ipairs(graph.layout(commits, opts).rows) do
    local s = table.concat(vim.tbl_map(function(seg)
      return seg[1]
    end, r.segs))
    table.insert(out, (s:gsub("%s+$", "")))
  end
  return out
end

T["a straight history is one lane"] = function()
  eq(draw({ c("c", "b"), c("b", "a"), c("a") }), { "●", "●", "●" })
end

T["a merge opens a lane for its second parent; the fork point closes it"] = function()
  -- D - M(C, B); B and C both from A (the repository of git's own example)
  eq(draw({ c("d", "m"), c("m", "c", "b"), c("b", "a"), c("c", "a"), c("a") }), {
    "●",
    "○─╮",
    "│ ●",
    "● │",
    "●─╯",
  })
end

T["two branch heads (a log of every branch) and their fork point"] = function()
  eq(draw({ c("x", "a"), c("y", "a"), c("a") }), {
    "●",
    "│ ●",
    "●─╯",
  })
end

T["a merge whose second parent already has a lane joins it"] = function()
  -- y waits for b in lane 2; the merge m (b as second parent) joins that lane
  eq(draw({ c("y", "b"), c("m", "a", "b"), c("b", "a"), c("a") }), {
    "●",
    "├─○",
    "● │",
    "●─╯",
  })
end

T["a lane crossing a merge line passes over it"] = function()
  eq(draw({ c("a", "m"), c("b", "s"), c("m", "x", "z") })[3], "○─│─╮")
end

T["a line that goes on past a lane joining or branching: tees"] = function()
  -- d's lane joins the merge m on the right; m's second parent q takes the
  -- free column between them
  eq(draw({ c("a", "m"), c("b", "x"), c("d", "m"), c("x"), c("m", "p", "q") })[5], "○─┬─╯")
  -- e joins m in column 2, m's second parent goes past it to column 3
  eq(draw({ c("a", "m"), c("e", "m"), c("m", "p", "q") })[3], "○─┴─╮")
  eq(graph.layout({ c("a", "m"), c("e", "m"), c("m", "p", "q") }).cells, 5)
end

T["lanes whose commits are not listed go on to the end"] = function()
  eq(draw({ c("m", "a", "b"), c("a", "o") }), { "○─╮", "● │" })
end

-- `commit` with a branch on it
local function on(name, commit, kind)
  commit.refs = { { kind = kind or "branch", name = name, ref = "refs/heads/" .. name } }
  return commit
end

local function cells(segs)
  return (table.concat(vim.tbl_map(function(s)
    return s[1]
  end, segs)):gsub("%s+$", ""))
end

T["colours: one per lane, commits and lines; rows know their width and lane"] = function()
  local g = graph.layout({ c("m", "a", "b"), on("topic", c("b", "a")), c("a") })
  eq(g.lanes, 2)
  eq(g.rows[1].segs[1], { "○", "GitlabGitGraph1" })
  eq(g.rows[1].segs[3], { "╮", "GitlabGitGraph2" })
  eq(g.rows[2].segs[1], { "│", "GitlabGitGraph1" })
  eq(g.rows[2].segs[3], { "●", "GitlabGitGraph2" })
  eq(g.rows[2].col, 2)
  eq(g.rows[2].width, 3)
  eq(g.rows[3].segs[3], { "╯", "GitlabGitGraph2" })
  eq(g.rows[3].segs[2], { "─", "GitlabGitGraph2" })
end

T["colours: a merged branch without a name is muted, until a branch on its lane"] = function()
  local g = graph.layout({ c("m", "a", "b"), c("b", "x"), on("old", c("x", "a")), c("a") })
  eq(g.rows[1].segs[3], { "╮", "GitlabGitGraphLine" })
  eq(g.rows[2].hl, "GitlabGitGraphLine")
  eq(g.rows[3].hl, "GitlabGitGraph2")
  eq(g.rows[4].segs[3], { "╯", "GitlabGitGraph2" })
  -- a tag names no branch, a remote branch does
  eq(graph.layout({ c("m", "a", "b"), on("v1", c("b", "a"), "tag"), c("a") }).rows[2].hl, "GitlabGitGraphLine")
  eq(graph.layout({ c("m", "a", "b"), on("o/b", c("b", "a"), "remote"), c("a") }).rows[2].hl, "GitlabGitGraph2")
end

T["merged: the branches in a merge's message"] = function()
  for subject, names in pairs({
    ["Merge branch 'feat/x' into 'test'"] = { "feat/x" },
    ["Merge branch 'feat/x' into test"] = { "feat/x" },
    ["Merge branch 'feat/x'"] = { "feat/x" },
    ["Merge branches 'a', 'b' and 'c' into main"] = { "a", "b", "c" },
    ["Merge remote-tracking branch 'origin/feat/x' into test"] = { "feat/x" },
    ["Merge pull request #12 from someone/feat/x"] = { "feat/x" },
    ["Merged in feat/x (pull request #3)"] = { "feat/x" },
    -- a pull: the branch into itself
    ["Merge branch 'test' of example.com:a/b into test"] = {},
    ["Merge branch 'main' of example.com:a/b"] = {},
    ["Merge remote-tracking branch 'origin/test' into test"] = {},
    ["Merge tag 'v1' into main"] = {},
    ["Merge the two lists of 'names'"] = {},
    ["fix: a thing"] = {},
  }) do
    eq({ subject, graph.merged(subject) }, { subject, names })
  end
  eq(graph.merged(nil), {})
end

T["merged: a deleted branch has its name and a colour, the same for each part"] = function()
  local function merge(name, commit)
    commit.subject = ("Merge branch '%s' into 'main'"):format(name)
    return commit
  end
  local function rows(list, opts)
    return vim.tbl_map(function(r)
      return { r.hl:match("%w$"), r.merged }
    end, graph.layout(list, opts).rows)
  end
  -- old, merged twice; only its newest commit of each part has the name
  eq(rows({ merge("old", c("m2", "m1", "o3")), c("o3", "o2"), c("o2", "m1"), merge("old", c("m1", "a", "o1")), c("o1", "a"), c("a") }), {
    { "1" }, { "2", "old" }, { "2" }, { "1" }, { "2", "old" }, { "1" },
  })
  -- a branch still there names its commit itself
  eq(rows({ merge("old", c("m", "a", "o")), on("old", c("o", "a")), c("a") })[2], { "2" })
  -- main merged into a branch, from below its newest commit: not named there
  eq(rows({ on("main", c("h", "x")), on("t", merge("main", c("m", "b", "x"))), c("x", "b"), c("b") })[3], { "1" })
end

T["colours: lanes side by side differ, also past the last colour"] = function()
  -- seven branches one after another beside the first lane
  local list = {}
  for i = 1, 7 do
    table.insert(list, c("m" .. i, "m" .. (i + 1), "b" .. i))
    table.insert(list, on("b" .. i, c("b" .. i, "m" .. (i + 1))))
  end
  local out = {}
  for i, r in ipairs(graph.layout(list).rows) do
    out[i] = tonumber(r.hl:match("%d$"))
  end
  for i = 2, #out, 2 do
    eq(out[i] ~= 1, true)
    eq(i == 2 or out[i] ~= out[i - 2], true)
  end
end

T["leader: from the commit past the lanes to the right of the graph"] = function()
  local g = graph.layout({ c("x", "m"), c("m", "a", "b"), c("b", "a"), c("a") }, { reserve = { "m" } })
  local function lead(i)
    return cells(graph.leader(g.rows[i], g.cells, 2))
  end
  eq(draw({ c("x", "m"), c("m", "a", "b"), c("b", "a"), c("a") }, { reserve = { "m" } }), { "  ●", "○─┴─╮", "│   ●", "●───╯" })
  eq({ lead(1), lead(2), lead(3), lead(4) }, { "  ●────", "○─┴─┬──", "│   ●──", "●───┴──" })
  -- a lane passing by is not cut
  eq(cells(graph.leader(graph.layout({ c("x", "a"), c("y", "b"), c("a") }).rows[3], 3, 2)), "●─│──")
  local segs = graph.leader(g.rows[1], g.cells, 2)
  eq(segs[#segs], { "────", g.rows[1].hl })
end

T["worktree: a row above in HEAD's lane, dashed down to HEAD"] = function()
  local g = graph.layout({ c("h", "a"), c("a") }, { worktree = "h" })
  eq(cells(g.worktree.segs), "◌")
  eq(draw({ c("h", "a"), c("a") }, { worktree = "h" }), { "●", "●" })
  -- another branch above HEAD
  local list, opts = { c("x", "a"), c("h", "a"), c("a") }, { worktree = "h", reserve = { "h" } }
  eq(draw(list, opts), { "┆ ●", "● │", "●─╯" })
  g = graph.layout(list, opts)
  eq(g.worktree.hl, g.rows[2].hl)
  eq(cells(g.rows[1].above), "┆")
  eq(cells(g.rows[2].above), "┆ │")
  -- commits not pushed and not pulled: HEAD's lane is the second one
  list, opts = graph.upstream({ c("a1", "b"), c("b") }, { c("r1", "b") }, { a1 = true })
  opts.worktree = "a1"
  eq(cells(graph.layout(list, opts).worktree.segs), "  ◌")
  eq(draw(list, opts), { "  ┆ ◌", "  ●┄╯", "●─╯" })
end

T["more lanes than drawn end with an ellipsis"] = function()
  local saved = graph.MAX_LANES
  graph.MAX_LANES = 2
  local rows = draw({ c("a", "x"), c("b", "x"), c("d", "x") })
  graph.MAX_LANES = saved
  eq(rows[2], "│ ●")
  eq(rows[3], "│ │…●")
end

-- against the upstream: `incoming` first, then HEAD's history
local function upstream(commits, incoming, ahead)
  local set = {}
  for _, sha in ipairs(ahead or {}) do
    set[sha] = true
  end
  return draw(graph.upstream(commits, incoming, set))
end

T["upstream: in sync, the graph is as it was"] = function()
  local list, opts = graph.upstream({ c("b", "a"), c("a") }, {}, {})
  eq(#list, 2)
  eq(opts, nil)
end

T["upstream: commits not pushed branch away from the shared history"] = function()
  eq(upstream({ c("a2", "a1"), c("a1", "b"), c("b", "o"), c("o") }, {}, { "a2", "a1" }), {
    "  ●",
    "  ●",
    "●─╯",
    "●",
  })
end

T["upstream: commits not pulled come down from the top into HEAD"] = function()
  eq(upstream({ c("b", "o"), c("o") }, { c("r2", "r1"), c("r1", "b") }), {
    "  ◌",
    "  ◌",
    "●┄╯",
    "●",
  })
end

T["upstream: diverged, the incoming lane ends in HEAD, the pushed lane in the base"] = function()
  eq(upstream({ c("a2", "a1"), c("a1", "b"), c("b", "o"), c("o") }, { c("r2", "r1"), c("r1", "b") }, { "a2", "a1" }), {
    "    ◌",
    "    ◌",
    "  ●┄╯",
    "  ●",
    "●─╯",
    "●",
  })
end

T["upstream: more commits ahead than listed keep the shared lane blank"] = function()
  eq(upstream({ c("a2", "a1"), c("a1", "a0") }, {}, { "a2", "a1" }), { "  ●", "  ●" })
end

T["upstream: the incoming lane passes the rows between dashed"] = function()
  -- an incoming lane passing a row is dashed
  eq(upstream({ c("b", "o"), c("o") }, { c("m", "r1", "x"), c("x", "b"), c("r1", "b") })[2], "  ┆ ◌")
end

T["upstream: an incoming merge stays in incoming lanes and ends in HEAD"] = function()
  -- the remote merged x (also only on the remote) into r1
  eq(upstream({ c("b", "o"), c("o") }, { c("m", "r1", "x"), c("x", "b"), c("r1", "b") }), {
    "  ◌┄╮",
    "  ┆ ◌",
    "  ◌ ┆",
    "●┄┴┄╯",
    "●",
  })
end

T["upstream: colours and the side of each row"] = function()
  local list, opts = graph.upstream({ c("a1", "b"), c("b") }, { c("r1", "b") }, { a1 = true })
  local g = graph.layout(list, opts)
  eq(g.rows[1].side, "behind")
  eq(g.rows[1].segs[5], { "◌", "GitlabGitGraphBehind" })
  eq(g.rows[2].side, "ahead")
  eq(g.rows[2].segs[3], { "●", "GitlabGitGraphAhead" })
  eq(g.rows[2].segs[4], { "┄", "GitlabGitGraphBehind" })
  eq(g.rows[3].side, nil)
  eq(g.rows[3].segs[1], { "●", "GitlabGitGraph1" })
  eq(g.rows[3].segs[3], { "╯", "GitlabGitGraphAhead" })
end

T["upstream: a side branch with a name, not pushed either, has its own colour"] = function()
  local list, opts = graph.upstream({ c("m", "b", "t"), on("topic", c("t", "b")), c("b") }, {}, { m = true, t = true })
  local g = graph.layout(list, opts)
  eq(g.rows[1].hl, "GitlabGitGraphAhead")
  -- not the 2nd lane colour, which looks like the one of the commits ahead
  eq(g.rows[2].hl, "GitlabGitGraph3")
end

T["marks only (a log of every branch): lanes keep a colour of their own"] = function()
  local list, opts = { c("r", "h"), c("h", "b"), c("b") }, { side = { r = "behind" }, marks_only = true }
  eq(draw(list, opts), { "◌", "●", "●" })
  eq(vim.tbl_map(function(r)
    return r.hl
  end, graph.layout(list, opts).rows), { "GitlabGitGraph1", "GitlabGitGraph1", "GitlabGitGraph1" })
end

return T
