--- Rebases (pure): the todo gg hands to `git rebase -i`, and the state of a
--- rebase in progress read from the files git keeps in `rebase-merge/`
--- (or `rebase-apply/`).
---
--- gg never lets git open an editor. A new message (a reword, or the
--- message of commits squashed together) is written to a file before the
--- rebase starts and set by an `exec` step after the commit:
---
---   pick 1a2b…            reword 1a2b…   ->  pick 1a2b…
---   exec git commit --amend --only … -F '<git dir>/gg-rebase/msg-1'
---
--- `state` folds those steps back into the commit before them, so a rebase
--- started by gg reads like the plan it came from.
local M = {}

--- The directory below the git directory where gg keeps the todo and the
--- message files of a rebase it started.
M.DIR = "gg-rebase"

---@alias gg.git.RebaseAction "pick"|"reword"|"squash"|"fixup"|"drop"

---@class gg.git.RebaseStep one commit of a plan, oldest first
---@field action gg.git.RebaseAction
---@field sha string the full sha of the commit
---@field message string|nil the commit's new message: required for `reword`; on a commit that others are squashed into, the message of the result
---@field subject string|nil written after the sha in the todo (git ignores it), so the rebase in progress can show it

---@class gg.git.RebaseTodoStep a line of git's todo, as `state` reads it
---@field action string "pick", "reword", "edit", "squash", "fixup", "drop", "exec", "break", "label", "reset", "merge", "update-ref", …
---@field sha string|nil the commit (abbreviated as git wrote it)
---@field subject string|nil what follows the sha (git writes the subject there)
---@field arg string|nil everything after the action for steps without a commit (exec's command, label's name)
---@field reworded boolean|nil gg sets a new message after this step

---@class gg.git.RebaseState a rebase in progress
---@field backend "merge"|"apply" `rebase-merge` (interactive and default) or `rebase-apply`
---@field branch string|nil the branch being rebased (nil: a detached HEAD)
---@field onto string|nil the sha the commits are replayed on
---@field done gg.git.RebaseTodoStep[] steps run so far; the last one is where git stopped
---@field todo gg.git.RebaseTodoStep[] steps still to run
---@field stopped string|nil the sha of the commit git stopped at
---@field orig_head string|nil where the branch was before the rebase (an abort goes back there)
---@field current integer|nil `apply`: the number of the current patch
---@field total integer|nil `apply`: the number of patches
---@field by_gg boolean gg started it (its message steps are folded in)

-- the commands a todo line may start with, abbreviated or not
local ACTIONS = {
  p = "pick", pick = "pick",
  r = "reword", reword = "reword",
  e = "edit", edit = "edit",
  s = "squash", squash = "squash",
  f = "fixup", fixup = "fixup",
  x = "exec", exec = "exec",
  b = "break", ["break"] = "break",
  d = "drop", drop = "drop",
  l = "label", label = "label",
  t = "reset", reset = "reset",
  m = "merge", merge = "merge",
  u = "update-ref", ["update-ref"] = "update-ref",
  noop = "noop",
}

-- actions whose argument is a commit
local WITH_COMMIT = { pick = true, reword = true, edit = true, squash = true, fixup = true, drop = true }

--- Quote `s` for the POSIX shell git runs `exec` steps and editors in.
---@param s string
---@return string
function M.shell_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

--- The `exec` command that sets HEAD's message from `file`. `--only`
--- leaves anything staged alone; `--no-verify` because a rebase's picks do
--- not run hooks either.
---@param file string
---@return string
function M.amend_command(file)
  return "git commit --amend --only --no-verify --allow-empty --cleanup=whitespace -F " .. M.shell_quote(file)
end

--- The groups of a plan: a commit that stays (pick or reword) with the
--- squash and fixup steps after it that fold into it. Drops are their own
--- group. Fails when a squash or fixup has nothing before it.
---@param steps gg.git.RebaseStep[]
---@return { lead: gg.git.RebaseStep, steps: gg.git.RebaseStep[], message: string|nil }[]|nil
---@return string|nil err
function M.groups(steps)
  local out = {}
  local cur
  for i, s in ipairs(steps) do
    if s.action == "squash" or s.action == "fixup" then
      if not cur then
        return nil, ("step %d (%s %s) has no commit before it to fold into"):format(i, s.action, s.sha)
      end
      table.insert(cur.steps, s)
      cur.squash = cur.squash or s.action == "squash"
    elseif s.action == "drop" then
      -- a drop does not end the group: what follows still folds into it
      table.insert(out, { lead = s, steps = { s }, drop = true })
    else
      cur = { lead = s, steps = { s } }
      table.insert(out, cur)
    end
  end
  for _, g in ipairs(out) do
    if not g.drop then
      local msg
      for _, s in ipairs(g.steps) do
        if s.message and s.message ~= "" then
          msg = s.message
        end
      end
      g.message = msg
    end
  end
  return out, nil
end

