--- gg.ui.git: the screens of the local repository, and `:GG`.
---
--- `:GG` opens the status of the repository of the current buffer (else of
--- the current directory) as the bottom of a screen stack; the log,
--- branches and diff screens are pushed on top of it, or start their
--- own stack from `:GG log`, `:GG branches`, `:GG diff`. `:GG blame`
--- opens (or closes) the blame column beside the current window.
--- `:GG fetch`, `:GG pull`, `:GG push` and `:GG stash` run without a
--- screen. `:GG rebase <ref>` and `:GG rebase -i <commit>` open the rebase
--- editor over the status; `:GG rebase continue|skip|abort|undo` follow or
--- undo a rebase. `:GG resolve [path]` opens the files in conflict in the
--- diff viewer's merge layout. `:GG gitlab [project]` opens the GitLab
--- picker (as `:Gitlab`), `:GG dashboard` the projects of a folder
--- (`gg.ui.dashboard`).
local act = require("gg.ui.git.act")
local frame = require("gg.ui.components.frame")
local git = require("gg.git")
local stacks = require("gg.ui.runtime.stack")

local M = {}

--- The subcommands of `:GG`, in completion order.
M.SUBCOMMANDS = { "status", "log", "branches", "blame", "diff", "commit", "rebase", "resolve", "continue", "skip", "abort", "fetch", "pull", "push", "stash", "gitlab", "dashboard" }

--- The words after `:GG rebase` besides a ref.
M.REBASE_WORDS = { "continue", "skip", "abort", "undo", "-i" }

local function notify(msg, level)
  vim.notify("gg.ui: " .. msg, level or vim.log.levels.INFO)
end

--- The file of buffer `buf` (0: current) when it is a file on disk, else nil.
---@param buf? integer
---@return string|nil
function M.buf_file(buf)
  local name = vim.api.nvim_buf_get_name(buf or 0)
  if name == "" or name:match("^%a[%w+.-]*://") or vim.bo[buf or 0].buftype ~= "" then
    return nil
  end
  local real = vim.uv.fs_realpath(name)
  return real and vim.fs.normalize(real) or nil
end

--- Resolve the repository of `path` (default: the current buffer's file,
--- else the current directory); `cb(root)` only when there is one.
---@param path? string
---@param cb fun(root: string)
function M.resolve(path, cb)
  -- in a git screen: its repository
  local at = frame.of()
  local from = path or (at and at.root)
  if not from then
    local file = M.buf_file(0)
    from = file and vim.fs.dirname(file) or vim.uv.cwd()
  end
  git.repo.root(from):on_done(function(root, err)
    if err then
      local msg = err.kind == "not_a_repo" and ("not a git repository: " .. tostring(from)) or (err.message or tostring(err))
      return notify(msg, vim.log.levels.ERROR)
    end
    cb(root)
  end)
end

local function cfg()
  return require("gg.ui.config").get()
end

--- A new stack for the screens of `root`, called after `what` it shows. It
--- opens where the option `window` says, or at `place`.
---@param root string
---@param what string "status", "log/main", …
---@param place? gg.ui.Place|"float"
---@return gg.ui.Stack
function M.stack(root, what, place)
  return stacks.new({ name = ("gg://%s//%s"):format(root, what), place = place or cfg().window })
end

-- `open(ctx)`'s screen as the first of a new stack, or what is open already
-- under that name (its `open` result, as the second value)
local function start(root, what, open, place)
  require("gg.ui.highlights").setup()
  local stack = M.stack(root, what, place)
  local known = stack:find_frame()
  if known and known.owner then
    known:go()
    return nil, known.owner
  end
  local view
  stack:push(function(s)
    if s.frame then
      s.frame.root = root
    end
    view = open({ stack = s, cfg = cfg(), root = root })
    return view.screen
  end)
  if stack.frame then
    stack.frame.owner = view
  end
  return view, nil
end

-- `open(ctx)`'s screen on top of `ctx.stack`
local function push(ctx, open)
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return open(c).screen
  end)
end

--- Open the log of `root` as a screen of its own, at `place` (default: the
--- options `git.log_window`, `window`). One that is open already is shown
--- again.
---@param root string
---@param opts gg.ui.git.LogOpts
---@param place? gg.ui.Place|"float"
function M.open_log(root, opts, place)
  local what = { "log", opts.all and "--all" or opts.rev or "HEAD" }
  vim.list_extend(what, opts.paths or {})
  local _, known = start(root, table.concat(what, "/"), function(ctx)
    return require("gg.ui.git.log.view").open(ctx, opts)
  end, place or (cfg().git or {}).log_window)
  if known then
    known:load()
  end
end

