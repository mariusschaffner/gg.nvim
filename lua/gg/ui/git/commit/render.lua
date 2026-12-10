--- The commit popup's pure parts: the message (subject + body), the
--- subject's length label and the pane of what is committed. Pure.
---
---   Staged · 2 files                                   +42 −7
---     M   prod/main.tf                                  +3 −1
---     A   prod/casr.tf                                    +39
---
---   M  prod/main.tf ─────────────────────────────────────────
---   @@ -1,6 +1,6 @@ variable "x" ────────────────────────────
---    1  1   …
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local hunks = require("gg.ui.git.hunks")
local line = require("gg.ui.lib.line")
local text = require("gg.ui.lib.text")

local M = {}

--- A subject up to this long is fine; the label turns to a warning after.
M.SUBJECT_SOFT = 50
--- ...and to an error after this.
M.SUBJECT_HARD = 72
--- Columns of a diff in the pane (under the file's path).
M.DIFF_INDENT = 1

---@class gg.ui.git.CommitFile
---@field section gg.DiffSection
---@field hunks gg.DiffHunk[]

---@class gg.ui.git.CommitGroup what a commit takes from one place
---@field title string "Staged", "Already in 1a2b3c4"
---@field status "loading"|"ready"|"error"
---@field files gg.ui.git.CommitFile[]
---@field err string|nil
---@field empty? string what shows when it has no files

--- A message split into its subject (the first line) and its body (the
--- lines after the blank line that follows it).
---@param message string
---@return string subject
---@return string[] body
function M.split(message)
  local lines = vim.split(vim.trim(message or ""), "\n", { plain = true })
  local subject = vim.trim(lines[1] or "")
  local i = 2
  while lines[i] and vim.trim(lines[i]) == "" do
    i = i + 1
  end
  return subject, vim.list_slice(lines, i)
end

--- The message of `subject` and `body`: one blank line between them, no
--- body when it is empty.
---@param subject string
---@param body string body text (trailing blank lines already gone)
---@return string
function M.message(subject, body)
  subject = vim.trim(subject or "")
  if not body or vim.trim(body) == "" then
    return subject
  end
  return subject .. "\n\n" .. body
end

--- The subject's length for the title float's border: ` 31/50 ` dim, past
--- `SUBJECT_SOFT` a warning, past `SUBJECT_HARD` an error.
---@param subject string
---@return gg.ui.Chunk[]
function M.counter(subject)
  local n = text.width(subject or "")
  local hl = n > M.SUBJECT_HARD and "GitlabCreateCountTooLong" or n > M.SUBJECT_SOFT and "GitlabCreateCountLong" or "GitlabCreateHint"
  return { { (" %d/%d "):format(n, M.SUBJECT_SOFT), hl } }
end

local function letter(section)
  return section.status or "M"
end

local function path_segs(section)
  local s = section
  local p = s.status == "D" and s.old_path or s.new_path
  if (s.status == "R" or s.status == "C") and s.old_path ~= s.new_path then
    return { { s.old_path }, { " → ", "GitlabDetailMuted" }, { s.new_path } }
  end
  return { { p } }
end

--- Lines added and removed in every file of `groups`, and the files.
---@param groups gg.ui.git.CommitGroup[]
---@return integer files
---@return integer added
---@return integer removed
function M.totals(groups)
  local n, add, del = 0, 0, 0
  for _, g in ipairs(groups) do
    for _, f in ipairs(g.files or {}) do
      local a, d = hunks.stats(f.hunks)
      n, add, del = n + 1, add + a, del + d
    end
  end
  return n, add, del
end

--- The side pane's right border label: ` 3 files  +42 −7 `.
---@param groups gg.ui.git.CommitGroup[]
---@return gg.ui.Chunk[]
function M.side_label(groups)
  local n, add, del = M.totals(groups)
  local out = { { (" %d file%s"):format(n, n == 1 and "" or "s"), "GitlabCreateHint" } }
  local stats = hunks.stat_segments(add, del)
  if #stats > 0 then
    table.insert(out, { "  " })
    vim.list_extend(out, stats)
  end
  table.insert(out, { " " })
  return out
end

-- `left` then `right` at the right edge of `width`
local function spread(left, right, width)
  local l = line.new()
  local rw = format.width(right)
  l:segments(left, math.max(1, width - rw - (rw > 0 and 1 or 0)))
  if rw > 0 then
    l:add(" ")
    for _, sg in ipairs(right) do
      l:add(sg[1], sg[2])
    end
  end
  return l
end

--- The pane of what is committed: `note` (dimmed, when given), each
--- group's files with their stats, then every file's diff. Every line's
--- metadata: `{ kind = "group", group }`, `{ kind = "file", file }` (a
--- file's row or the title of its diff), `{ kind = "diff", file }`.
---@param groups gg.ui.git.CommitGroup[]
---@param width integer
---@param note? string
---@return gg.ui.Doc
function M.side(groups, width, note)
  local d = doc.new()
  if note then
    d:text(" " .. text.truncate(note, math.max(1, width - 1)), "GitlabDetailMuted", { kind = "note" })
    d:blank()
  end
  local diffs = {}
  for gi, g in ipairs(groups) do
    if gi > 1 then
      d:blank()
    end
    local files = g.files or {}
    local title = { { " " .. g.title, "GitlabGitSection" } }
    if g.status == "ready" and #files > 0 then
      table.insert(title, { (" · %d file%s"):format(#files, #files == 1 and "" or "s"), "GitlabDetailMuted" })
    end
    local _, a, r = M.totals({ g })
    d:line(spread(title, hunks.stat_segments(a, r), width), { kind = "group", group = g })
    if g.status == "loading" then
      d:text("   Loading…", "GitlabDetailMuted")
    elseif g.status == "error" then
      d:text("   " .. (g.err or "error"), "GitlabDetailError")
    elseif #files == 0 then
      d:text("   " .. (g.empty or "Nothing"), "GitlabDetailMuted")
    end
    for _, f in ipairs(files) do
      local s = f.section
      local left = { { "   " }, { text.pad(letter(s), 4), format.letter_hl(letter(s)) } }
      vim.list_extend(left, path_segs(s))
      d:line(spread(left, hunks.stat_segments(hunks.stats(f.hunks)), width), { kind = "file", file = f })
      table.insert(diffs, f)
    end
  end
  for _, f in ipairs(diffs) do
    d:blank()
    local s = f.section
    local l = line.new():add(" "):add(letter(s), format.letter_hl(letter(s))):add("  ")
    for _, sg in ipairs(path_segs(s)) do
      l:add(text.truncate(sg[1], math.max(1, width - l.cells - 4)), sg[2] or "GitlabDetailValue")
    end
    if width - l.cells > 2 then
      l:add(" " .. string.rep("─", width - l.cells - 1), "GitlabGitHunkRule")
    end
    d:line(l, { kind = "file", file = f })
    if s.binary then
      d:text(string.rep(" ", M.DIFF_INDENT + 1) .. "binary file", "GitlabDetailMuted", { kind = "diff", file = f })
    elseif #f.hunks == 0 then
      d:text(string.rep(" ", M.DIFF_INDENT + 1) .. "no text changes", "GitlabDetailMuted", { kind = "diff", file = f })
    else
      hunks.render(d, f.hunks, {
        indent = M.DIFF_INDENT,
        width = width,
        info = function()
          return { kind = "diff", file = f }
        end,
      })
    end
  end
  return d
end

return M
