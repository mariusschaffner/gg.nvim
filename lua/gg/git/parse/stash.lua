--- Parse `git stash list -z --format=<M.FORMAT>` (pure).
local M = {}

---@class gg.git.Stash
---@field index integer 0 for the newest
---@field ref string "stash@{0}"
---@field sha string
---@field date integer unix time
---@field branch string|nil the branch it was made on
---@field message string e.g. "WIP on main: 1234abc subject" or "On main: my message"

--- The `--format` that `parse` reads.
M.FORMAT = "%gd%x1f%H%x1f%ct%x1f%gs"

--- Parse the NUL-separated output.
---@param text string
---@return gg.git.Stash[]
function M.parse(text)
  local out = {}
  for _, rec in ipairs(vim.split(text or "", "\0", { plain = true })) do
    rec = rec:gsub("^\n+", "")
    local ref, sha, date, msg = rec:match("^([^\31]*)\31([^\31]*)\31([^\31]*)\31(.*)$")
    if ref then
      table.insert(out, {
        index = tonumber(ref:match("{(%d+)}")) or #out,
        ref = ref,
        sha = sha,
        date = tonumber(date) or 0,
        branch = msg:match("^WIP on ([^:]+):") or msg:match("^On ([^:]+):"),
        message = msg,
      })
    end
  end
  return out
end

return M
