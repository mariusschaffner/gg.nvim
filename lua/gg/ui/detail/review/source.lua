--- A merge request as a diff source: its diff files as the viewer's file
--- specs, the key its viewed marks are kept under, and its files at a
--- commit (cached on disk, fetched once).
local gg = require("gg.gitlab")

local M = {}

local function status_of(raw)
  if raw.new_file then
    return "A"
  elseif raw.deleted_file then
    return "D"
  elseif raw.renamed_file then
    return "R"
  end
  return "M"
end

--- The viewer's spec of a merge request diff file. GitLab leaves the diff
--- of a file out when it is too large or collapsed; the viewer can load it
--- (both sides, diffed locally).
---@param raw gg.DiffFile
---@return gg.ui.diff.FileSpec
function M.spec(raw)
  local missing = raw.too_large and "too large" or (raw.collapsed and "collapsed") or nil
  return {
    old_path = raw.old_path,
    new_path = raw.new_path,
    status = status_of(raw),
    diff = raw.diff,
    unavailable = missing,
    loadable = missing ~= nil,
    raw = raw,
  }
end

--- The specs of a merge request's diff files, in their order.
---@param diffs gg.DiffFile[]
---@return gg.ui.diff.FileSpec[]
function M.specs(diffs)
  return vim.tbl_map(M.spec, diffs or {})
end

--- The key the viewed marks of one state of a merge request are kept under.
---@param host string
---@param project string|integer
---@param iid integer
---@param head_sha string|nil
---@return string
function M.viewed_key(host, project, iid, head_sha)
  return ("%s/%s!%d@%s"):format(host, tostring(project), iid, head_sha or "?")
end

-- where file `path` at `sha` is cached
local function cache_file(sha, path)
  local dir = vim.fn.stdpath("cache") .. "/gg/files/" .. sha
  vim.fn.mkdir(dir, "p")
  return dir .. "/" .. vim.fn.sha256(path)
end

--- The raw content of `path` at `sha`, as lines: from the cache, or fetched
--- (a task of viewer `dv`).
---@param dv gg.ui.DiffView
---@param host string
---@param project string|integer
---@param path string
---@param sha string
---@param cb fun(lines: string[]|nil, err: table|nil)
function M.raw(dv, host, project, path, sha, cb)
  local out = cache_file(sha, path)
  local function read()
    local ok, lines = pcall(vim.fn.readfile, out)
    cb(ok and lines or nil, not ok and { message = "cannot read " .. out } or nil)
  end
  if vim.uv.fs_stat(out) then
    return read()
  end
  local name = ("raw:%s:%s"):format(sha, path)
  dv:run(name, gg.files.raw({ host = host, project = project, path = path, ref = sha, output = out }), function(_, err)
    if err then
      return cb(nil, err)
    end
    read()
  end)
end

return M
