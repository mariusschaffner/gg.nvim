--- The rebase editor's header, rows and footer label. Pure.
---
---   pick    ● 9f1e2d3  Add the parser                         2h
---   fixup   ┃ 7a6b5c4  wip                                    3h
---   pick    ● 3c4d5e6  Tests for the parser                   4h
---   drop    ╳ 1a2b3c4  debug logging                          5h
---   reword  ● 0f9e8d7  Fix a typo in the README           ⇡   6h
---           ○ a1b2c3d  main  The base
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local header = require("gg.ui.detail.header")
local line = require("gg.ui.lib.line")
local model = require("gg.ui.git.rebase.model")
local text = require("gg.ui.lib.text")

local M = {}

M.ACTION_WIDTH = 7
M.AGE_WIDTH = 4
--- From this width on a row with a new message shows the old one below it.
M.WAS_WIDTH = 100
--- At most this many left-out commits are named in the header.
M.LEFT_OUT_NAMED = 3

M.ACTION_HL = {
  pick = "GitlabGitRebasePick",
  reword = "GitlabGitRebaseReword",
  squash = "GitlabGitRebaseSquash",
  fixup = "GitlabGitRebaseSquash",
  drop = "GitlabGitRebaseDrop",
}

---@class gg.ui.git.RebaseData
---@field root string
---@field mode "onto"|"above"|"root" onto another commit, history above a commit, every commit
---@field onto_name string|nil the ref the commits go onto ("main")
---@field range gg.git.RebaseRange
---@field plan gg.ui.git.RebasePlan
---@field dirty boolean local changes (stashed for the rebase)
---@field now integer
---@field busy boolean|nil the rebase runs
---@field err string|nil the last failure

local function plural(n, one, many)
  return ("%d %s"):format(n, n == 1 and one or (many or (one .. "s")))
end

local function pushed_count(data)
  local n = 0
  for _, r in ipairs(data.plan.rows) do
    if data.range.pushed[r.commit.sha] then
      n = n + 1
    end
  end
  return n
end

--- What the border's right label says: "topic onto main", "topic · history
--- above 1a2b3c4", "topic · every commit".
---@param data gg.ui.git.RebaseData
---@return string
function M.target_label(data)
  local branch = data.range.branch or "HEAD"
  if data.mode == "root" then
    return branch .. " · every commit"
  end
  local onto = data.range.onto
  if data.mode == "above" then
    return branch .. " · history above " .. (onto and onto.short_sha or "?")
  end
  return branch .. " onto " .. (data.onto_name or (onto and onto.short_sha) or "?")
end

