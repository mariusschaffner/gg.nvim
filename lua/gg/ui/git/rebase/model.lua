--- The plan of the rebase editor: one row per commit, newest first, each
--- with an action. Pure.
---
--- `squash` and `fixup` fold a commit into the next kept commit below it
--- (older; `pick` or `reword`), past drops and other folds. A kept commit
--- has a new message when it is reworded or something is squashed into it
--- (`row.message`). Every change can be undone and redone.
local M = {}

M.ACTIONS = { "pick", "reword", "squash", "fixup", "drop" }

local KEEP = { pick = true, reword = true }
local FOLD = { squash = true, fixup = true }

---@class gg.ui.git.RebaseRow
---@field commit gg.git.Commit
---@field action gg.git.RebaseAction
---@field message string|nil the new message
---@field orig integer the row's place in the original order
---@field touched boolean|nil the user moved this row (it is the one marked as moved)

---@class gg.ui.git.RebasePlan
---@field rows gg.ui.git.RebaseRow[] newest first
---@field undos table[] snapshots before each change
---@field redos table[]

--- A plan with every commit on `pick`.
---@param commits gg.git.Commit[] newest first
---@return gg.ui.git.RebasePlan
function M.new(commits)
  local rows = {}
  for i, c in ipairs(commits) do
    rows[i] = { commit = c, action = "pick", orig = i }
  end
  return { rows = rows, undos = {}, redos = {} }
end

--- The full message of a commit: subject, blank line, body.
---@param c gg.git.Commit
---@return string
function M.commit_message(c)
  if c.body and c.body ~= "" then
    return c.subject .. "\n\n" .. c.body
  end
  return c.subject
end

local function snapshot(plan)
  local out = {}
  for i, r in ipairs(plan.rows) do
    out[i] = { r = r, action = r.action, message = r.message, touched = r.touched }
  end
  return out
end

local function restore(plan, snap)
  local rows = {}
  for i, s in ipairs(snap) do
    s.r.action, s.r.message, s.r.touched = s.action, s.message, s.touched
    rows[i] = s.r
  end
  plan.rows = rows
end

local function same(a, b)
  if #a ~= #b then
    return false
  end
  for i = 1, #a do
    if a[i].r ~= b[i].r or a[i].action ~= b[i].action or a[i].message ~= b[i].message then
      return false
    end
  end
  return true
end

-- run `fn` as one change: undone as a whole, reverted when it fails
local function change(plan, fn)
  local before = snapshot(plan)
  local ok, err = fn()
  if not ok then
    restore(plan, before)
    return err
  end
  err = M.fold_error(plan)
  if err then
    restore(plan, before)
    return err
  end
  if not same(before, snapshot(plan)) then
    table.insert(plan.undos, before)
    plan.redos = {}
  end
  return nil
end

--- The row that row `i` folds into (the next kept row below it), or nil.
---@param plan gg.ui.git.RebasePlan
---@param i integer
---@return integer|nil
function M.target(plan, i)
  for j = i + 1, #plan.rows do
    if KEEP[plan.rows[j].action] then
      return j
    end
  end
  return nil
end

--- The rows that fold into row `j`, nearest first.
---@param plan gg.ui.git.RebasePlan
---@param j integer
---@return integer[]
function M.folded(plan, j)
  local out = {}
  if not KEEP[plan.rows[j].action] then
    return out
  end
  for i = j - 1, 1, -1 do
    local a = plan.rows[i].action
    if KEEP[a] then
      break
    end
    if FOLD[a] then
      table.insert(out, i)
    end
  end
  return out
end

--- True when row `j` is a kept commit whose message is written in the
--- plan: a reword, or a commit something is squashed into.
---@param plan gg.ui.git.RebasePlan
---@param j integer
---@return boolean
function M.needs_message(plan, j)
  local r = plan.rows[j]
  if r.action == "reword" then
    return true
  end
  if r.action ~= "pick" then
    return false
  end
  for _, i in ipairs(M.folded(plan, j)) do
    if plan.rows[i].action == "squash" then
      return true
    end
  end
  return false
end

