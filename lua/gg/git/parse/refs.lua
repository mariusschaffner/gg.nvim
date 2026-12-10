--- Parse `git for-each-ref --format=<M.FORMAT>` (pure).
local log = require("gg.git.parse.log")

local M = {}

---@class gg.git.Ref
---@field ref string full name, e.g. "refs/heads/main"
---@field name string short name: "main", "origin/main", "v1.0"
---@field kind gg.git.RefKind "branch", "remote", "tag" or "other"
---@field sha string the object it names (for an annotated tag: the tag object)
---@field commit string the commit it points to (annotated tags peeled)
---@field current boolean HEAD is this branch
---@field upstream string|nil short name of the branch's upstream, e.g. "origin/main"
---@field ahead integer|nil commits not on the upstream
---@field behind integer|nil commits only on the upstream
---@field gone boolean the upstream is configured but no longer exists
---@field merged boolean|nil a local branch merged into `refs.list`'s `opts.merged`
---@field remote string|nil for a remote branch: the remote ("origin")
---@field symref string|nil short name it points to (e.g. "origin/HEAD" -> "origin/main")
---@field subject string subject of the commit (or of the tag message)
---@field date integer|nil unix time the commit (or tag) was made

local FIELDS = {
  "%(refname)", "%(objectname)", "%(*objectname)", "%(HEAD)", "%(upstream)",
  "%(upstream:track,nobracket)", "%(symref)", "%(contents:subject)", "%(creatordate:unix)",
}

--- The `--format` that `parse` reads (fields separated by NUL, one ref per line).
M.FORMAT = table.concat(FIELDS, "%00")

local function short(ref)
  if ref == "" then
    return nil
  end
  local _, name = log.ref_kind(ref)
  return name
end

--- Parse one line.
---@param line string
---@return gg.git.Ref|nil
function M.line(line)
  local f = vim.split(line, "\0", { plain = true })
  if #f < #FIELDS or f[1] == "" then
    return nil
  end
  local kind, name = log.ref_kind(f[1])
  local track = f[6]
  local r = {
    ref = f[1],
    name = name,
    kind = kind,
    sha = f[2],
    commit = f[3] ~= "" and f[3] or f[2],
    current = f[4] == "*",
    upstream = short(f[5]),
    ahead = tonumber(track:match("ahead (%d+)")),
    behind = tonumber(track:match("behind (%d+)")),
    gone = track == "gone",
    symref = short(f[7]),
    subject = f[8],
    date = tonumber(f[9]),
  }
  if r.upstream and not r.gone then
    r.ahead, r.behind = r.ahead or 0, r.behind or 0
  end
  if kind == "remote" then
    r.remote = name:match("^([^/]+)/")
  end
  return r
end

--- Parse the output.
---@param text string
---@return gg.git.Ref[]
function M.parse(text)
  local out = {}
  for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
    local r = M.line(line)
    if r then
      table.insert(out, r)
    end
  end
  return out
end

return M
