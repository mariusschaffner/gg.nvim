--- The files a commit or a diff changes, with their line counts: the output
--- of `--raw --numstat -z` (`log` or `diff`). Pure.
---
--- The raw entries come first (`:<modes> <shas> <status>\0<path>\0`, two
--- paths for a rename or copy), then the numstat entries in the same order
--- (`<added>\t<removed>\t<path>\0`, or `<added>\t<removed>\t\0<old>\0<new>\0`;
--- `-` for both on a binary file).
local M = {}

---@class gg.git.FileStat
---@field status string "A", "M", "D", "R", "C" or "T"
---@field path string the path after the change (the old one for a deletion)
---@field old_path string|nil before a rename or copy
---@field added integer lines added (0 for a binary file)
---@field removed integer lines removed (0 for a binary file)
---@field binary boolean

-- the entries of one commit or diff, from its NUL-separated tokens
local function entries(tokens)
  local raw, counts = {}, {}
  local i = 1
  while i <= #tokens do
    local t = tokens[i]:gsub("^\n+", "")
    if t:sub(1, 1) == ":" then
      local status = t:match("(%u)%d*$") or "M"
      if status == "R" or status == "C" then
        table.insert(raw, { status = status, old_path = tokens[i + 1], path = tokens[i + 2] })
        i = i + 3
      else
        table.insert(raw, { status = status, path = tokens[i + 1] })
        i = i + 2
      end
    else
      local a, r, p = t:match("^([%d%-]+)\t([%d%-]+)\t(.*)$")
      if a then
        table.insert(counts, { a = a, r = r })
        i = i + (p == "" and 3 or 1)
      else
        i = i + 1
      end
    end
  end
  local out = {}
  for k, e in ipairs(raw) do
    if e.path and e.path ~= "" then
      local c = counts[k] or {}
      local binary = c.a == "-"
      table.insert(out, {
        status = e.status,
        path = e.path,
        old_path = e.old_path,
        added = tonumber(c.a) or 0,
        removed = tonumber(c.r) or 0,
        binary = binary,
      })
    end
  end
  return out
end

--- Parse `diff -z --raw --numstat`.
---@param out string
---@return gg.git.FileStat[]
function M.files(out)
  if not out or out == "" then
    return {}
  end
  return entries(vim.split(out, "\0", { plain = true }))
end

--- Parse `log -z --format=%x1e%H --raw --numstat`: each commit's files.
--- A commit without changes has an empty list.
---@param out string
---@return table<string, gg.git.FileStat[]> sha -> files
function M.by_commit(out)
  local map = {}
  for _, rec in ipairs(vim.split(out or "", "\30", { plain = true })) do
    local tokens = vim.split(rec, "\0", { plain = true })
    local sha = tokens[1] and tokens[1]:match("^(%x+)$")
    if sha then
      map[sha] = entries(vim.list_slice(tokens, 2))
    end
  end
  return map
end

return M
