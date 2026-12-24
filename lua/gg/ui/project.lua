--- Which GitLab project a picker shows.
---
--- `[host/]group/project` or a remote URL from the user, else the `origin`
--- remote of the working directory (read through `gg.git`). Besides the
--- remote it reads the current branch and pushes a branch, both for the
--- creation popups (`gg.ui.create`).
---
--- A screen knows the local repository of its project as `root` in its
--- context (`gg.ui.DetailCtx`): a path, `false` when the project is not
--- cloned here, or nil when nobody has looked (`clone` then takes the
--- repository of the working directory). So no screen reads the branch of one
--- project, or writes to it, while it shows another.
local git = require("gg.git")
local gg = require("gg.gitlab")

local M = {}

---@class gg.ui.Target
---@field host string configured host name
---@field project string full project path

---@class gg.ui.LocalTarget : gg.ui.Target
---@field root string|false the project's local repository; false: not cloned here

local function invalid(message)
  return gg.errors.new("validation", message)
end

-- canonical host name for `name` (a configured host or one of its aliases)
local function configured_host(name, hosts)
  name = name:lower()
  for hname, h in pairs(hosts) do
    if hname:lower() == name then
      return hname:lower()
    end
    for _, alias in ipairs(h.aliases or {}) do
      if alias:lower() == name then
        return hname:lower()
      end
    end
  end
  return nil
end

local function from_url(url, hosts)
  local remote, err = gg.context.parse(url, { hosts = hosts })
  if not remote then
    return nil, invalid(("not a GitLab remote: %s (%s)"):format(url, err and err.message or "unknown"))
  end
  local _, herr = gg.config.host(remote.host)
  if herr then
    return nil, invalid(("host %s is not configured: add it to require(\"gg\").setup({ gitlab = { hosts = { ... } } })"):format(remote.host))
  end
  return { host = remote.host, project = remote.project }, nil
end

--- Parse a user-given target: `group/project`, `host/group/project`, or a
--- remote URL. Pure apart from reading the configured hosts.
---@param arg string
---@param hosts? table<string, { aliases?: string[] }> default: gg.config.hosts()
---@return gg.ui.Target|nil
---@return gg.Error|nil
function M.parse(arg, hosts)
  hosts = hosts or gg.config.hosts()
  arg = vim.trim(arg or "")
  if arg == "" then
    return nil, invalid("no project given")
  end
  if arg:find("://", 1, true) or arg:match("^[^/%s]+@[^/%s]+:") then
    return from_url(arg, hosts)
  end
  arg = arg:gsub("^/+", ""):gsub("/+$", ""):gsub("%.git$", "")
  local first, rest = arg:match("^([^/]+)/(.+)$")
  if not first then
    return nil, invalid(("not a project path: %s (expected group/project)"):format(arg))
  end
  -- "host/group/project": the first segment is a configured host (projects
  -- always have a namespace, so "host/x" is read as group "host")
  local host = configured_host(first, hosts)
  if host and rest:find("/", 1, true) then
    return { host = host, project = rest }, nil
  end
  local names = vim.tbl_keys(hosts)
  table.sort(names)
  if #names == 1 then
    return { host = names[1]:lower(), project = arg }, nil
  elseif #names == 0 then
    return nil, invalid('no GitLab host is configured: require("gg").setup({ gitlab = { hosts = { ... } } })')
  end
  return nil, invalid(("several hosts are configured (%s): use host/group/project"):format(table.concat(names, ", ")))
end

--- Resolve the target: from `opts.arg` when given, else from the `origin`
--- remote of the repository at `opts.cwd` (default: the current directory).
---@param opts? { arg?: string, cwd?: string }
---@return gg.Task resolves with gg.ui.Target
function M.resolve(opts)
  opts = opts or {}
  if opts.arg and vim.trim(opts.arg) ~= "" then
    local target, err = M.parse(opts.arg)
    return target and gg.task.resolved(target) or gg.task.failed(err)
  end
  local cwd = opts.cwd or vim.fn.getcwd()
  return gg.task.run(function()
    local root = git.repo.root(cwd):await()
    local url = root and git.repo.remote_url(root, "origin"):await()
    if not url then
      return nil, invalid(("no project given and no git remote \"origin\" in %s: use :Gitlab group/project"):format(cwd))
    end
    return from_url(url, gg.config.hosts())
  end)