--- Open the status screen; one that is open already is shown again.
---@param opts? { path?: string, commit?: boolean, place?: gg.ui.Place|"float" } `commit`: open the commit popup at once
function M.status(opts)
  opts = opts or {}
  M.resolve(opts.path, function(root)
    local view, known = start(root, "status", function(ctx)
      return require("gg.ui.git.status.view").open(ctx)
    end, opts.place)
    view = view or known
    if known then
      known:load()
    end
    if view and opts.commit then
      view.after_load = function()
        view:commit(false)
      end
    end
  end)
end

--- Push the status screen of `ctx.root` on `ctx.stack` (the dashboard's).
---@param ctx gg.ui.git.Ctx
---@return gg.ui.Screen|nil
function M.push_status(ctx)
  return push(ctx, function(c)
    return require("gg.ui.git.status.view").open(c)
  end)
end

--- Push the log screen on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@param opts? gg.ui.git.LogOpts
---@return gg.ui.Screen|nil
function M.log(ctx, opts)
  return push(ctx, function(c)
    return require("gg.ui.git.log.view").open(c, opts)
  end)
end

--- Push the branches screen on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@return gg.ui.Screen|nil
function M.branches(ctx)
  return push(ctx, function(c)
    return require("gg.ui.git.branches.view").open(c)
  end)
end

--- Blame `path` from the git screens: edit the file in their place and open
--- the blame column beside it (`gg.ui.git.blame.view`).
---@param ctx gg.ui.git.Ctx
---@param path string relative to the root
function M.blame(ctx, path)
  ctx.stack:leave(function()
    local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(ctx.root .. "/" .. path))
    if not ok then
      return notify(tostring(err), vim.log.levels.ERROR)
    end
    require("gg.ui.git.blame.view").open({ root = ctx.root, path = path, cfg = ctx.cfg })
  end)
end

--- Push the diff viewer on a git diff on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@param opts gg.ui.git.DiffOpts
---@return gg.ui.Screen|nil
function M.diff(ctx, opts)
  return require("gg.ui.git.source").open(ctx, opts)
end

