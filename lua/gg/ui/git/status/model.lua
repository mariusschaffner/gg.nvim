--- The sections of the git status view. Pure.
---
--- `gg.git.status.get` lists every changed path once, with its index and
--- working tree letters; the view shows a path in each section it belongs
--- to (a file can be both staged and unstaged).
local M = {}

--- Sections in display order.
M.ORDER = { "operation", "conflicts", "untracked", "unstaged", "staged", "stashes", "commits" }

M.TITLES = {
  operation = "In progress",
  conflicts = "Conflicts",
  untracked = "Untracked",
  unstaged = "Unstaged",
  staged = "Staged",
  stashes = "Stashes",
  commits = "Recent commits",
}

---@alias gg.ui.git.SectionKey "operation"|"conflicts"|"untracked"|"unstaged"|"staged"|"stashes"|"commits"

---@class gg.ui.git.Item
---@field section gg.ui.git.SectionKey
---@field key string stable across refreshes: "<section>:<path or sha>"
---@field path? string a file row
---@field orig_path? string the path before a rename
---@field letter? string the status letter(s) shown
---@field entry? gg.git.StatusEntry
---@field stash? gg.git.Stash
---@field commit? gg.git.Commit
---@field incoming? boolean a commit only on the upstream (not pulled yet)
---@field progress? gg.ui.git.ProgressItem a row of the operation in progress

---@class gg.ui.git.Section
---@field key gg.ui.git.SectionKey
---@field title string
---@field items gg.ui.git.Item[]
---@field count? string shown instead of the number of items ("3/5")

---@class gg.ui.git.OperationSection the operation in progress
---@field title string "Rebasing topic onto 1a2b3c4", "Merging topic into main"
---@field count string "3/5", "3 commits"
---@field items gg.ui.git.ProgressItem[]

-- a rename is in the index: only the staged row shows where the file came from
local function file_item(section, e, letter)
  local orig = section == "staged" and e.orig_path or nil
  return { section = section, key = section .. ":" .. e.path, path = e.path, orig_path = orig, letter = letter, entry = e }
end

--- The non-empty sections.
---@param status gg.git.Status
---@param stashes? gg.git.Stash[]
---@param commits? gg.git.Commit[]
---@param op? gg.ui.git.OperationSection the operation in progress
---@param incoming? gg.git.Commit[] commits only on the upstream: first, above HEAD
---@return gg.ui.git.Section[]
function M.sections(status, stashes, commits, op, incoming)
  local by = {}
  for _, k in ipairs(M.ORDER) do
    by[k] = {}
  end
  for _, e in ipairs(status and status.entries or {}) do
    if e.conflicted then
      table.insert(by.conflicts, file_item("conflicts", e, e.index .. e.worktree))
    elseif e.kind == "untracked" then
      table.insert(by.untracked, file_item("untracked", e, "?"))
    elseif e.kind ~= "ignored" then
      if e.unstaged then
        table.insert(by.unstaged, file_item("unstaged", e, e.worktree))
      end
      if e.staged then
        table.insert(by.staged, file_item("staged", e, e.index))
      end
    end
  end
  for _, s in ipairs(stashes or {}) do
    table.insert(by.stashes, { section = "stashes", key = "stashes:" .. s.sha, stash = s })
  end
  for _, c in ipairs(incoming or {}) do
    table.insert(by.commits, { section = "commits", key = "commits:" .. c.sha, commit = c, incoming = true })
  end
  for _, c in ipairs(commits or {}) do
    table.insert(by.commits, { section = "commits", key = "commits:" .. c.sha, commit = c })
  end
  for i, p in ipairs(op and op.items or {}) do
    table.insert(by.operation, { section = "operation", key = "operation:" .. i, progress = p })
  end
  local out = {}
  for _, k in ipairs(M.ORDER) do
    if k == "operation" then
      -- shown even without rows (a rebase with the apply backend has none)
      if op then
        table.insert(out, { key = k, title = op.title, count = op.count, items = by[k] })
      end
    elseif #by[k] > 0 then
      table.insert(out, { key = k, title = M.TITLES[k], items = by[k] })
    end
  end
  return out
