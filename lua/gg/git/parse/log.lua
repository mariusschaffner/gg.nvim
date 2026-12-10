--- Parse `git log -z --decorate=full --format=<M.FORMAT>` (pure).
local M = {}

---@class gg.git.Person
---@field name string
---@field email string

---@alias gg.git.RefKind "head"|"branch"|"remote"|"tag"|"stash"|"other"

---@class gg.git.Decoration a ref that points at a commit
---@field kind gg.git.RefKind
---@field name string short name: "main", "origin/main", "v1.0", "HEAD"
---@field ref string full name: "refs/heads/main", "HEAD"
---@field current boolean|nil the branch HEAD is on

---@class gg.git.Commit
---@field sha string
---@field short_sha string
---@field parents string[]
---@field author gg.git.Person
---@field authored_at integer unix time
---@field committer gg.git.Person
---@field committed_at integer unix time
---@field refs gg.git.Decoration[]
---@field subject string
---@field body string the message after the subject, trimmed ("" when none)
---@field path string|nil with `follow`: the followed file's path at this commit
---@field old_path string|nil with `follow`: its path before, when this commit renamed or copied it

local SEP = "\31"

--- The `--format` that `parse` reads (fields separated by %x1f, body last).
M.FORMAT = table.concat({ "%H", "%h", "%P", "%an", "%ae", "%at", "%cn", "%ce", "%ct", "%D", "%s", "%b" }, "%x1f")

local PREFIXES = {
  { "refs/heads/", "branch" },
  { "refs/remotes/", "remote" },
  { "refs/tags/", "tag" },
}

--- Classify a full ref name: its kind and short name.
---@param ref string e.g. "refs/remotes/origin/main"
---@return gg.git.RefKind kind
---@return string name
function M.ref_kind(ref)
  if ref == "HEAD" then
    return "head", "HEAD"
  end
  if ref == "refs/stash" then
    return "stash", "stash"
  end
  for _, p in ipairs(PREFIXES) do
    if ref:sub(1, #p[1]) == p[1] then
      return p[2] --[[@as gg.git.RefKind]], ref:sub(#p[1] + 1)
    end
  end
  return "other", (ref:gsub("^refs/", ""))
end

--- Parse a `%D` decoration list (with `--decorate=full`).
---@param s string e.g. "HEAD -> refs/heads/main, tag: refs/tags/v1"
---@return gg.git.Decoration[]
function M.decorations(s)
  local out = {}
  if not s or s == "" then
    return out
  end
  for _, part in ipairs(vim.split(s, ", ", { plain = true })) do
    local target = part:match("^HEAD %-> (.+)$")
    if target then
      table.insert(out, { kind = "head", name = "HEAD", ref = "HEAD" })
      local kind, name = M.ref_kind(target)
      table.insert(out, { kind = kind, name = name, ref = target, current = true })
    else
      local ref = part:match("^tag: (.+)$") or part
      local kind, name = M.ref_kind(ref)
      table.insert(out, { kind = kind, name = name, ref = ref })
    end
  end
  return out
end

--- Parse one record (one commit).
---@param rec string
---@return gg.git.Commit|nil
function M.record(rec)
  rec = rec:gsub("^\n+", "")
  if rec == "" then
    return nil
  end
  local f = vim.split(rec, SEP, { plain = true })
  if #f < 12 then
    return nil
  end
  -- a body that contains the separator keeps it
  local body = table.concat(f, SEP, 12)
  return {
    sha = f[1],
    short_sha = f[2],
    parents = f[3] ~= "" and vim.split(f[3], " ", { plain = true }) or {},
    author = { name = f[4], email = f[5] },
    authored_at = tonumber(f[6]) or 0,
    committer = { name = f[7], email = f[8] },
    committed_at = tonumber(f[9]) or 0,
    refs = M.decorations(f[10]),
    subject = f[11],
    body = vim.trim(body),
  }
end

--- Parse the NUL-separated output.
---@param text string
---@return gg.git.Commit[]
function M.parse(text)
  local out = {}
  for _, rec in ipairs(vim.split(text or "", "\0", { plain = true })) do
    local c = M.record(rec)
    if c then
      table.insert(out, c)
    end
  end
  return out
end

--- Parse `log -z --format=%x1e%H --name-status` of a followed file: the
--- file's path at each commit (`old_path` too when the commit renamed or
--- copied it). Commits without a change of the file (merges) are left out.
---@param out string
---@return table<string, { path: string, old_path?: string }>
function M.paths(out)
  local map = {}
  for _, rec in ipairs(vim.split(out or "", "\30", { plain = true })) do
    local sha, rest = rec:match("^(%x+)%z\n?(.*)$")
    if sha then
      local f = vim.split(rest, "\0", { plain = true })
      local status = f[1] or ""
      if status:match("^[RC]") and f[3] and f[3] ~= "" then
        map[sha] = { path = f[3], old_path = f[2] }
      elseif f[2] and f[2] ~= "" then
        map[sha] = { path = f[2] }
      end
    end
  end
  return map
end

return M
