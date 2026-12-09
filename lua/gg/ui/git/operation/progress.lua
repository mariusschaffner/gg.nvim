--- The operation in progress (a rebase, a merge, a cherry-pick or a
--- revert), as rows of the status view, and the words gg says about it.
--- Pure.
---
---   ▾ Rebasing topic onto 1a2b3c4  3/5
---      ✓ 9f1e2d3  Add the parser
---      ▶ 0f9e8d7  Fix a typo in the README        conflict · 1 file
---      ○ 2b3c4d5  More docs
---
---   ▾ Merging topic into main  3 commits
---      ● 9f1e2d3  Add the parser                  conflict · 1 file
---      ● 3c4d5e6  Tests for the parser
---
---   ▾ Cherry-picking onto main  2/3
---      ▶ 0f9e8d7  Fix a typo in the README        conflict · 1 file
---      ○ 2b3c4d5  More docs
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")

local M = {}

--- How gg names each kind in a sentence ("the merge").
M.NOUN = { rebase = "rebase", merge = "merge", cherry_pick = "cherry-pick", revert = "revert" }

-- the status header's word ("rebasing 2/3")
local VERB = { rebase = "rebasing", merge = "merging", cherry_pick = "cherry-picking", revert = "reverting" }

---@class gg.ui.git.ProgressStep one row's commit
---@field action string "pick", "revert", "commit" (a commit a merge brings in), or a rebase action
---@field sha string|nil
---@field subject string|nil
---@field reworded boolean|nil a rebase step whose message gg sets
---@field arg string|nil a rebase step without a commit (exec, break)

---@class gg.ui.git.ProgressItem
---@field state "done"|"current"|"todo"|"incoming"
---@field step gg.ui.git.ProgressStep
---@field reason string|nil why git stopped (on the row where it stopped)

local function short(sha)
  return (sha or ""):sub(1, 7)
end

--- The rebase in progress as an operation (`gg.git.rebase` reads a
--- `gg.git.RebaseState`).
---@param st gg.git.RebaseState
---@return gg.git.Operation
function M.from_rebase(st)
  return { kind = "rebase", branch = st.branch, rebase = st, heads = {}, incoming = {}, incoming_total = 0, todo = {}, done = 0, total = 0 }
end

--- Done and total commits of a rebase, in gg's terms (steps with a commit).
---@param st gg.git.RebaseState
---@return integer done
---@return integer total
function M.rebase_counts(st)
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

--- The section's title: "Rebasing topic onto 1a2b3c4", "Merging topic into
--- main", "Cherry-picking onto main", "Reverting on main".
---@param op gg.git.Operation
---@return string
function M.title(op)
  local branch = op.branch or "HEAD"
  if op.kind == "rebase" then
    local st = op.rebase
    local t = "Rebasing " .. (st.branch or "HEAD")
    if st.onto and st.onto ~= "" then
      t = t .. " onto " .. short(st.onto)
    end
    return t
  elseif op.kind == "merge" then
    return ("Merging %s into %s"):format(op.name or (op.heads[1] and short(op.heads[1])) or "a commit", branch)
  elseif op.kind == "cherry_pick" then
    return "Cherry-picking onto " .. branch
  end
  return "Reverting on " .. branch
end

--- The section's count: "3/5" (the commit stopped at / all), or for a
--- merge the commits it brings in ("3 commits").
---@param op gg.git.Operation
---@return string
function M.count(op)
  if op.kind == "rebase" then
    return ("%d/%d"):format(M.rebase_counts(op.rebase))
  elseif op.kind == "merge" then
    local n = op.incoming_total or 0
    return ("%d %s"):format(n, n == 1 and "commit" or "commits")
  end
  local at = op.done + (op.current and 1 or 0)
  return ("%d/%d"):format(at, op.total)
end

--- The status header's word: "rebasing 2/3", "merging", "cherry-picking
--- 1/3", "reverting 1/1".
---@param op gg.git.Operation
---@return string
function M.status_word(op)
  if op.kind == "merge" then
    return VERB.merge
  end
  return VERB[op.kind] .. " " .. M.count(op)
end

--- Why git stopped at a step.
---@param kind gg.git.OperationKind
---@param step gg.ui.git.ProgressStep|nil
---@param conflicts integer conflicted files
---@return string
function M.reason(kind, step, conflicts)
  if conflicts > 0 then
    return ("conflict · %d %s"):format(conflicts, conflicts == 1 and "file" or "files")
  end
  if kind ~= "rebase" then
    return kind == "merge" and "ready to commit" or "ready to continue"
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

