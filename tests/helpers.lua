-- Shared helpers for the test suite. Test-only code: blocking waits are allowed here.
local H = {}

H.root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"):gsub("\\", "/")

--- Absolute path inside the repository.
---@param rel string
---@return string
function H.path(rel)
  return H.root .. "/" .. rel
end

--- Read a whole file (relative to the repo root or absolute).
---@param path string
---@return string
function H.read(path)
  if not path:match("^%a:[/\\]") and not path:match("^/") then
    path = H.path(path)
  end
  local f = assert(io.open(path, "rb"))
  local data = f:read("*a")
  f:close()
  return data
end

--- Recursively list files under `dir` (relative to the repo root) whose name matches `pattern`.
---@param dir string
---@param pattern string Lua pattern matched against the file name
---@return string[] paths relative to the repo root, sorted
function H.files(dir, pattern)
  local out = {}
  local abs = H.path(dir)
  if vim.fn.isdirectory(abs) == 0 then
    return out
  end
  for name, kind in vim.fs.dir(abs, { depth = 20 }) do
    if kind == "file" and vim.fs.basename(name):match(pattern) then
      table.insert(out, dir .. "/" .. (name:gsub("\\", "/")))
    end
  end
  table.sort(out)
  return out
end

--- Lua module name for a file under lua/ (e.g. "lua/gg/core/task.lua" -> "gg.core.task").
---@param rel string
---@return string
function H.module_name(rel)
  local mod = rel:gsub("^lua/", ""):gsub("%.lua$", ""):gsub("/", ".")
  mod = mod:gsub("%.init$", "")
  return mod
end

--- Block (tests only) until `task` settles; returns its result and error.
--- Raises when it does not settle within `ms`.
---@param task gg.Task
---@param ms? integer default 2000
---@return any result
---@return gg.Error|nil err
function H.await(task, ms)
  ms = ms or 2000
  local done, res, err = false, nil, nil
  task:on_done(function(r, e)
    done, res, err = true, r, e
  end)
  if not vim.wait(ms, function()
    return done
  end, 2) then
    error(("task did not settle within %d ms"):format(ms), 2)
  end
  return res, err
end

--- Let scheduled callbacks run for `ms` milliseconds (tests only).
---@param ms? integer default 20
function H.flush(ms)
  vim.wait(ms or 20, function()
    return false
  end, 2)
end

--- The kinds of change (`Stack:changed`) screens other than the one that
--- made them hear of from now on: { issue = true, … }.
---@param stack gg.ui.Stack
---@return table<string, true>
function H.changes(stack)
  local heard = {}
  stack.store:subscribe(require("gg.ui.runtime.scope").new(), {
    on_change = function(kinds)
      for k in pairs(kinds) do
        heard[k] = true
      end
    end,
  })
  return heard
end

--- Wait (tests only) until `cond()` is true; raises after `ms`. What was
--- scheduled by then has run too: a view changes its state first and draws
--- in the next tick (`gg.ui.runtime.scope`).
---@param cond fun(): boolean
---@param ms? integer default 2000
function H.wait_for(cond, ms)
  ms = ms or 2000
  if not vim.wait(ms, cond, 2) then
    error(("condition not met within %d ms"):format(ms), 2)
  end
  local ran = false
  vim.schedule(function()
    ran = true
  end)
  vim.wait(ms, function()
    return ran
  end, 1)
end

H.TEST_HOST = "gitlab.example.com"
-- A fake token (not a GitLab token format) used to prove redaction.
H.TEST_TOKEN = "test-token-not-real-0001"

--- Configure gg with the fake backend and load fixture files (relative to
--- tests/fixtures). Retries are off unless `opts.retry` is given.
---@param files? string[]
---@param opts? { retry?: table, hosts?: table, log?: table, git?: table }
---@return gg.FakeBackend
function H.fake(files, opts)
  opts = opts or {}
  local fake = require("gg.gitlab.transport.backends.fake").new({ root = H.path("tests/fixtures") })
  for _, f in ipairs(files or {}) do
    fake:load(f)
  end
  local ok, err = require("gg").setup({
    gitlab = {
      hosts = opts.hosts or { [H.TEST_HOST] = { token = H.TEST_TOKEN } },
      transport = { backend = fake },
      retry = opts.retry or { max_attempts = 1 },
    },
    git = opts.git,
    log = opts.log or { level = "off" },
  })
  assert(ok, err and tostring(err))
  return fake
