--- Runs git: the only module in gg that starts a git process.
---
--- Every command goes through `vim.system` with fixed flags and environment,
--- so its output is stable whatever the user's configuration: no pager, no
--- colour, unquoted paths, English messages (`LC_ALL=C`), no terminal prompts
--- and no editor. A command that only reads passes `GIT_OPTIONAL_LOCKS=0`, so
--- it never takes the index lock.
---
--- Local commands that write (`opts.write`) run one at a time per
--- repository, so quick successive edits never fail on `index.lock`.
---
--- Remote commands (`opts.remote`: fetch, pull, push) are started without a
--- controlling terminal, so neither git nor ssh can ask for a password or a
--- passphrase: they fail with an `auth` error instead of waiting for input.
local config = require("gg.git.config")
local errors = require("gg.core.errors")
local task = require("gg.core.task")

local M = {}

---@class gg.git.Result
---@field code integer exit code
---@field stdout string
---@field stderr string

---@class gg.git.RunOpts
---@field stdin string|nil written to git's standard input
---@field write boolean|nil the command changes the repository (queued per repository; takes locks)
---@field remote boolean|nil talks to a remote: `remote_timeout`, no terminal
---@field slow boolean|nil may run hooks (commit): `remote_timeout` instead of `timeout`
---@field timeout number|nil seconds; overrides the configured limit (0 = none)
---@field ok_codes integer[]|nil exit codes besides 0 that are not failures
---@field on_stderr fun(line: string)|nil stderr lines (progress, split on CR and LF), on the main loop
---@field env table<string, string>|nil extra environment
---@field conflict_style string|nil the command can leave conflicts: `-c merge.conflictStyle=<style>`

---@class gg.git.StreamOpts : gg.git.RunOpts
---@field on_records fun(records: string[]) called on the main loop with each batch of complete records
---@field sep string|nil record separator (default "\n"; "\0" for `-z` output)

---@class gg.git.StreamResult
---@field code integer
---@field stderr string
---@field records integer how many records were delivered

--- Flags passed before every command.
M.FLAGS = { "--no-pager", "-c", "core.quotepath=false", "-c", "color.ui=never" }

--- Environment of every command (`GIT_OPTIONAL_LOCKS=0` is added for reads).
M.ENV = {
  GIT_TERMINAL_PROMPT = "0",
  LC_ALL = "C",
  GIT_EDITOR = "false",
  GIT_SEQUENCE_EDITOR = "false",
  GIT_MERGE_AUTOEDIT = "no",
}

-- stderr kept for error messages
local STDERR_CAP = 64 * 1024