--- The message a row ends up with, or nil when it keeps its own.
---@param plan gg.ui.git.RebasePlan
---@param j integer
---@return string|nil
function M.new_message(plan, j)
  if M.needs_message(plan, j) then
    return plan.rows[j].message
  end
  return nil
end

--- The message to start from when writing row `j`'s: its new message, else
--- its own followed by the messages of the commits squashed into it, oldest
--- first.
---@param plan gg.ui.git.RebasePlan
---@param j integer
---@return string
function M.draft(plan, j)
  local r = plan.rows[j]
  if r.message then
    return r.message
  end
  local parts = { M.commit_message(r.commit) }
  for _, i in ipairs(M.folded(plan, j)) do
    if plan.rows[i].action == "squash" then
      table.insert(parts, M.commit_message(plan.rows[i].commit))
    end
  end
  return table.concat(parts, "\n\n")
end

--- The first fold without a kept row below it, as a message; nil when
--- every fold has one.
---@param plan gg.ui.git.RebasePlan
---@return string|nil
function M.fold_error(plan)
  for i, r in ipairs(plan.rows) do
    if FOLD[r.action] and not M.target(plan, i) then
      return "Nothing below to fold into"
    end
  end
  return nil
end

--- What still has to be done before the plan can start: a fold without a
--- commit below, a row whose message is not written yet (its index).
---@param plan gg.ui.git.RebasePlan
---@return string|nil message
---@return integer|nil row
function M.validate(plan)
  local err = M.fold_error(plan)
  if err then
    return err, nil
  end
  for j, r in ipairs(plan.rows) do
    if M.needs_message(plan, j) and (not r.message or vim.trim(r.message) == "") then
      return ("Write the message of %s ([m])"):format(r.commit.short_sha), j
    end
  end
  return nil, nil
end

--- Set the action of rows `first..last` (one change).
---@param plan gg.ui.git.RebasePlan
---@param first integer
---@param last integer
---@param action gg.git.RebaseAction
---@return string|nil err
function M.set(plan, first, last, action)
  return change(plan, function()
    for i = first, last do
      local r = plan.rows[i]
      if r then
        r.action = action
      end
    end
    return true
  end)
end

--- Set the new message of row `j` (one change).
---@param plan gg.ui.git.RebasePlan
---@param j integer
---@param message string|nil
---@param action? gg.git.RebaseAction also set the action (e.g. "reword")
---@return string|nil err
function M.set_message(plan, j, message, action)
  return change(plan, function()
    local r = plan.rows[j]
    if not r then
      return false, "No commit here"
    end
    r.message = message
    if action then
      r.action = action
    end
    return true
  end)
end

--- Move rows `first..last` by `delta` (negative: up, newer). Returns the
--- new first row.
---@param plan gg.ui.git.RebasePlan
---@param first integer
---@param last integer
---@param delta integer
---@return integer|nil first
---@return string|nil err
function M.move(plan, first, last, delta)
  local n = #plan.rows
  local to = math.max(1, math.min(n - (last - first), first + delta))
  if to == first then
    return first, nil
  end
  local err = change(plan, function()
    local block = {}
    for i = last, first, -1 do
      table.insert(block, 1, table.remove(plan.rows, i))
    end
    for k, r in ipairs(block) do
      r.touched = true
      table.insert(plan.rows, to + k - 1, r)
    end
    return true
  end)
  if err then
    return nil, err
  end
  return to, nil
end

--- Undo the last change. False when there is none.
---@param plan gg.ui.git.RebasePlan
---@return boolean
function M.undo(plan)
  local snap = table.remove(plan.undos)
  if not snap then
    return false
  end
  table.insert(plan.redos, snapshot(plan))
  restore(plan, snap)
  return true
end

--- Redo the last undone change. False when there is none.
---@param plan gg.ui.git.RebasePlan
---@return boolean
function M.redo(plan)
  local snap = table.remove(plan.redos)
  if not snap then
    return false
  end
  table.insert(plan.undos, snapshot(plan))
  restore(plan, snap)
  return true
end

--- Back to the start: every row on pick, the original order (one change).
---@param plan gg.ui.git.RebasePlan
function M.reset(plan)
  change(plan, function()
    table.sort(plan.rows, function(a, b)
      return a.orig < b.orig
    end)
    for _, r in ipairs(plan.rows) do
      r.action, r.message, r.touched = "pick", nil, nil
    end
    return true
  end)