end

-- git in tests: no system or global configuration, a fixed identity
local git_env_done = false
local function git_env()
  if git_env_done then
    return
  end
  git_env_done = true
  local global = vim.fn.tempname()
  vim.fn.writefile({}, global)
  vim.env.GIT_CONFIG_NOSYSTEM = "1"
  vim.env.GIT_CONFIG_GLOBAL = global
  vim.env.GIT_AUTHOR_NAME = "Test User"
  vim.env.GIT_AUTHOR_EMAIL = "test@example.com"
  vim.env.GIT_COMMITTER_NAME = "Test User"
  vim.env.GIT_COMMITTER_EMAIL = "test@example.com"
end

--- Run git synchronously in `root` (tests only). Raises when it fails unless
--- `opts.ok` is set; returns stdout and the result. Without optional locks
--- (like gg's own reads): a `git status` polled by a test must not hold
--- `index.lock` while the code under test writes.
---@param root string
---@param args string[]
---@param opts? { ok?: boolean, stdin?: string, env?: table }
---@return string stdout
---@return vim.SystemCompleted
function H.git(root, args, opts)
  opts = opts or {}
  git_env()
  local argv = { "git" }
  vim.list_extend(argv, args)
  local env = vim.tbl_extend("force", { GIT_OPTIONAL_LOCKS = "0" }, opts.env or {})
  local res = vim.system(argv, { cwd = root, text = true, stdin = opts.stdin, env = env }):wait()
  if res.code ~= 0 and not opts.ok then
    error(("git %s failed (%d): %s"):format(table.concat(args, " "), res.code, res.stderr), 2)
  end
  return res.stdout, res
end

--- A new temporary git repository on branch "main" (tests only; remove it
--- with `H.rmrf`). With `opts.bare` a bare repository.
---@param opts? { bare?: boolean }
---@return string root normalized path
function H.git_repo(opts)
  git_env()
  local root = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(root, "p")
  -- resolve symlinks (macOS /var -> /private/var) so it matches rev-parse
  root = vim.fs.normalize(vim.uv.fs_realpath(root) or root)
  H.git(root, { "init", "-q", "-b", "main", (opts and opts.bare) and "--bare" or nil })
  return root
end

--- Write a file inside `root` (creating directories); `content` is a list
--- of lines or the exact text.
---@param root string
---@param rel string
---@param content string|string[]
function H.write(root, rel, content)
  local path = root .. "/" .. rel
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  if type(content) == "table" then
    content = table.concat(content, "\n") .. "\n"
  end
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
end

--- Commit everything in `root` with `message` (tests only); returns the sha.
---@param root string
---@param message string
---@return string sha
function H.commit_all(root, message)
  H.git(root, { "add", "-A" })
  H.git(root, { "commit", "-q", "--allow-empty", "-m", message })
  return vim.trim((H.git(root, { "rev-parse", "HEAD" })))
end

--- Remove a directory tree (tests only).
---@param path string
function H.rmrf(path)
  if path and path ~= "" and path ~= "/" then
    vim.fn.delete(path, "rf")
  end
end

--- Undo what sourcing `plugin/gg.lua` started for the git signs: no more
--- attaching on file reads, no attached buffers (tests only).
function H.signs_off()
  pcall(vim.api.nvim_del_augroup_by_name, "gg.ui.git.signs")
  if package.loaded["gg.ui.git.signs"] then
    require("gg.ui.git.signs").detach_all()
  end
end

--- Reset gg's configuration to the defaults with logging off.
function H.reset()
  require("gg").setup({ log = { level = "off" } })
end

return H