--- The rows: for a rebase the steps done (the last one is where git
--- stopped) and the steps still to do; for a merge the commits it brings
--- in; for a cherry-pick or revert the commit git stopped at and the ones
--- still to do.
---@param op gg.git.Operation
---@param conflicts integer conflicted files
---@return gg.ui.git.ProgressItem[]
function M.items(op, conflicts)
  local out = {}
  if op.kind == "rebase" then
    local st = op.rebase
    for i, s in ipairs(st.done) do
      local last = i == #st.done
      table.insert(out, { state = last and "current" or "done", step = s, reason = last and M.reason("rebase", s, conflicts) or nil })
    end
    for _, s in ipairs(st.todo) do
      table.insert(out, { state = "todo", step = s })
    end
    return out
  end
  if op.kind == "merge" then
    for i, c in ipairs(op.incoming) do
      table.insert(out, {
        state = "incoming",
        step = { action = "commit", sha = c.sha, subject = c.subject },
        reason = i == 1 and M.reason("merge", nil, conflicts) or nil,
      })
    end
    if #out == 0 and op.heads[1] then
      out[1] = { state = "current", step = { action = "commit", sha = op.heads[1], subject = op.message }, reason = M.reason("merge", nil, conflicts) }
    end
    return out
  end
  if op.current then
    table.insert(out, { state = "current", step = op.current, reason = M.reason(op.kind, op.current, conflicts) })
  end
  for i, s in ipairs(op.todo) do
    -- nothing stopped (the commit was made by hand): the next one is where it goes on
    table.insert(out, { state = "todo", step = s, reason = (not op.current and i == 1) and "next" or nil })
  end
  return out
end

--- The commit the operation stopped at, as "1a2b3c4 Subject" (nil when
--- there is none to name).
---@param op gg.git.Operation|nil
---@return string|nil
function M.at(op)
  local s
  if not op then
    return nil
  elseif op.kind == "rebase" then
    s = op.rebase.done[#op.rebase.done]
  elseif op.kind == "merge" then
    return nil
  else
    s = op.current
  end
  if not s or not s.sha then
    return nil
  end
  return short(s.sha) .. (s.subject and (" " .. s.subject) or "")
end

--- The notice after `continue` or `skip` (or a rebase gg started) stopped:
--- "Conflict in 1a2b3c4 Subject: resolve it, then [c] continue in the
--- status".
---@param res gg.git.OperationResult
---@param continue_key string|nil
---@return string
function M.stop_notice(res, continue_key)
  local op = res.state
  local k = continue_key and ("[" .. continue_key .. "] continue") or "continue"
  local at = M.at(op)
  local noun = op and M.NOUN[op.kind] or "operation"
  if res.conflict then
    return ("Conflict in %s: resolve it, then %s in the status"):format(at or ("the " .. noun), k)
  end
  return ("The %s stopped%s: %s · %s in the status"):format(noun, at and (" at " .. at) or "", res.message or "stopped", k)
end

--- The notice once the operation is over: "Rebase finished", "Merge
--- committed", "Cherry-pick finished", "Revert finished".
---@param kind gg.git.OperationKind
---@return string
function M.done_notice(kind)
  if kind == "merge" then
    return "Merge committed"
  end
  local noun = M.NOUN[kind] or "operation"
  return noun:sub(1, 1):upper() .. noun:sub(2) .. " finished"
end

local MARK = {
  done = { "✓", "GitlabGitRebaseDone" },
  current = { "▶", "GitlabGitRebaseStopped" },
  todo = { "○", "GitlabDetailMuted" },
  incoming = { "●", "GitlabGitRebasePick" },
}

-- actions shown before the subject (a plain pick or merged commit is not)
local PLAIN = { pick = true, commit = true }

--- One row, exactly `width` cells.
---@param it gg.ui.git.ProgressItem
---@param width integer
---@return gg.ui.Line
function M.line(it, width)
  local s = it.step
  local l = line.new():add("    ")
  local m = MARK[it.state]
  l:add(m[1], m[2]):add(" ")
  local dim = it.state == "done" and "GitlabGitRebaseDone" or nil
  if s.sha then
    l:add(short(s.sha), "GitlabSha"):add("  ")
    if not PLAIN[s.action] then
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