end

local function same(a, b)
  return type(a) == "string" and type(b) == "string" and a:lower() == b:lower()
end

--- The remote of `root` that points to `host` / `project_path`, or false.
---@param root string
---@param host string
---@param project_path string
---@return gg.Task resolves with string|false
function M.remote_for(root, host, project_path)
  return gg.task.run(function()
    for _, r in ipairs(git.repo.remotes(root):await() or {}) do
      local url = r.fetch_url or r.push_url
      local t = url and M.parse(url)
      if t and same(t.host, host) and same(t.project, project_path) then
        return r.name
      end
    end
    return false
  end)
end

--- The local repository a screen works in, from the `root` of its context:
--- the path itself, `false` when the project is not cloned here, and without
--- one (nil) the repository of the working directory. Never fails.
---@param root string|false|nil
---@return gg.Task resolves with string|false
function M.clone(root)
  if root ~= nil then
    return gg.task.resolved(root)
  end
  return gg.task.run(function()
    return git.repo.root(vim.fn.getcwd()):await() or false
  end)
end

--- The repository at `cwd` (default: the current directory) when one of its
--- remotes points to `target`, else `false`. Never fails.
---@param target gg.ui.Target
---@param cwd? string
---@return gg.Task resolves with string|false
function M.clone_of(target, cwd)
  return gg.task.run(function()
    local root = git.repo.root(cwd or vim.fn.getcwd()):await()
    return root and M.remote_for(root, target.host, target.project):await() and root or false
  end)
end

--- `resolve`, with the project's local repository as `root`: the one at
--- `opts.cwd` when it is a clone of the project, else `false`.
---@param opts? { arg?: string, cwd?: string }
---@return gg.Task resolves with gg.ui.LocalTarget
function M.locate(opts)
  return gg.task.run(function()
    local target, err = M.resolve(opts):await()
    if not target then
      return nil, err
    end
    return { host = target.host, project = target.project, root = M.clone_of(target, opts and opts.cwd):await() }
  end)
end

--- The branch checked out in `cwd` (default: the current directory; `false`:
--- the project is not cloned here). Resolves with its name, or `false`
--- outside a repository and on a detached HEAD. Never fails for those.
---@param cwd? string|false
---@return gg.Task resolves with string|false
function M.current_branch(cwd)
  if cwd == false then
    return gg.task.resolved(false)
  end
  return gg.task.run(function()
    local root = git.repo.root(cwd or vim.fn.getcwd()):await()
    if not root then
      return false
    end
    return git.refs.current(root):await() or false
  end)
end

--- Push `branch` to `origin` and track it (`git push -u origin <branch>`).
--- Resolves with true; fails with git's message.
---@param branch string
---@param cwd? string|false `false`: the project is not cloned here (an error)
---@return gg.Task
function M.push(branch, cwd)
  if cwd == false then
    return gg.task.failed(invalid("the project is not cloned here: push the branch from its clone"))
  end
  if type(branch) ~= "string" or branch == "" or branch:sub(1, 1) == "-" then
    return gg.task.failed(invalid("not a branch name: " .. tostring(branch)))
  end
  return gg.task.run(function()
    local root, err = git.repo.root(cwd or vim.fn.getcwd()):await()
    if root then
      local _, perr = git.remote.push(root, { branch = branch, set_upstream = true }):await()
      err = perr
    end
    if err then
      return nil, gg.errors.new(err.kind, "git push failed: " .. err.message:gsub("^git %S+: ", ""), { details = err.details })
    end
    return true
  end)
end

return M
