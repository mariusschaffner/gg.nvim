--- Operations in progress (pure): a merge, a cherry-pick or a revert, read
--- from the files git keeps in the git directory while one is stopped.
---
---   MERGE_HEAD           the commits being merged (one per line)
---   MERGE_MSG            the message git prepared (merge, cherry-pick, revert)
---   CHERRY_PICK_HEAD     the commit a cherry-pick stopped at
---   REVERT_HEAD          the commit a revert stopped at
---   sequencer/todo       a series of picks or reverts: the commit it stopped
---                        at, then the ones still to do
---   sequencer/head       where HEAD was when the series started
---
--- A rebase has its own files and parser (`gg.git.parse.rebase`).
local M = {}

---@alias gg.git.OperationKind "rebase"|"merge"|"cherry_pick"|"revert"

---@class gg.git.OperationStep one commit of a cherry-pick or revert
---@field action "pick"|"revert"
---@field sha string as git wrote it (may be abbreviated)
---@field subject string|nil

---@class gg.git.OperationFiles the files read from the git directory (nil: missing)
---@field HEAD string|nil
---@field MERGE_HEAD string|nil
---@field MERGE_MSG string|nil
---@field CHERRY_PICK_HEAD string|nil
---@field REVERT_HEAD string|nil
---@field sequencer_todo string|nil
---@field sequencer_head string|nil

---@class gg.git.OperationParsed what the files alone say about the operation
---@field kind "merge"|"cherry_pick"|"revert"
---@field branch string|nil the current branch (nil: detached)
---@field heads string[] merge: the commits being merged
---@field name string|nil merge: what is merged, as MERGE_MSG names it ("topic", "origin/main", "v1.2")
---@field message string|nil the first line of MERGE_MSG
---@field current gg.git.OperationStep|nil cherry-pick/revert: the commit git stopped at
---@field todo gg.git.OperationStep[] cherry-pick/revert: still to do after `current`
---@field sequence_head string|nil cherry-pick/revert series: HEAD when it started

local function trim(s)
  return s and vim.trim(s) or nil
end

--- The branch HEAD points to ("ref: refs/heads/main"), or nil (detached).
---@param head string|nil the content of HEAD
---@return string|nil
function M.branch(head)
  local ref = head and head:match("^ref:%s*refs/heads/(%S+)")
  return ref
end

--- The first line of a message, without git's comment lines.
---@param msg string|nil
---@return string|nil
function M.first_line(msg)
  for l in (msg or ""):gmatch("[^\n]*") do
    if l ~= "" and not l:find("^#") then
      return vim.trim(l)
    end
  end
  return nil
end

--- What a merge message says is merged: "Merge branch 'topic'" -> "topic",
--- "Merge remote-tracking branch 'origin/main'" -> "origin/main", also
--- tags and commits; "Merge branch 'a' of <url>" -> "a". Nil for any other
--- message.
---@param line string|nil the first line of MERGE_MSG
---@return string|nil
function M.merge_name(line)
  if not line then
    return nil
  end
  local name = line:match("^Merge [%w%-]+ branch '([^']+)'")
    or line:match("^Merge branch '([^']+)'")
    or line:match("^Merge tag '([^']+)'")
    or line:match("^Merge commit '([^']+)'")
  return name
end

--- The steps of `sequencer/todo` ("pick 1a2b3c4 Subject"); comments and
--- blank lines are left out.
---@param s string|nil
---@return gg.git.OperationStep[]
function M.steps(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do
    local action, sha, subject = l:match("^%s*(%S+)%s+(%x+)%s*(.*)$")
    if action == "p" then
      action = "pick"
    end
    if (action == "pick" or action == "revert") and sha then
      table.insert(out, { action = action, sha = sha, subject = subject ~= "" and subject or nil })
    end
  end
  return out
end

--- The merge, cherry-pick or revert in progress, or nil when none is. A
--- rebase is read elsewhere and comes first: call this only without one.
---@param files gg.git.OperationFiles
---@return gg.git.OperationParsed|nil
function M.state(files)
  local branch = M.branch(files.HEAD)
  local message = M.first_line(files.MERGE_MSG)
  if files.MERGE_HEAD and trim(files.MERGE_HEAD) ~= "" then
    local heads = {}
    for sha in files.MERGE_HEAD:gmatch("%x+") do
      table.insert(heads, sha)
    end
    return { kind = "merge", branch = branch, heads = heads, name = M.merge_name(message), message = message, todo = {} }
  end
  local steps = M.steps(files.sequencer_todo)
  local pick, revert = trim(files.CHERRY_PICK_HEAD), trim(files.REVERT_HEAD)
  local kind
  if pick and pick ~= "" then
    kind = "cherry_pick"
  elseif revert and revert ~= "" then
    kind = "revert"
  elseif steps[1] then
    kind = steps[1].action == "revert" and "revert" or "cherry_pick"
  else
    return nil
  end
  local stopped = kind == "cherry_pick" and pick or revert
  local current, todo = nil, {}
  for i, s in ipairs(steps) do
    -- the series' first step is the commit git stopped at
    if i == 1 and stopped and stopped ~= "" and vim.startswith(stopped, s.sha) then
      current = vim.tbl_extend("force", s, { sha = stopped })
    else
      table.insert(todo, s)
    end
  end
  if not current and stopped and stopped ~= "" then
    -- a single cherry-pick or revert: no series
    current = { action = kind == "revert" and "revert" or "pick", sha = stopped }
  end
  return {
    kind = kind,
    branch = branch,
    heads = {},
    message = message,
    current = current,
    todo = todo,
    sequence_head = trim(files.sequencer_head),
  }
end

return M