--- The header: what is replayed where, what git leaves out, local changes.
---@param data gg.ui.git.RebaseData
---@param width integer
---@return gg.ui.Doc
---@return gg.ui.Chunk[] title
function M.header(data, width)
  local d = doc.new()
  local r = data.range
  local l = line.new():add(" "):add("⎇ ", "GitlabDetailMuted"):add(r.branch or "detached", "GitlabGitHead"):add("  ")
  l:add(plural(#data.plan.rows, "commit"))
  if data.mode == "root" then
    l:add(", every commit of the branch", "GitlabDetailMuted")
  elseif r.onto then
    l:add(data.mode == "above" and " above " or " onto ", "GitlabDetailMuted")
    l:add(r.onto.short_sha, "GitlabSha")
    if data.mode == "onto" and data.onto_name then
      l:add(" "):add(data.onto_name, "GitlabBranchSource")
    else
      l:add(" "):add(text.truncate(r.onto.subject, 40), "GitlabDetailMuted")
    end
  end
  local pushed = pushed_count(data)
  if pushed > 0 then
    l:add(" · ", "GitlabDetailMuted")
    l:add(("%d pushed to %s ⚠"):format(pushed, r.upstream_branch or "the upstream"), "GitlabGitRebaseWarn")
  end
  d:line(l)
  if #r.left_out > 0 then
    local names = {}
    for i = 1, math.min(#r.left_out, M.LEFT_OUT_NAMED) do
      local c = r.left_out[i]
      table.insert(names, c.short_sha .. " " .. c.subject)
    end
    if #r.left_out > M.LEFT_OUT_NAMED then
      table.insert(names, ("and %d more"):format(#r.left_out - M.LEFT_OUT_NAMED))
    end
    local lead = ("%s already in %s %s left out: "):format(
      plural(#r.left_out, "commit"),
      data.onto_name or (r.onto and r.onto.short_sha) or "the target",
      #r.left_out == 1 and "is" or "are"
    )
    d:text(" " .. text.truncate(lead .. table.concat(names, ", "), math.max(1, width - 2)), "GitlabDetailMuted")
  end
  if data.dirty then
    d:text(" Local changes are stashed during the rebase and restored after (autostash)", "GitlabDetailMuted")
  end
  local name = data.root:match("([^/]+)/*$") or data.root
  local title = header.border_title(width, "git › " .. name .. " › ", "rebase", { { M.target_label(data) } })
  return d, title
end

-- the graph cell of row `j`: ● kept, ┃ folds into a commit below, ╳ dropped
local function glyph(plan, j)
  local a = plan.rows[j].action
  if a == "drop" then
    return "╳", "GitlabGitRebaseDrop"
  elseif a == "squash" or a == "fixup" then
    return "┃", "GitlabGitRebaseSquash"
  end
  return "●", "GitlabGitGraph1"
end

--- One row of the plan, exactly `width` cells.
---@param data gg.ui.git.RebaseData
---@param j integer
---@param width integer
---@param moved boolean
---@return gg.ui.Line
function M.row(data, j, width, moved)
  local plan = data.plan
  local r = plan.rows[j]
  local c = r.commit
  local l = line.new():add(" ")
  l:cell(r.action, M.ACTION_WIDTH, M.ACTION_HL[r.action] ~= "GitlabGitRebasePick" and M.ACTION_HL[r.action] or nil)
  l:add(" ")
  local g, ghl = glyph(plan, j)
  l:add(g, ghl):add(" ")
  l:add(moved and "↕" or " ", "GitlabGitRebaseMoved")
  l:add(c.short_sha, "GitlabSha"):add("  ")
  local msg = model.new_message(plan, j)
  local subject, shl = c.subject, nil
  if r.action == "drop" then
    shl = "GitlabGitRebaseDrop"
  elseif msg then
    subject, shl = vim.trim(msg:match("^[^\n]*") or ""), "GitlabGitRebaseReword"
  elseif model.needs_message(plan, j) then
    subject, shl = c.subject .. " (no message yet)", "GitlabGitRebaseWarn"
  end
  local age = format.age(c.committed_at, data.now)
  local tail = 2 + 1 + 1 + M.AGE_WIDTH
  l:cell(subject, math.max(1, width - l.cells - tail), shl)
  l:add("  ")
  l:add(data.range.pushed[c.sha] and "⇡" or " ", "GitlabGitRebaseWarn")
  l:add(" ")
  l:add(string.rep(" ", math.max(0, M.AGE_WIDTH - text.width(age))))
  l:add(age, "GitlabDetailMuted")
  return l
end

--- The rows: `{ kind = "row", index }` per commit (a `{ kind = "was",
--- index }` line under a row with a new message on a wide window), then
--- `{ kind = "base" }` for the commit they go onto.
---@param data gg.ui.git.RebaseData
---@param width integer
---@return gg.ui.Doc
function M.content(data, width)
  local d = doc.new()
  local plan = data.plan
  local moved = model.moved(plan)
  local lead = string.rep(" ", 1 + M.ACTION_WIDTH + 1 + 2 + 1)
  for j, r in ipairs(plan.rows) do
    d:line(M.row(data, j, width, moved[j] == true), { kind = "row", index = j })
    if width >= M.WAS_WIDTH and model.new_message(plan, j) then
      d:text(lead .. string.rep(" ", #r.commit.short_sha + 2) .. "was: " .. text.truncate(r.commit.subject, math.max(1, width - #lead - 20)), "GitlabDetailMuted", { kind = "was", index = j })
    end
  end
  local onto = data.range.onto
  if onto and data.mode ~= "root" then
    local l = line.new():add(lead:sub(1, #lead - 3)):add("○", "GitlabDetailMuted"):add("  ")
    l:add(onto.short_sha, "GitlabSha"):add("  ")
    if data.mode == "onto" and data.onto_name then
      l:add(data.onto_name, "GitlabBranchSource"):add("  ")
    end
    l:add(text.truncate(onto.subject, math.max(1, width - l.cells - 1)), "GitlabDetailMuted")
    d:line(l, { kind = "base" })
  elseif data.mode == "root" then
    d:line(line.new():add(lead:sub(1, #lead - 3)):add("○", "GitlabDetailMuted"):add("  "):add("the start of the history", "GitlabDetailMuted"), { kind = "base" })
  end
  return d
end

--- The footer's right label: the plan's summary and the start key, or
--- what is going on.
---@param data gg.ui.git.RebaseData
---@param start_key string|nil
---@return gg.ui.Chunk[]
function M.footer_right(data, start_key)
  if data.busy then
    return { { " rebasing… ", "GitlabCreateHint" } }
  end
  local out = { { " " .. model.summary_text(model.summary(data.plan)), "GitlabDetailMuted" } }
  if data.err then
    out = { { " " .. data.err, "GitlabCreateError" } }
  end
  if start_key then
    table.insert(out, { " · ", "GitlabDetailMuted" })
    table.insert(out, { "[" .. start_key .. "]", "GitlabHintKey" })
    table.insert(out, { " Start ", "GitlabHintText" })
  else
    table.insert(out, { " ", "GitlabDetailMuted" })
  end
  return out
end

return M
