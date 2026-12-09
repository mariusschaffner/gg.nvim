--- Running a change to the repository from a git screen: the request, an
--- error notice when it fails, a notice when it succeeds and there is
--- something to say, and the screens below told (`stack:changed("git")`).
---
--- Staging a line is not worth a notice; a commit or a push is. Errors use
--- git's own message, with a hint for the kinds the user can act on.
local M = {}

--- The kind of change the git screens tell their stack (`stack:changed`).
M.CHANGED = "git"

local function notify(msg, level)
  vim.notify("gg.ui: " .. msg, level or vim.log.levels.INFO)
end

--- The text of a failure: "<what> failed: <git's message>", with a hint for
--- missing credentials and a rejected push.
---@param what string e.g. "Push"
---@param err gg.Error
---@return string
function M.failure(what, err)
  local msg = (err and (err.message or tostring(err))) or "unknown error"
  local out = ("%s failed: %s"):format(what, msg)
  if err and err.kind == "auth" then
    out = out .. " (configure a credential helper or an SSH key)"
  elseif err and err.kind == "conflict" and what == "Push" then
    out = out .. " (fetch or pull first)"
  end
  return out
end

---@class gg.ui.git.ActOpts
---@field what string capitalised, for the failure notice: "Stage", "Commit"
---@field task fun(): gg.Task
---@field stack? gg.ui.Stack told `changed("git")` after a success
---@field alive? fun(): boolean false once the screen closed: nothing more happens
---@field busy? string a notice when it starts (none by default)
---@field success? string|fun(result: any): string|nil a notice after a success
---@field done? fun(result: any, err: gg.Error|nil)

--- Run a change.
---@param opts gg.ui.git.ActOpts
---@return gg.Task
function M.run(opts)
  if opts.busy then
    notify(opts.busy)
  end
  local t = opts.task()
  t:on_done(function(result, err)
    if opts.alive and not opts.alive() then
      return
    end
    if err then
      notify(M.failure(opts.what, err), vim.log.levels.ERROR)
    else
      if opts.stack then
        opts.stack:changed(M.CHANGED)
      end
      local s = opts.success
      if type(s) == "function" then
        s = s(result)
      end
      if s then
        notify(s)
      end
    end
    if opts.done then
      opts.done(result, err)
    end
  end)
  return t
end

--- Reload the screen an action ran from: the repository changed under it
--- (the screens below reload when shown again, `stack:changed`). Uses
--- `ctx.reload` when the screen gave one, else the top screen's `refresh`.
---@param ctx { stack?: gg.ui.Stack, alive?: fun(): boolean, reload?: fun() }
function M.reload(ctx)
  if ctx.alive and not ctx.alive() then
    return
  end
  if ctx.reload then
    return ctx.reload()
  end
  local top = ctx.stack and ctx.stack:top()
  if top and top.refresh then
    pcall(top.refresh, top, { [M.CHANGED] = true })
  end
end

--- Say what happened.
---@param msg string
function M.notice(msg)
  notify(msg)
end

--- Say why a key does nothing here.
---@param msg string
function M.refuse(msg)
  notify(msg, vim.log.levels.WARN)
end

--- Copy `s` to the unnamed register, and to the clipboard when Neovim has
--- a clipboard provider.
---@param s string
function M.yank(s)
  vim.fn.setreg('"', s)
  local ok, exe = pcall(vim.fn["provider#clipboard#Executable"])
  if vim.g.clipboard or (ok and exe ~= "") then
    pcall(vim.fn.setreg, "+", s)
  end
  notify("copied " .. s)
end

--- Close the screens and edit `root/path` in the window they started from,
--- on line `lnum` when given.
---@param stack gg.ui.Stack
---@param root string
---@param path string
---@param lnum? integer
function M.edit_file(stack, root, path, lnum)
  stack:close()
  vim.schedule(function()
    local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(root .. "/" .. path))
    if not ok then
      notify(tostring(err), vim.log.levels.ERROR)
      return
    end
    if lnum then
      pcall(vim.api.nvim_win_set_cursor, 0, { lnum, 0 })
    end
  end)
end

return M
