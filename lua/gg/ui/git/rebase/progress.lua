--- The rebase in progress, as rows of the status view. Pure.
---
---   ▾ Rebasing topic onto 1a2b3c4  3/5
---      ✓ 9f1e2d3  Add the parser
---      ✓ 3c4d5e6  Tests for the parser
---      ▶ 0f9e8d7  Fix a typo in the README        conflict · 1 file
---      ○ 2b3c4d5  More docs
---      ○ 5e6f7a8  fixup  wip
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")

local M = {}

---@class gg.ui.git.RebaseProgressItem
---@field state "done"|"current"|"todo"
---@field step gg.git.RebaseTodoStep
---@field reason string|nil why git stopped (the current step)

--- Done and total commits, as git counts them in gg's terms (steps with a
--- commit).
---@param st gg.git.RebaseState
---@return integer done
---@return integer total
function M.counts(st)
  if st.backend == "apply" then
    return st.current or 0, st.total or 0
  end
  local done, total = 0, 0
  for _, s in ipairs(st.done) do
    if s.sha then
      done = done + 1
    end
  end
  total = done
  for _, s in ipairs(st.todo) do
    if s.sha then
      total = total + 1
    end
  end
  return done, total
end

--- The section's title: "Rebasing topic onto 1a2b3c4".
---@param st gg.git.RebaseState
---@return string
function M.title(st)
  local t = "Rebasing " .. (st.branch or "HEAD")
  if st.onto and st.onto ~= "" then
    t = t .. " onto " .. st.onto:sub(1, 7)
  end
  return t
end

--- The section's count: "3/5".
---@param st gg.git.RebaseState
---@return string
function M.count(st)
  local done, total = M.counts(st)
  return ("%d/%d"):format(done, total)
end

--- Why git stopped at the current step.
---@param step gg.git.RebaseTodoStep|nil
---@param conflicts integer conflicted files
---@return string
function M.reason(step, conflicts)
  if conflicts > 0 then
    return ("conflict · %d %s"):format(conflicts, conflicts == 1 and "file" or "files")
  end
  local a = step and step.action
  if a == "edit" then
    return "stopped to edit"
  elseif a == "break" then
    return "stopped (break)"
  elseif a == "exec" then
    return "the command failed"
  end
  return "stopped here"
end

--- The rows: the steps done (the last one is where git stopped), then the
--- steps still to do.
---@param st gg.git.RebaseState
---@param conflicts integer conflicted files
---@return gg.ui.git.RebaseProgressItem[]
function M.items(st, conflicts)
  local out = {}
  for i, s in ipairs(st.done) do
    local last = i == #st.done
    table.insert(out, { state = last and "current" or "done", step = s, reason = last and M.reason(s, conflicts) or nil })
  end
  for _, s in ipairs(st.todo) do
    table.insert(out, { state = "todo", step = s })
  end
  return out
end

local MARK = {
  done = { "✓", "GitlabGitRebaseDone" },
  current = { "▶", "GitlabGitRebaseStopped" },
  todo = { "○", "GitlabDetailMuted" },
}

--- One row, exactly `width` cells.
---@param it gg.ui.git.RebaseProgressItem
---@param width integer
---@return gg.ui.Line
function M.line(it, width)
  local s = it.step
  local l = line.new():add("    ")
  local m = MARK[it.state]
  l:add(m[1], m[2]):add(" ")
  local dim = it.state == "done" and "GitlabGitRebaseDone" or nil
  if s.sha then
    l:add(s.sha:sub(1, 7), "GitlabSha"):add("  ")
    if s.action ~= "pick" then
      l:add(s.action, "GitlabGitRebaseSquash"):add("  ")
    end
  else
    l:add(s.action, "GitlabGitRebaseSquash"):add("  ")
  end
  local subject = s.sha and (s.subject or "") or (s.arg or "")
  if s.reworded then
    subject = subject .. (subject ~= "" and " " or "") .. "(new message)"
  end
  local reason = it.reason
  local room = math.max(1, width - l.cells - (reason and (text.width(reason) + 2) or 0))
  l:cell(subject, room, dim)
  if reason then
    l:add("  "):add(reason, "GitlabGitRebaseStopped")
  end
  return l
end

return M
