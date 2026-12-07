--- A merge request as a diff source: its diff files as the viewer's file
--- specs, the key its viewed marks are kept under, and its files at a
--- commit: from the local repository when it has the commit, else from
--- GitLab (cached on disk, fetched once).
local git = require("gg.git")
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

--- Text as lines, the way `readfile()` reads a file: no empty last line
--- for the final newline, no carriage return before a newline.
---@param text string
---@return string[]
function M.lines(text)
  local out = vim.split(text, "\n", { plain = true })
  if out[#out] == "" then
    table.remove(out)
  end
  for i, l in ipairs(out) do
    out[i] = l:gsub("\r$", "")
  end
  return out
end

--- `path` at commit `sha` from the repository of the working directory,
--- when it has that commit (a commit's sha names its content, so any clone
--- that has it has the same file). Resolves with the text, or false.
--- Never fails.
---@param path string
---@param sha string
---@return gg.Task resolves with string|false
function M.local_file(path, sha)
  return gg.task.run(function()
    local root = git.repo.root(vim.fn.getcwd()):await()
    if not root then
      return false
    end
    return git.show.file(root, path, sha):await() or false
  end)
end

--- The raw content of `path` at `sha`, as lines: from the cache, from the
--- local repository when it has the commit, or fetched from GitLab (a task
--- of viewer `dv`).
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
  local t = gg.task.run(function()
    local text = M.local_file(path, sha):await()
    if text then
      return { text = text }
    end
    local _, err = gg.files.raw({ host = host, project = project, path = path, ref = sha, output = out }):await()
    if err then
      return nil, err
    end
    return { cached = true }
  end)
  dv:run(name, t, function(r, err)
    if err then
      return cb(nil, err)
    end
    if r.text then
      return cb(M.lines(r.text), nil)
    end
    read()
  end)
end

return M
