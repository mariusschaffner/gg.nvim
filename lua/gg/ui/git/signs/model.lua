--- The git signs of a buffer (pure): which kind of change each line shows
--- in the sign column. Unstaged signs compare the buffer with the index,
--- staged signs the index with HEAD; staged ones are moved to the buffer's
--- lines through the unstaged changes and give way to them on a line both
--- would mark.
local M = {}

local diff = (vim.text and vim.text.diff) or vim.diff

---@alias gg.ui.git.SignKind "add"|"change"|"delete"|"topdelete"|"changedelete"|"untracked"

--- One change: `count` lines from `start` on the old side became
--- `new_count` lines from `new_start` on the new side. A count of 0: the
--- change is after line `start` / `new_start` (0: before the first line).
---@class gg.ui.git.SignHunk
---@field start integer
---@field count integer
---@field new_start integer
---@field new_count integer

--- The buffer's lines as text: one "\n" after every line; nothing for an
--- empty buffer (a single empty line).
---@param lines string[]
---@return string
function M.join(lines)
  if #lines == 0 or (#lines == 1 and lines[1] == "") then
    return ""
  end
  return table.concat(lines, "\n") .. "\n"
end

--- A file's content as git stores it, made comparable with `join`: line
--- ends that the buffer does not show are dropped (`dos`: "\r\n"; `bomb`:
--- a leading byte order mark), and the last line ends with "\n".
---@param text string
---@param opts? { dos?: boolean, bomb?: boolean }
---@return string
function M.normalize(text, opts)
  opts = opts or {}
  if opts.bomb and text:sub(1, 3) == "\239\187\191" then
    text = text:sub(4)
  end
  if opts.dos then
    text = text:gsub("\r\n", "\n")
  end
  if text ~= "" and text:sub(-1) ~= "\n" then
    text = text .. "\n"
  end
  return text
end

--- True for content that is not text (it holds a NUL byte).
---@param text string
---@return boolean
function M.binary(text)
  return text:find("\0", 1, true) ~= nil
end

--- The changes from `old` to `new` (texts from `join` / `normalize`).
---@param old string
---@param new string
---@return gg.ui.git.SignHunk[]
function M.hunks(old, new)
  if old == new then
    return {}
  end
  local out = {}
  for _, h in ipairs(diff(old, new, { result_type = "indices" }) --[[@as integer[][] ]]) do
    table.insert(out, { start = h[1], count = h[2], new_start = h[3], new_count = h[4] })
  end
  return out
end

--- The sign of each line on the new side of `hunks`: added lines, changed
--- lines (the last one "changedelete" when lines were also removed), and
--- "delete" on the line above removed lines ("topdelete" on the first line
--- when they were at the top).
---@param hunks gg.ui.git.SignHunk[]
---@return table<integer, gg.ui.git.SignKind> line (1-based) -> kind
function M.place(hunks)
  local out = {}
  for _, h in ipairs(hunks) do
    if h.new_count == 0 then
      if h.new_start == 0 then
        out[1] = out[1] or "topdelete"
      else
        local cur = out[h.new_start]
        out[h.new_start] = (cur == nil or cur == "delete") and "delete" or (cur == "change" and "changedelete" or cur)
      end
    else
      for i = 0, h.new_count - 1 do
        out[h.new_start + i] = i < h.count and "change" or "add"
      end
      if h.count > h.new_count then
        out[h.new_start + h.new_count - 1] = "changedelete"
      end
    end
  end
  return out
end

--- Every one of `n` lines "untracked" (a file git does not know).
---@param n integer
---@return table<integer, gg.ui.git.SignKind>
function M.untracked(n)
  local out = {}
  for i = 1, n do
    out[i] = "untracked"
  end
  return out
end

--- Where old line `line` is on the new side of `hunks` (sorted, as from
--- `hunks`); nil when the line itself was changed or removed. Line 0 (the
--- top) stays 0.
---@param hunks gg.ui.git.SignHunk[]
---@param line integer
---@return integer|nil
function M.map(hunks, line)
  local offset = 0
  for _, h in ipairs(hunks) do
    if h.count == 0 then
      -- lines inserted after old line `start`
      if line <= h.start then
        break
      end
      offset = offset + h.new_count
    else
      if line < h.start then
        break
      end
      if line < h.start + h.count then
        return nil
      end
      offset = offset + h.new_count - h.count
    end
  end
  return line + offset
end

--- The staged signs on the buffer's lines: `staged` (HEAD -> index) placed
--- on the index's lines, moved through `unstaged` (index -> buffer). Lines
--- changed since they were staged, and lines in `taken` (the unstaged
--- signs), show no staged sign.
---@param staged gg.ui.git.SignHunk[]
---@param unstaged gg.ui.git.SignHunk[]
---@param taken? table<integer, gg.ui.git.SignKind>
---@return table<integer, gg.ui.git.SignKind>
function M.staged(staged, unstaged, taken)
  taken = taken or {}
  local out = {}
  for line, kind in pairs(M.place(staged)) do
    local at = M.map(unstaged, line)
    if at and at >= 1 and not taken[at] then
      out[at] = kind
    end
  end
  return out
end

return M