--- The log's options from the words after `:GG log`: `--all`, a rev, and
--- a file (`%` is the current buffer's, or a path that exists, or any word
--- after `--`): one file is its history, followed across renames.
---@param root string
---@param args string[]
---@param file? string the current buffer's file (absolute)
---@return gg.ui.git.LogOpts|nil
---@return string|nil why not
function M.log_opts(root, args, file)
  local opts, paths, dashed = {}, {}, false
  local function rel(abs)
    abs = vim.fs.normalize(abs)
    if abs:sub(1, #root + 1) == root .. "/" then
      return abs:sub(#root + 2)
    end
  end
  for _, a in ipairs(args) do
    if a == "--" then
      dashed = true
    elseif a == "--all" and not dashed then
      opts.all = true
    elseif a == "%" then
      local p = file and rel(file)
      if not p then
        return nil, "The current buffer is not a file of the repository"
      end
      table.insert(paths, p)
    elseif dashed then
      table.insert(paths, (a:gsub("^%./", "")))
    elseif vim.uv.fs_stat(root .. "/" .. a) then
      table.insert(paths, (a:gsub("^%./", "")))
    elseif vim.startswith(a, "/") and vim.uv.fs_stat(a) and rel(a) then
      table.insert(paths, rel(a))
    elseif not opts.rev then
      opts.rev = a
    else
      return nil, "Not a revision or a file of the repository: " .. a
    end
  end
  if #paths > 0 then
    opts.paths = paths
  end
  return opts
end

-- the arguments of `:GG diff`: none (unstaged), --staged, a rev, a..b
local function diff_opts(root, args)
  local a = args[1]
  if not a then
    return { root = root, kind = "worktree" }
  end
  if a == "--staged" or a == "--cached" then
    return { root = root, kind = "index" }
  end
  local from, to = a:match("^(.-)%.%.%.?(.*)$")
  if from then
    return { root = root, kind = "revs", from = from ~= "" and from or "HEAD", to = to ~= "" and to or "HEAD" }
  end
  return { root = root, kind = "revs", from = a }
end

--- Run `:GG <args>`.
---@param args string[] the words after `:GG`
---@param mods? table the command's modifiers (`:tab`, `:vertical`, …): where its screen opens
function M.command(args, mods)
  local sub = args[1] or "status"
  local place = frame.place_of(mods)
  local rest = { unpack(args, 2) }
  if sub == "gitlab" then
    return require("gg.ui").open({ project = rest[1], place = place })
  end
  if sub == "dashboard" then
    return require("gg.ui.dashboard").open({ place = place })
  end
  if sub == "status" then
    return M.status({ place = place })
  end
  if sub == "commit" then
    return M.status({ commit = true, place = place })
  end
  local win = vim.api.nvim_get_current_win()
  -- `:GG blame` in the blame column closes it
  local column = sub == "blame" and require("gg.ui.git.blame.view").get(win)
  if column then
    return column:close()
  end
  local file = M.buf_file(0)
  M.resolve(nil, function(root)
    if sub == "log" then
      local opts, why = M.log_opts(root, rest, file)
      if not opts then
        return act.refuse(why)
      end
      M.open_log(root, opts, place)
    elseif sub == "branches" then
      local _, known = start(root, "branches", function(ctx)
        return require("gg.ui.git.branches.view").open(ctx)
      end, place)
      if known then
        known:load()
      end
    elseif sub == "blame" then
      if not file or file:sub(1, #root + 1) ~= root .. "/" then
        return act.refuse("The current buffer is not a file of the repository")
      end
      if not vim.api.nvim_win_is_valid(win) then
        return
      end
      require("gg.ui.git.blame.view").toggle({ root = root, path = file:sub(#root + 2), win = win, cfg = cfg() })
    elseif sub == "diff" then
      local opts = diff_opts(root, rest)
      start(root, table.concat({ "diff", unpack(rest) }, "/"), function(ctx)
        return require("gg.ui.diff").open(ctx, require("gg.ui.git.source").spec(ctx, opts))
      end, place)
    elseif sub == "resolve" then
      local path = rest[1]
      if not path and file and file:sub(1, #root + 1) == root .. "/" then
        path = file:sub(#root + 2)
      end
      git.conflict.list(root):on_done(function(list, err)
        if err then
          return act.refuse(act.failure("Resolve", err))
        end
        if #list == 0 then
          return act.refuse("No conflicts to resolve")
        end
        local want
        for _, c in ipairs(list) do
          if c.path == path then
            want = path
          end
        end
        start(root, "resolve", function(ctx)
          return require("gg.ui.diff").open(ctx, require("gg.ui.git.resolve").spec(ctx, { root = root, path = want }))
        end, place)
      end)
    elseif sub == "fetch" then
      local prune = vim.tbl_contains(rest, "--prune") or (cfg().git or {}).fetch_prune
      require("gg.ui.git.remote").fetch({ root = root }, { all = vim.tbl_contains(rest, "--all"), prune = prune })
    elseif sub == "pull" then
      require("gg.ui.git.remote").pull({ root = root })
    elseif sub == "push" then
      require("gg.ui.git.remote").push({ root = root }, nil)
    elseif sub == "rebase" then
      M.rebase_command(root, rest)
    elseif sub == "continue" or sub == "skip" or sub == "abort" then
      -- whatever is in progress: a rebase, a merge, a cherry-pick, a revert
      require("gg.ui.git.operation").command({ root = root, cfg = cfg() }, sub)
    elseif sub == "stash" then
      local message = #rest > 0 and table.concat(rest, " ") or nil
      act.run({
        what = "Stash",
        task = function()
          return git.stash.push(root, { message = message, include_untracked = true })
        end,
        success = function(ok)
          return ok and "Stashed the changes" or "Nothing to stash"
        end,
      })
    else
      notify(("unknown subcommand %q (%s)"):format(sub, table.concat(M.SUBCOMMANDS, ", ")), vim.log.levels.ERROR)
    end
  end)
end

--- Run `:GG rebase <args>` in repository `root`.
---@param root string
---@param args string[]
function M.rebase_command(root, args)
  local rebase = require("gg.ui.git.rebase")
  local ctx = { root = root, cfg = cfg() }
  local word = args[1]
  if word == "continue" or word == "skip" or word == "abort" then
    -- the same as :GG continue|skip|abort
    return require("gg.ui.git.operation").command(ctx, word)
  elseif word == "undo" then
    return rebase.undo(ctx)
  elseif word == "-i" then
    if not args[2] then
      return act.refuse("Usage: :GG rebase -i <commit>")
    end
    return rebase.start_stack(root, args[2], "above")
  elseif word and word ~= "" then
    return rebase.start_stack(root, word, "onto")
  end
  act.refuse("Usage: :GG rebase <branch> | -i <commit> | continue | skip | abort | undo")
end

--- Completion of `:GG`: the subcommands, then branch names for `log`.
---@param arglead string
---@param cmdline string
---@return string[]
function M.complete(arglead, cmdline)
  local words = vim.split(vim.trim(cmdline), "%s+")
  local n = #words - (cmdline:match("%s$") and 0 or 1)
  local out = {}
  if n <= 1 then
    for _, s in ipairs(M.SUBCOMMANDS) do
      if s:sub(1, #arglead) == arglead then
        table.insert(out, s)
      end
    end
  elseif (words[2] == "diff" or words[2] == "log" or words[2] == "rebase" or words[2] == "fetch") and n == 2 then
    local words_of = { diff = { "--staged" }, log = { "--all" }, rebase = M.REBASE_WORDS, fetch = { "--all", "--prune" } }
    for _, s in ipairs(words_of[words[2]]) do
      if s:sub(1, #arglead) == arglead then
        table.insert(out, s)
      end
    end
  end
  return out
end

return M