--- The git subcommand of an argument list (the first word that is not an
--- option or an option's value), for messages.
---@param args string[]
---@return string
function M.subcommand(args)
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "-c" or a == "-C" then
      i = i + 2
    elseif a:sub(1, 1) == "-" then
      i = i + 1
    else
      return a
    end
  end
  return "git"
end

--- The full argv of a command: the executable, the fixed flags, then `args`.
---@param args string[]
---@param cmd? string default: the configured `git.cmd`
---@return string[]
function M.argv(args, cmd)
  local argv = { cmd or config.get().cmd }
  vim.list_extend(argv, M.FLAGS)
  vim.list_extend(argv, args)
  return argv
end

-- Classification of a failed command, first match wins. Matched against the
-- lowercased stderr and stdout (LC_ALL=C keeps the messages in English).
local RULES = {
  { "not_a_repo", { "not a git repository", "must be run in a work tree" } },
  { "not_found", { "repository not found", "does not appear to be a git repository", "could not be found" } },
  {
    "auth",
    {
      "authentication failed", "could not read username", "could not read password", "terminal prompts disabled",
      "permission denied (publickey", "host key verification failed", "access denied", "invalid username or password",
      "returned error: 401", "returned error: 403", "could not read from remote repository",
    },
  },
  {
    "network",
    {
      "could not resolve host", "connection refused", "connection timed out", "network is unreachable",
      "failed to connect", "operation timed out", "connection reset", "unable to access",
    },
  },
  {
    "conflict",
    {
      "conflict", "needs merge", "unmerged", "would be overwritten", "patch does not apply", "patch failed",
      "not possible to fast-forward", "[rejected]", "non-fast-forward", "your local changes", "already exists",
      "not fully merged", "untracked working tree files",
    },
  },
  {
    "not_found",
    {
      "unknown revision", "bad revision", "ambiguous argument", "did not match any", "does not exist",
      "exists on disk, but not in", "not a valid", "invalid object name", "invalid reference", "no such ref",
      "couldn't find remote ref", "no such remote", "not found", "no stash entries", "needed a single revision",
      "does not have any commits", "no such path",
    },
  },
}

local function classify(text)
  text = text:lower()
  for _, rule in ipairs(RULES) do
    for _, needle in ipairs(rule[2]) do
      if text:find(needle, 1, true) then
        return rule[1]
      end
    end
  end
  return "git"
end

-- the most telling line of git's output: the first fatal/error line, else
-- the first (stderr) or last (stdout: "nothing to commit, ...") line that is
-- not a hint
local function headline(text, last)
  local plain
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    line = vim.trim(line:gsub("\r", ""))
    local msg = line:match("^fatal:%s*(.*)$") or line:match("^error:%s*(.*)$")
    if msg and msg ~= "" then
      return msg
    end
    if line ~= "" and not line:match("^hint:") and (last or not plain) then
      plain = line
    end
  end
  return plain
end

--- The normalized error of a failed command (pure). The kind comes from the
--- output: `not_a_repo`, `not_found`, `auth`, `network`, `conflict`, else
--- `git`. The message names the subcommand and git's own words; stderr,
--- stdout and the arguments are kept in `details`, all redacted.
---@param args string[]
---@param res { code: integer, stdout?: string, stderr?: string }
---@return gg.Error
function M.error(args, res)
  local stderr, stdout = res.stderr or "", res.stdout or ""
  local kind = classify(stderr .. "\n" .. stdout)
  local line = headline(stderr) or headline(stdout, true) or ("exited with code %d"):format(res.code)
  return errors.new(kind, ("git %s: %s"):format(M.subcommand(args), line), {
    details = { args = args, code = res.code, stderr = stderr ~= "" and stderr or nil, stdout = stdout ~= "" and stdout:sub(1, STDERR_CAP) or nil },
  })
end

-- one write at a time per repository: key -> waiting starters (present while one runs)
local queues = {}

local function enqueue(key, start)
  local q = queues[key]
  if not q then
    queues[key] = {}
    start()
    return function() end
  end
  table.insert(q, start)
  return function()
    for i, s in ipairs(q) do
      if s == start then
        table.remove(q, i)
        return
      end
    end
  end
end

local function release(key)
  local q = queues[key]
  if not q then
    return
  end
  local nxt = table.remove(q, 1)
  if nxt then
    nxt()
  else
    queues[key] = nil
  end
end

local function check(root, args)
  if type(args) ~= "table" or #args == 0 then
    return errors.new("validation", "git: args must be a non-empty list of strings", { details = { key = "args" } })
  end
  for _, a in ipairs(args) do
    if type(a) ~= "string" then
      return errors.new("validation", "git: every argument must be a string", { details = { key = "args" } })
    end
  end
  if root ~= nil then
    if type(root) ~= "string" or root == "" then
      return errors.new("validation", "git: root must be a directory path", { details = { key = "root" } })
    end
    local stat = vim.uv.fs_stat(root)
    if not stat or stat.type ~= "directory" then
      return errors.new("not_a_repo", ("not a directory: %s"):format(root), { details = { root = root } })
    end
  end
  return nil
end

-- a line splitter for streamed output: feed(data) returns the complete records
local function splitter(sep)
  local rest = ""
  return function(data, final)
    local out = {}
    if data then
      rest = rest .. data
    end
    local pos = 1
    while true do
      local s = rest:find(sep, pos, true)
      if not s then
        break
      end
      table.insert(out, rest:sub(pos, s - 1))
      pos = s + #sep
    end
    rest = rest:sub(pos)
    if final and rest ~= "" then
      table.insert(out, rest)
      rest = ""
    end
    return out
  end
end

-- start git; `stream` = { on_records, sep } or nil to buffer stdout
local function spawn(root, args, opts, stream)
  opts = opts or {}
  local err = check(root, args)
  if err then
    return task.failed(err)
  end
  local cfg = config.get()
  local seconds = opts.timeout
  if seconds == nil then
    seconds = (opts.remote or opts.slow) and cfg.remote_timeout or cfg.timeout
  end
  local env = vim.tbl_extend("force", {}, M.ENV, opts.env or {})
  if not opts.write and not opts.remote then
    env.GIT_OPTIONAL_LOCKS = "0"
  end
  local ok_codes = { [0] = true }
  for _, c in ipairs(opts.ok_codes or {}) do
    ok_codes[c] = true
  end
  if opts.conflict_style then
    args = vim.list_extend({ "-c", "merge.conflictStyle=" .. opts.conflict_style }, args)
  end
  local argv = M.argv(args, cfg.cmd)

  return task.new(function(resolve, reject, on_cancel)
    local proc, timer
    local finished, cancelled = false, false
    local stderr_parts, stderr_len = {}, 0
    local records = 0
    local queued = opts.write and not opts.remote and root ~= nil
    local key = queued and vim.fs.normalize(root) or nil

    local function finish()
      if finished then
        return false
      end
      finished = true
      if timer then
        timer:stop()
        timer:close()
        timer = nil
      end
      if key then
        release(key)
      end
      return true
    end

    local split_out = stream and splitter(stream.sep or "\n") or nil
    local split_err = opts.on_stderr and splitter("\n") or nil

    local function on_stdout(_, data)
      if cancelled or not split_out then
        return
      end
      local recs = split_out(data, data == nil)
      if #recs > 0 then
        records = records + #recs
        vim.schedule(function()
          if not cancelled then
            stream.on_records(recs)
          end
        end)
      end
    end

    local function on_stderr(_, data)
      if data and stderr_len < STDERR_CAP then
        table.insert(stderr_parts, data)
        stderr_len = stderr_len + #data
      end
      if split_err and not cancelled then
        local lines = split_err(data and data:gsub("\r", "\n") or nil, data == nil)
        if #lines > 0 then
          vim.schedule(function()
            if cancelled then
              return
            end
            for _, line in ipairs(lines) do
              if line ~= "" then
                opts.on_stderr(line)
              end
            end
          end)
        end
      end
    end

    local function on_exit(obj)
      vim.schedule(function()
        if cancelled or not finish() then
          return
        end
        local stderr = table.concat(stderr_parts)
        local res = { code = obj.code, stdout = obj.stdout or "", stderr = stderr }
        if obj.signal and obj.signal ~= 0 and obj.code == 0 then
          res.code = 128 + obj.signal
        end
        if not ok_codes[res.code] then
          reject(M.error(args, res))
        elseif stream then
          resolve({ code = res.code, stderr = stderr, records = records })
        else
          resolve(res)
        end
      end)
    end

    local function start()
      if cancelled then
        return
      end
      local ok, p = pcall(vim.system, argv, {
        cwd = root,
        env = env,
        stdin = opts.stdin,
        text = false,
        stdout = stream and on_stdout or nil, -- nil collects it (0.10 has no `true`)
        stderr = on_stderr,
        detach = opts.remote or nil,
      }, on_exit)
      if not ok then
        finish()
        reject(errors.new("git", ("could not run git (%s): %s"):format(cfg.cmd, tostring(p)), { details = { cmd = cfg.cmd } }))
        return
      end
      proc = p
      if seconds and seconds > 0 then
        timer = vim.uv.new_timer()
        timer:start(math.floor(seconds * 1000), 0, function()
          pcall(proc.kill, proc, 15)
          -- settle now: a child of git (a hook, ssh) may hold the pipes open
          vim.schedule(function()
            if cancelled or not finish() then
              return
            end
            reject(errors.new("timeout", ("git %s did not finish within %s s"):format(M.subcommand(args), seconds), {
              details = { args = args, stderr = stderr_len > 0 and table.concat(stderr_parts) or nil },
            }))
          end)
        end)
      end
    end

    local unqueue = key and enqueue(key, start) or nil
    if not key then
      start()
    end

    on_cancel(function()
      if finished then
        return
      end
      cancelled = true
      if proc then
        pcall(proc.kill, proc, 15)
        finish()
      else
        -- still waiting in the queue: never started
        finished = true
        if unqueue then
          unqueue()
        end
      end
    end)
  end)
end

--- Run git in `root` (the working directory; nil = Neovim's) and buffer its
--- output. Resolves with `{ code, stdout, stderr }` when the exit code is 0
--- or in `opts.ok_codes`; otherwise fails with a normalized error (see
--- `M.error`). Cancelling kills the process.
---@param root string|nil
---@param args string[] arguments after the fixed flags, e.g. { "status", "-z" }
---@param opts? gg.git.RunOpts
---@return gg.Task resolves with gg.git.Result
function M.run(root, args, opts)
  return spawn(root, args, opts, nil)
end

--- Run git and feed its standard output to `opts.on_records` in batches of
--- complete records, without buffering it (large logs). Resolves with
--- `{ code, stderr, records }` once git has exited and every batch has been
--- delivered.
---@param root string|nil
---@param args string[]
---@param opts gg.git.StreamOpts
---@return gg.Task resolves with gg.git.StreamResult
function M.stream(root, args, opts)
  if type(opts) ~= "table" or type(opts.on_records) ~= "function" then
    return task.failed(errors.new("validation", "git: opts.on_records is required", { details = { key = "on_records" } }))
  end
  return spawn(root, args, opts, { on_records = opts.on_records, sep = opts.sep })
end

return M
