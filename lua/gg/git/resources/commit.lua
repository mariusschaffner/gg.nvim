--- Commits: create or amend, and read a message.
local common = require("gg.git.resources.common")
local log = require("gg.git.resources.log")
local task = require("gg.core.task")

local M = {}

---@class gg.git.CommitOpts
---@field amend boolean|nil replace the last commit
---@field only boolean|nil with `amend`: change only the message, leave what is staged out of the commit (`--only`)
---@field allow_empty boolean|nil commit even when nothing is staged
---@field no_verify boolean|nil skip the pre-commit and commit-msg hooks
---@field signoff boolean|nil add a Signed-off-by trailer
---@field all boolean|nil stage modified and deleted tracked files first (`-a`)
---@field cleanup "whitespace"|"strip"|"verbatim"|nil how git cleans the message (default "whitespace": "#" lines are kept)

local CLEANUP = { whitespace = true, strip = true, verbatim = true }

--- Commit the index with `message` (passed on stdin, never on the command
--- line). Hooks run, so this uses `remote_timeout`. Resolves with the new
--- commit.
---@param root string
---@param message string
---@param opts? gg.git.CommitOpts
---@return gg.Task resolves with gg.git.Commit
function M.create(root, message, opts)
  opts = opts or {}
  local err = common.check_root(root)
  if not err and (type(message) ~= "string" or vim.trim(message) == "") then
    err = common.invalid("message", "must not be empty")
  end
  if not err and opts.only and not opts.amend then
    err = common.invalid("opts.only", "needs opts.amend")
  end
  if not err and opts.cleanup ~= nil and not CLEANUP[opts.cleanup] then
    err = common.invalid("opts.cleanup", 'must be "whitespace", "strip" or "verbatim"')
  end
  if err then
    return task.failed(err)
  end
  local args = { "commit", "--file=-", "--cleanup=" .. (opts.cleanup or "whitespace") }
  for _, f in ipairs({ { "amend", "--amend" }, { "only", "--only" }, { "allow_empty", "--allow-empty" }, { "no_verify", "--no-verify" }, { "signoff", "--signoff" }, { "all", "--all" } }) do
    if opts[f[1]] then
      table.insert(args, f[2])
    end
  end
  return task.run(function()
    local _, cerr = common.git(root, args, { write = true, slow = true, stdin = message }):await()
    if cerr then
      return nil, cerr
    end
    return log.get(root, "HEAD"):await()
  end)
end

--- The full message of a commit (default HEAD), e.g. to start an amend.
---@param root string
---@param rev? string
---@return gg.Task resolves with string
function M.message(root, rev)
  rev = rev or "HEAD"
  local err = common.first(common.check_root(root), common.check_name("rev", rev))
  if err then
    return task.failed(err)
  end
  return common.git(root, { "log", "-1", "--no-show-signature", "--format=%B", rev, "--" }, nil, function(res)
    return (res.stdout:gsub("%s+$", ""))
  end)
end

return M
