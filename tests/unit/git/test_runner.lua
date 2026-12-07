-- gg.git.runner: argv, environment, error mapping, timeouts, cancel,
-- streaming and the per-repository write queue. Uses real git.
local H = require("tests.helpers")
local runner = require("gg.git.runner")
local eq = MiniTest.expect.equality

local root
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      root = H.git_repo()
    end,
    post_case = function()
      H.reset()
      H.rmrf(root)
    end,
  },
})

T["argv: fixed flags first"] = function()
  eq(runner.argv({ "status" }, "git"), { "git", "--no-pager", "-c", "core.quotepath=false", "-c", "color.ui=never", "status" })
end

T["subcommand skips options and -c values"] = function()
  eq(runner.subcommand({ "-c", "a=b", "--no-pager", "log", "-1" }), "log")
  eq(runner.subcommand({ "-C", "dir", "push" }), "push")
  eq(runner.subcommand({ "--version" }), "git")
end

T["error: kinds from git's output"] = function()
  local function kind(stderr, stdout)
    return runner.error({ "x" }, { code = 1, stderr = stderr, stdout = stdout }).kind
  end
  eq(kind("fatal: not a git repository (or any of the parent directories): .git"), "not_a_repo")
  eq(kind("fatal: ambiguous argument 'nope': unknown revision or path not in the working tree."), "not_found")
  eq(kind("error: pathspec 'x' did not match any file(s) known to git"), "not_found")
  eq(kind("fatal: path 'x' does not exist in 'HEAD'"), "not_found")
  eq(kind("error: No such remote 'up'"), "not_found")
  eq(kind("ERROR: Repository not found.\nfatal: Could not read from remote repository."), "not_found")
  eq(kind("git@host: Permission denied (publickey).\nfatal: Could not read from remote repository."), "auth")
  eq(kind("fatal: could not read Username for 'https://host': terminal prompts disabled"), "auth")
  eq(kind("fatal: unable to access 'https://host/x.git/': The requested URL returned error: 403"), "auth")
  eq(kind("fatal: unable to access 'https://host/': Could not resolve host: host"), "network")
  eq(kind("", "CONFLICT (content): Merge conflict in a.txt\nAutomatic merge failed"), "conflict")
  eq(kind("error: patch failed: a.txt:1\nerror: a.txt: patch does not apply"), "conflict")
  eq(kind(" ! [rejected]        main -> main (fetch first)\nerror: failed to push some refs"), "conflict")
  eq(kind("fatal: Not possible to fast-forward, aborting."), "conflict")
  eq(kind("fatal: a branch named 'x' already exists"), "conflict")
  eq(kind("", "nothing to commit, working tree clean"), "git")
end

T["error: message names the subcommand and git's words; details are redacted"] = function()
  local err = runner.error({ "push", "origin", "main" }, {
    code = 128,
    stderr = "hint: something\nfatal: unable to access 'https://user:secret-pass@host/x.git/': Could not resolve host: host\n",
  })
  eq(err.kind, "network")
  eq(err.message:find("^git push: unable to access") ~= nil, true)
  eq(err.message:find("secret%-pass"), nil)
  eq(err.details.stderr:find("secret%-pass"), nil)
  eq(err.details.code, 128)
  eq(err.details.args, { "push", "origin", "main" })
  -- no output: the exit code
  eq(runner.error({ "x" }, { code = 3 }).message, "git x: exited with code 3")
end

T["run: resolves with stdout; fails with a mapped error"] = function()
  local res = H.await(runner.run(root, { "rev-parse", "--is-inside-work-tree" }))
  eq(vim.trim(res.stdout), "true")
  eq(res.code, 0)
  local _, err = H.await(runner.run(root, { "rev-parse", "--verify", "nope" }))
  eq(err.kind, "not_found")
  eq(err.details.code, 128)
end

T["run: ok_codes are not failures"] = function()
  local res = H.await(runner.run(root, { "rev-parse", "--verify", "--quiet", "HEAD" }, { ok_codes = { 1 } }))
  eq(res.code, 1)
end

T["run: outside a repository and in a missing directory"] = function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local _, err = H.await(runner.run(dir, { "status" }))
  eq(err.kind, "not_a_repo")
  vim.fn.delete(dir, "rf")
  _, err = H.await(runner.run(dir .. "/missing", { "status" }))
  eq(err.kind, "not_a_repo")
end

T["run: invalid arguments"] = function()
  local _, err = H.await(runner.run(root, {}))
  eq(err.kind, "validation")
  _, err = H.await(runner.run(root, { "status", 1 }))
  eq(err.kind, "validation")
end