end

--- True when no file section has items (stashes and commits do not count).
---@param sections gg.ui.git.Section[]
---@return boolean
function M.clean(sections)
  for _, s in ipairs(sections) do
    if s.key ~= "stashes" and s.key ~= "commits" and s.key ~= "operation" then
      return false
    end
  end
  return true
end

--- The number of staged files.
---@param sections gg.ui.git.Section[]
---@return integer
function M.staged_count(sections)
  for _, s in ipairs(sections) do
    if s.key == "staged" then
      return #s.items
    end
  end
  return 0
end

--- The paths of a section's items.
---@param section gg.ui.git.Section
---@return string[]
function M.paths(section)
  local out = {}
  for _, it in ipairs(section.items) do
    if it.path then
      table.insert(out, it.path)
    end
  end
  return out
end

---@class gg.ui.git.StashPlan what `Z` stashes
---@field what string for the prompt and the notice: "a.txt", "the staged changes", ...
---@field opts { include_untracked?: boolean, keep_index?: boolean, staged?: boolean, paths?: string[] } `gg.git.stash.push`'s

--- What `Z` stashes: `files` (rows of one section, the selection or the
--- row under the cursor), else a section's title (`section`), else every
--- change. The unstaged changes keep the staged ones in place (they are in
--- the stash too, `--keep-index`); the staged changes alone are `--staged`.
---@param section? gg.ui.git.Section the section whose title is under the cursor
---@param files? gg.ui.git.Item[] file rows of one section
---@return gg.ui.git.StashPlan
function M.stash_plan(section, files)
  if files and #files > 0 then
    local paths, untracked = {}, false
    for _, it in ipairs(files) do
      table.insert(paths, it.path)
      untracked = untracked or it.section == "untracked"
    end
    local what = #paths == 1 and paths[1] or (#paths .. " files")
    return { what = what, opts = { paths = paths, include_untracked = untracked or nil } }
  end
  local key = section and section.key
  if key == "untracked" then
    return { what = "the untracked files", opts = { paths = M.paths(section), include_untracked = true } }
  elseif key == "unstaged" then
    return { what = "the unstaged changes (the staged stay)", opts = { keep_index = true } }
  elseif key == "staged" then
    return { what = "the staged changes", opts = { staged = true } }
  end
  return { what = "every change", opts = { include_untracked = true } }
end

--- Patch parts (`gg.git.PatchPart`) from selected diff lines: each selection
--- names a hunk index and a line index in it; lines of one hunk become one
--- part from the first to the last selected line.
---@param hunks gg.DiffHunk[]
---@param selected { hunk: integer, line: integer }[]
---@return gg.git.PatchPart[]
function M.parts(hunks, selected)
  local range = {}
  for _, s in ipairs(selected) do
    local r = range[s.hunk]
    if not r then
      range[s.hunk] = { first = s.line, last = s.line }
    else
      r.first, r.last = math.min(r.first, s.line), math.max(r.last, s.line)
    end
  end
  local out = {}
  for i, h in ipairs(hunks) do
    local r = range[i]
    if r then
      table.insert(out, { hunk = h, first = r.first, last = r.last })
    end
  end
  return out
end

--- The index in `hunk.lines` of a diff row (matched by kind and line
--- numbers), or nil.
---@param hunk gg.DiffHunk
---@param row { type: string, old_line?: integer, new_line?: integer }
---@return integer|nil
function M.line_index(hunk, row)
  for j, l in ipairs(hunk.lines) do
    if l.kind == row.type and l.old_line == row.old_line and l.new_line == row.new_line then
      return j
    end
  end
  return nil
end

return M