end

--- The rows that changed place: those outside the longest run that kept
--- its order (moving one commit marks only that one; between runs as long,
--- the rows the user moved are the ones marked).
---@param plan gg.ui.git.RebasePlan
---@return table<integer, boolean> row index -> moved
function M.moved(plan)
  local rows = plan.rows
  local n = #rows
  -- score: rows kept in order, then untouched rows among them
  local function weight(i)
    return rows[i].touched and 1000 or 1001
  end
  local len, prev = {}, {}
  local best = 0
  for i = 1, n do
    len[i], prev[i] = weight(i), nil
    for j = 1, i - 1 do
      if rows[j].orig < rows[i].orig and len[j] + weight(i) > len[i] then
        len[i], prev[i] = len[j] + weight(i), j
      end
    end
    if best == 0 or len[i] > len[best] then
      best = i
    end
  end
  local keep = {}
  local at = best ~= 0 and best or nil
  while at do
    keep[at] = true
    at = prev[at]
  end
  local out = {}
  for i = 1, n do
    if not keep[i] then
      out[i] = true
    end
  end
  return out
end

---@class gg.ui.git.RebaseSummary
---@field dropped integer
---@field squashed integer squash and fixup
---@field reworded integer kept commits with a new message
---@field moved integer
---@field changes integer all of the above

--- What the plan changes.
---@param plan gg.ui.git.RebasePlan
---@return gg.ui.git.RebaseSummary
function M.summary(plan)
  local s = { dropped = 0, squashed = 0, reworded = 0, moved = 0 }
  for j, r in ipairs(plan.rows) do
    if r.action == "drop" then
      s.dropped = s.dropped + 1
    elseif FOLD[r.action] then
      s.squashed = s.squashed + 1
    elseif r.action == "reword" and M.new_message(plan, j) then
      s.reworded = s.reworded + 1
    end
  end
  for _ in pairs(M.moved(plan)) do
    s.moved = s.moved + 1
  end
  s.changes = s.dropped + s.squashed + s.reworded + s.moved
  return s
end

--- The summary as text: "no changes", "1 dropped · 2 moved".
---@param s gg.ui.git.RebaseSummary
---@return string
function M.summary_text(s)
  if s.changes == 0 then
    return "no changes"
  end
  local parts = {}
  for _, k in ipairs({ "dropped", "squashed", "reworded", "moved" }) do
    if s[k] > 0 then
      table.insert(parts, ("%d %s"):format(s[k], k))
    end
  end
  return table.concat(parts, " · ")
end

--- True when the plan differs from a plain rebase.
---@param plan gg.ui.git.RebasePlan
---@return boolean
function M.changed(plan)
  return M.summary(plan).changes > 0
end

--- The plan for `gg.git.rebase.start`: oldest first, a reword's or a
--- squash target's message on its step.
---@param plan gg.ui.git.RebasePlan
---@return gg.git.RebaseStep[]
function M.steps(plan)
  local out = {}
  for j = #plan.rows, 1, -1 do
    local r = plan.rows[j]
    table.insert(out, { action = r.action, sha = r.commit.sha, subject = r.commit.subject, message = M.new_message(plan, j) })
  end
  return out
end

--- The rows that rewrite a pushed commit: every row from the oldest
--- changed one up (a rebase onto another commit rewrites them all).
---@param plan gg.ui.git.RebasePlan
---@param pushed table<string, boolean>
---@param moves_base boolean the commits go onto another commit
---@return integer count of pushed commits rewritten
function M.rewrites_pushed(plan, pushed, moves_base)
  local oldest
  if moves_base then
    oldest = #plan.rows
  else
    local moved = M.moved(plan)
    for j = #plan.rows, 1, -1 do
      local r = plan.rows[j]
      if r.action ~= "pick" or moved[j] or r.orig ~= j then
        oldest = j
        break
      end
    end
  end
  local n = 0
  if not oldest then
    return 0
  end
  for j = 1, oldest do
    if pushed[plan.rows[j].commit.sha] then
      n = n + 1
    end
  end
  return n
end

return M