--- Check a plan: known actions, full-looking shas, a message for every
--- reword and for every commit that others are squashed into.
---@param steps any
---@return string|nil err
function M.check(steps)
  if type(steps) ~= "table" or #steps == 0 then
    return "must be a non-empty list of steps"
  end
  for i, s in ipairs(steps) do
    if type(s) ~= "table" then
      return ("step %d: must be a table"):format(i)
    end
    if not ({ pick = true, reword = true, squash = true, fixup = true, drop = true })[s.action] then
      return ("step %d: unknown action %s"):format(i, vim.inspect(s.action))
    end
    if type(s.sha) ~= "string" or not s.sha:match("^%x+$") or #s.sha < 7 then
      return ("step %d: not a commit sha: %s"):format(i, vim.inspect(s.sha))
    end
    if s.message ~= nil and type(s.message) ~= "string" then
      return ("step %d: message must be a string"):format(i)
    end
    if s.action == "reword" and (not s.message or vim.trim(s.message) == "") then
      return ("step %d: a reword needs a message"):format(i)
    end
  end
  local groups, err = M.groups(steps)
  if not groups then
    return err
  end
  for _, g in ipairs(groups) do
    if g.squash and (not g.message or vim.trim(g.message) == "") then
      return ("the commits squashed into %s need a message"):format(g.lead.sha)
    end
  end
  return nil
end

--- The todo for `git rebase -i` (oldest first) and the message files it
--- refers to. A reword is a pick and a squash a fixup, each group followed
--- by one `exec` that sets its message.
---@param steps gg.git.RebaseStep[] checked with `check`
---@param dir string where the message files go (`<git dir>/gg-rebase`)
---@return string todo
---@return { path: string, message: string }[] files
function M.todo(steps, dir)
  local groups = assert(M.groups(steps))
  local lines, files = {}, {}
  for _, g in ipairs(groups) do
    for _, s in ipairs(g.steps) do
      local action = s.action
      if action == "reword" then
        action = "pick"
      elseif action == "squash" then
        action = "fixup"
      end
      local subject = type(s.subject) == "string" and s.subject:gsub("[\r\n].*$", "") or ""
      table.insert(lines, action .. " " .. s.sha .. (subject ~= "" and (" " .. subject) or ""))
    end
    if not g.drop and g.message then
      local path = ("%s/msg-%d"):format(dir, #files + 1)
      table.insert(files, { path = path, message = g.message })
      table.insert(lines, "exec " .. M.amend_command(path))
    end
  end
  return table.concat(lines, "\n") .. "\n", files
end

--- Parse one line of git's todo (or of `done`), nil for blank and
--- comment lines.
---@param l string
---@return gg.git.RebaseTodoStep|nil
function M.step(l)
  l = vim.trim(l:gsub("\r", ""))
  if l == "" or l:sub(1, 1) == "#" then
    return nil
  end
  local word, rest = l:match("^(%S+)%s*(.*)$")
  local action = ACTIONS[word] or word
  if WITH_COMMIT[action] then
    -- `fixup -C <sha>` / `fixup -c <sha>`
    local opt, r = rest:match("^(%-%a)%s+(.*)$")
    if opt then
      rest = r
    end
    local sha, subject = rest:match("^(%x+)%s*(.*)$")
    if sha then
      local subj = subject:gsub("^#%s*", "")
      return { action = action, sha = sha, subject = subj ~= "" and subj or nil }
    end
  end
  return { action = action, arg = rest ~= "" and rest or nil }
end

-- is `s` an exec step gg wrote to set a message (in its own directory)?
local function ours(s)
  return s.action == "exec" and s.arg ~= nil and s.arg:find("git commit --amend --only", 1, true) ~= nil
    and s.arg:find("/" .. M.DIR .. "/msg-", 1, true) ~= nil
end

-- the steps of a todo or done file, gg's message steps folded into the
-- step before them
local function steps_of(text, folded)
  local out = {}
  for l in ((text or "") .. "\n"):gmatch("([^\n]*)\n") do
    local s = M.step(l)
    if s then
      if ours(s) then
        folded.by_gg = true
        if out[#out] then
          out[#out].reworded = true
        else
          folded.lead = true
        end
      else
        table.insert(out, s)
      end
    end
  end
  return out
end

local function first_line(s)
  return s and vim.trim(s:match("^[^\n]*") or "") or nil
end

--- The state of a rebase from the contents of its directory's files
--- (`head-name`, `onto`, `orig-head`, `done`, `git-rebase-todo`, `stopped-sha`; for
--- `rebase-apply`: `next`, `last`). Missing files are nil.
---@param backend "merge"|"apply"
---@param files table<string, string|nil> file name -> content
---@return gg.git.RebaseState
function M.state(backend, files)
  local head = first_line(files["head-name"])
  local branch = head and head:match("^refs/heads/(.+)$") or nil
  local st = {
    backend = backend,
    branch = branch,
    onto = first_line(files.onto),
    orig_head = first_line(files["orig-head"]),
    done = {},
    todo = {},
    by_gg = false,
  }
  if backend == "apply" then
    st.current = tonumber(first_line(files.next) or "")
    st.total = tonumber(first_line(files.last) or "")
    return st
  end
  local folded = {}
  st.done = steps_of(files.done, folded)
  local rest = {}
  st.todo = steps_of(files["git-rebase-todo"], rest)
  -- the next message step is still to do: it belongs to the last done step
  if rest.lead and st.done[#st.done] then
    st.done[#st.done].reworded = true
  end
  st.by_gg = folded.by_gg == true or rest.by_gg == true
  local stopped = first_line(files["stopped-sha"])
  st.stopped = stopped ~= "" and stopped or nil
  return st
end

--- The commits of a state: steps that carry one (picks, rewords, squashes,
--- fixups, edits, drops), done and still to do.
---@param st gg.git.RebaseState
---@return integer done
---@return integer total
function M.progress(st)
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

--- The reflog subject of the end of a rebase ("rebase (finish): …",
--- "rebase -i (finish): …").
---@param subject string
---@return boolean
function M.is_finish(subject)
  return subject:match("^rebase[^:]*%(finish%)") ~= nil
end

return M