T["run: a missing executable"] = function()
  require("gg").setup({ git = { cmd = "gg-no-such-git-binary" }, log = { level = "off" } })
  local _, err = H.await(runner.run(root, { "status" }))
  eq(err.kind, "git")
  eq(err.message:find("could not run git") ~= nil, true)
end

T["run: the environment; reads take no optional locks"] = function()
  local function env(opts)
    local res = H.await(runner.run(root, { "-c", "alias.env=!env", "env" }, opts))
    local out = {}
    for line in res.stdout:gmatch("[^\n]+") do
      local k, v = line:match("^([%w_]+)=(.*)$")
      if k then
        out[k] = v
      end
    end
    return out
  end
  local read = env()
  eq(read.GIT_TERMINAL_PROMPT, "0")
  eq(read.LC_ALL, "C")
  eq(read.GIT_EDITOR, "false")
  eq(read.GIT_OPTIONAL_LOCKS, "0")
  local write = env({ write = true })
  eq(write.GIT_OPTIONAL_LOCKS, nil)
  eq(env({ env = { GG_TEST = "1" } }).GG_TEST, "1")
end

T["run: stdin"] = function()
  local res = H.await(runner.run(root, { "hash-object", "--stdin" }, { stdin = "hello\n" }))
  eq(vim.trim(res.stdout), "ce013625030ba8dba906f756967f9e9ca394464a")
end

T["run: a command past its timeout is killed"] = function()
  local _, err = H.await(runner.run(root, { "-c", "alias.slow=!sleep 5", "slow" }, { timeout = 0.2 }), 3000)
  eq(err.kind, "timeout")
  eq(err.message:find("did not finish within 0.2 s") ~= nil, true)
end

T["run: the configured timeout applies; remote and slow commands use remote_timeout"] = function()
  require("gg").setup({ git = { timeout = 0.2, remote_timeout = 0 }, log = { level = "off" } })
  local _, err = H.await(runner.run(root, { "-c", "alias.slow=!sleep 5", "slow" }), 3000)
  eq(err.kind, "timeout")
  local res = H.await(runner.run(root, { "-c", "alias.slow=!sleep 0.4", "slow" }, { slow = true }), 3000)
  eq(res.code, 0)
end

T["run: cancel kills the process and never calls back"] = function()
  local called = false
  local t = runner.run(root, { "-c", "alias.slow=!sleep 5", "slow" })
  t:on_done(function()
    called = true
  end)
  t:cancel()
  H.flush(100)
  eq(called, false)
  eq(t:is_cancelled(), true)
end

T["run: progress lines on stderr"] = function()
  local lines = {}
  H.await(runner.run(root, { "-c", "alias.p=!printf 'a\\rb\\nc\\n' >&2", "p" }, {
    on_stderr = function(l)
      table.insert(lines, l)
    end,
  }))
  eq(lines, { "a", "b", "c" })
end

T["stream: records in batches, nothing buffered"] = function()
  for i = 1, 5 do
    H.write(root, "f.txt", tostring(i))
    H.commit_all(root, "c" .. i)
  end
  local got = {}
  local res = H.await(runner.stream(root, { "log", "-z", "--format=%s" }, {
    sep = "\0",
    on_records = function(recs)
      vim.list_extend(got, recs)
    end,
  }))
  eq(got, { "c5", "c4", "c3", "c2", "c1" })
  eq(res.records, 5)
  eq(res.stdout, nil)
  local _, err = H.await(runner.stream(root, { "log" }, {}))
  eq(err.kind, "validation")
end

T["writes run one at a time per repository"] = function()
  local tasks = {}
  for i = 1, 8 do
    H.write(root, ("f%d.txt"):format(i), "x")
  end
  for i = 1, 8 do
    table.insert(tasks, runner.run(root, { "add", ("f%d.txt"):format(i) }, { write = true }))
  end
  local res, err = H.await(require("gg.core.task").all(tasks), 5000)
  eq(err, nil)
  eq(#res, 8)
  local status = H.git(root, { "status", "--porcelain" })
  eq(select(2, status:gsub("\nA ", "")) + (status:sub(1, 2) == "A " and 1 or 0), 8)
end

T["a cancelled queued write never starts"] = function()
  local first = runner.run(root, { "-c", "alias.slow=!sleep 0.3", "slow" }, { write = true })
  H.write(root, "q.txt", "x")
  local second = runner.run(root, { "add", "q.txt" }, { write = true })
  second:cancel()
  H.await(first, 3000)
  H.flush(100)
  eq(vim.trim((H.git(root, { "status", "--porcelain" }))), "?? q.txt")
  -- the queue moves on
  eq(H.await(runner.run(root, { "add", "q.txt" }, { write = true })).code, 0)
end

return T
