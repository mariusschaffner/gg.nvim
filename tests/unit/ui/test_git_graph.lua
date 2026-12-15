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
  eq(draw({ c("c", "b"), c("b", "a"), c("a") }), { "•", "•", "•" })
end

T["a merge opens a lane for its second parent; the fork point closes it"] = function()
  -- D - M(C, B); B and C both from A (the repository of git's own example)
  eq(draw({ c("d", "m"), c("m", "c", "b"), c("b", "a"), c("c", "a"), c("a") }), {
    "•",
    "◦─╮",
    "│ •",
    "• │",
    "•─╯",
  })
end

T["two branch heads (a log of every branch) and their fork point"] = function()
  eq(draw({ c("x", "a"), c("y", "a"), c("a") }), {
    "•",
    "│ •",
    "•─╯",
  })
end

T["a merge whose second parent already has a lane joins it"] = function()
  -- y waits for b in lane 2; the merge m (b as second parent) joins that lane
  eq(draw({ c("y", "b"), c("m", "a", "b"), c("b", "a"), c("a") }), {
    "•",
    "├─◦",
    "• │",
    "•─╯",
  })
end

T["a lane crossing a merge line passes over it"] = function()
  eq(draw({ c("a", "m"), c("b", "s"), c("m", "x", "z") })[3], "◦─│─╮")
end

T["a line that goes on past a lane joining or branching: tees"] = function()
  -- d's lane joins the merge m on the right; m's second parent q takes the
  -- free column between them
  eq(draw({ c("a", "m"), c("b", "x"), c("d", "m"), c("x"), c("m", "p", "q") })[5], "◦─┬─╯")
  -- e joins m in column 2, m's second parent goes past it to column 3
  eq(draw({ c("a", "m"), c("e", "m"), c("m", "p", "q") })[3], "◦─┴─╮")
  eq(graph.layout({ c("a", "m"), c("e", "m"), c("m", "p", "q") }).cells, 5)
end

T["lanes whose commits are not listed go on to the end"] = function()
  eq(draw({ c("m", "a", "b"), c("a", "o") }), { "◦─╮", "• │" })
end

T["colours: commits one per lane, cycling; lines muted; rows know their width and lane"] = function()
  local g = graph.layout({ c("m", "a", "b"), c("b", "a"), c("a") })
  eq(g.lanes, 2)
  eq(g.rows[1].segs[1], { "◦", "GitlabGitGraph1" })
  eq(g.rows[1].segs[3], { "╮", "GitlabGitGraphLine" })
  eq(g.rows[2].segs[1], { "│", "GitlabGitGraphLine" })
  eq(g.rows[2].segs[3], { "•", "GitlabGitGraph2" })
  eq(g.rows[2].col, 2)
  eq(g.rows[2].width, 3)
  eq(g.rows[3].segs[3], { "╯", "GitlabGitGraphLine" })
  eq(g.rows[3].segs[2], { "─", "GitlabGitGraphLine" })
end

T["more lanes than drawn end with an ellipsis"] = function()
  local saved = graph.MAX_LANES
  graph.MAX_LANES = 2
  local rows = draw({ c("a", "x"), c("b", "x"), c("d", "x") })
  graph.MAX_LANES = saved
  eq(rows[2], "│ •")
  eq(rows[3], "│ │…•")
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
    "  •",
    "  •",
    "•─╯",
    "•",
  })
end

T["upstream: commits not pulled come down from the top into HEAD"] = function()
  eq(upstream({ c("b", "o"), c("o") }, { c("r2", "r1"), c("r1", "b") }), {
    "  ◌",
    "  ◌",
    "•┄╯",
    "•",
  })
end

T["upstream: diverged, the incoming lane ends in HEAD, the pushed lane in the base"] = function()
  eq(upstream({ c("a2", "a1"), c("a1", "b"), c("b", "o"), c("o") }, { c("r2", "r1"), c("r1", "b") }, { "a2", "a1" }), {
    "    ◌",
    "    ◌",
    "  •┄╯",
    "  •",
    "•─╯",
    "•",
  })
end

T["upstream: more commits ahead than listed keep the shared lane blank"] = function()
  eq(upstream({ c("a2", "a1"), c("a1", "a0") }, {}, { "a2", "a1" }), { "  •", "  •" })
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
    "•┄┴┄╯",
    "•",
  })
end

T["upstream: colours and the side of each row"] = function()
  local list, opts = graph.upstream({ c("a1", "b"), c("b") }, { c("r1", "b") }, { a1 = true })
  local g = graph.layout(list, opts)
  eq(g.rows[1].side, "behind")
  eq(g.rows[1].segs[5], { "◌", "GitlabGitGraphBehind" })
  eq(g.rows[2].side, "ahead")
  eq(g.rows[2].segs[3], { "•", "GitlabGitGraphAhead" })
  eq(g.rows[2].segs[4], { "┄", "GitlabGitGraphBehind" })
  eq(g.rows[3].side, nil)
  eq(g.rows[3].segs[1], { "•", "GitlabGitGraph1" })
  eq(g.rows[3].segs[3], { "╯", "GitlabGitGraphAhead" })
end

T["colours only (a log of every branch): sides without lanes of their own"] = function()
  local g = graph.layout({ c("r", "h"), c("h", "b"), c("b") }, { side = { r = "behind", h = "ahead" } })
  eq(draw({ c("r", "h"), c("h", "b"), c("b") }, { side = { r = "behind", h = "ahead" } }), { "◌", "•", "•" })
  eq(g.rows[1].segs[1][2], "GitlabGitGraphBehind")
  eq(g.rows[2].segs[1][2], "GitlabGitGraphAhead")
  eq(g.rows[3].segs[1][2], "GitlabGitGraph1")
end

return T
