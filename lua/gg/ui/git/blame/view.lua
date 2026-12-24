--- The git blame column (`:GG blame`, `B` on a file in the status view),
--- like gitsigns: a split on the left of the file's window, scrolled and
--- moved with it (`scrollbind`, `cursorbind`). Each run of lines from the
--- same commit is bracketed in that commit's colour; the run under the
--- cursor is highlighted on both sides.
---
--- In the column: `<CR>` opens the commit in the diff viewer (at the file),
--- `y` copies its sha, `mm` opens the merge request that contains it
--- (`gx` in the browser), `l` the file's history, `R` blames again, `q`
--- closes it (so does `:GG blame` again). The blame follows the buffer:
--- again after a write, and on the unsaved text while it is edited.
local act = require("gg.ui.git.act")
local actions = require("gg.ui.runtime.actions")
local git = require("gg.git")
local hint = require("gg.ui.lib.hint")
local highlights = require("gg.ui.highlights")
local keys_of = require("gg.ui.runtime.keys")
local render = require("gg.ui.git.blame.render")
local scope = require("gg.ui.runtime.scope")

local M = {}

M.DEBOUNCE_MS = 300
-- the file window's options the column changes, given back on close
M.SYNCED = { "scrollbind", "cursorbind", "wrap", "foldenable" }

---@class gg.ui.git.BlameOpts
---@field root string
---@field path string relative to the root
---@field win? integer the file's window (default: the current one)
---@field cfg? table the UI options (default `gg.ui.config.get()`)

---@class gg.ui.git.BlameView
---@field root string
---@field path string
---@field file_win integer
---@field file_buf integer
---@field win integer the column's window
---@field buf integer the column's buffer
---@field data gg.ui.git.BlameData
---@field doc gg.ui.Doc|nil
local View = {}
View.__index = View
M.View = View

local function call(key, desc, method, hinted, arg, menu)
  return {
    key = key,
    menu = menu,
    desc = desc,
    hint = hinted,
    run = function(v)
      v[method](v, arg)
    end,
  }
end

---@type gg.ui.Action[]
M.ACTIONS = {
  call("open_item", "Diff of the commit", "open_commit", "Diff"),
  call("git_log", "The file's history", "log", "History"),
  call("git_yank", "Copy the sha", "yank", "Sha"),
  call("git_mr", "The commit's merge request", "merge_request", "Merge request", false, "GitLab"),
  call("git_browse", "The commit's merge request in the browser", "merge_request", "In the browser", true, "GitLab"),
  call("refresh", "Blame again", "load"),
  call("close", "Close the blame", "close", "Close"),
  keys_of.help_action(function(v)
    return v:key_context()
  end),
}

-- the open columns, by file window
local open_by_win = {}

local ns = vim.api.nvim_create_namespace("gg.ui.git.blame")
local ns_cur = vim.api.nvim_create_namespace("gg.ui.git.blame.current")

--- The column beside window `win`, if one is open.
---@param win? integer default: the current window
---@return gg.ui.git.BlameView|nil
function M.get(win)
  win = (win == nil or win == 0) and vim.api.nvim_get_current_win() or win
  local v = open_by_win[win]
  if v and v.win == win then
    return v
  end
  -- the column's own window
  for _, x in pairs(open_by_win) do
    if x.win == win then
      return x
    end
  end
  return v
end

--- Open the column beside the file's window; when it is already open,
--- close it (a toggle).
---@param opts gg.ui.git.BlameOpts
---@return gg.ui.git.BlameView|nil
function M.toggle(opts)
  local existing = M.get(opts.win)
  if existing then
    existing:close()
    return nil
  end
  return M.open(opts)
end

--- Open the column beside the file's window.
---@param opts gg.ui.git.BlameOpts
---@return gg.ui.git.BlameView
function M.open(opts)
  highlights.setup()
  local file_win = (opts.win == nil or opts.win == 0) and vim.api.nvim_get_current_win() or opts.win
  local self = setmetatable({
    root = opts.root,
    path = opts.path,
    cfg = opts.cfg or require("gg.ui.config").get(),
    file_win = file_win,
    file_buf = vim.api.nvim_win_get_buf(file_win),
    data = { root = opts.root, path = opts.path, status = "loading" },
    saved = {},
    scope = scope.new(),
  }, View)
  self.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[self.buf].bufhidden = "wipe"
  vim.bo[self.buf].filetype = "gg_ui_git_blame"
  vim.bo[self.buf].modifiable = false
  self.win = vim.api.nvim_open_win(self.buf, false, { split = "left", win = file_win, width = render.MIN_WIDTH })
  for name, value in pairs({
    number = false,
    relativenumber = false,
    signcolumn = "no",
    foldcolumn = "0",
    foldenable = false,
    wrap = false,
    list = false,
    spell = false,
    cursorline = false,
    winfixwidth = true,
    scrollbind = true,
    cursorbind = true,
  }) do
    vim.wo[self.win][name] = value
  end
  for _, name in ipairs(M.SYNCED) do
    self.saved[name] = vim.wo[file_win][name]
  end
  vim.wo[file_win].scrollbind = true
  vim.wo[file_win].cursorbind = true
  vim.wo[file_win].wrap = false
  vim.wo[file_win].foldenable = false
  open_by_win[file_win] = self
  self:_maps()
  self:_autocmds()
  self:_statusline()
  self:render()
  self:load()
  return self
end

--- Blame again: the buffer's text when it has unsaved changes, else the
--- file on disk.
function View:load()
  if self.closed then
    return
  end
  local contents
  if vim.api.nvim_buf_is_valid(self.file_buf) and vim.bo[self.file_buf].modified then
    contents = table.concat(vim.api.nvim_buf_get_lines(self.file_buf, 0, -1, false), "\n") .. "\n"
  end
  self.scope:run("blame", git.blame.file(self.root, self.path, { contents = contents }), function(b, err)
    local d = self.data
    if err then
      d.status, d.err = "error", err.message or tostring(err)
    else
      d.status, d.err, d.blame = "ready", nil, b
    end
    self:render()
  end)
end

--- Redraw the column (its width follows the widest author).
function View:render()
  if self.closed or not vim.api.nvim_win_is_valid(self.win) then
    return
  end
  local width = self.data.blame and render.width(self.data.blame) or render.MIN_WIDTH
  vim.api.nvim_win_set_width(self.win, width)
  local d = render.content(self.data, width)
  local buf = self.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, d.lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(d.marks) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, m.row, m.col, { end_col = m.end_col, hl_group = m.hl, priority = 100, strict = false })
  end
  self.doc = d
  -- line up with the file again
  local top = vim.fn.line("w0", self.file_win)
  pcall(vim.api.nvim_win_call, self.win, function()
    vim.fn.winrestview({ topline = top })
  end)
  pcall(vim.api.nvim_win_set_cursor, self.win, { math.min(vim.api.nvim_win_get_cursor(self.file_win)[1], #d.lines), 0 })
  self:_current()
end

--- The row of the column at line `lnum`, or nil.
---@param lnum? integer default: the column's cursor line
---@return table|nil
function View:row(lnum)
  if not self.doc then
    return nil
  end
  lnum = lnum or vim.api.nvim_win_get_cursor(self.win)[1]
  return self.doc.rows[lnum]
end

--- The commit of the line under the cursor (says why when there is none).
---@return gg.git.BlameCommit|nil
function View:commit()
  local r = self:row()
  local c = r and r.commit
  if not c then
    act.refuse("No commit here")
    return nil
  end
  if c.uncommitted then
    act.refuse("The line is not committed yet")
    return nil
  end
  return c
end

-- the run under the cursor, highlighted in the column and in the file
---@private
function View:_current()
  if self.closed then
    return
  end
  for _, b in ipairs({ self.buf, self.file_buf }) do
    if vim.api.nvim_buf_is_valid(b) then
      vim.api.nvim_buf_clear_namespace(b, ns_cur, 0, -1)
    end
  end
  local ok, cur = pcall(vim.api.nvim_win_get_cursor, self.file_win)
  local r = ok and self:row(cur[1]) or nil
  if not r or not r.run then
    return
  end
  for _, b in ipairs({ self.buf, self.file_buf }) do
    if vim.api.nvim_buf_is_valid(b) then
      local last = vim.api.nvim_buf_line_count(b) - 1
      for l = r.run.first - 1, math.min(r.run.last - 1, last) do
        pcall(vim.api.nvim_buf_set_extmark, b, ns_cur, l, 0, { line_hl_group = "GitlabBlameCurrent", priority = 5 })
      end
    end
  end
end

-- the keys, in the column's statusline
---@private
function View:_statusline()
  local hints = actions.hints(M.ACTIONS, self, self.cfg.keymaps)
  local parts = {}
  for _, c in ipairs(hint.chunks(hints, { sep = " " })) do
    table.insert(parts, "%#" .. c[2] .. "#" .. c[1]:gsub("%%", "%%%%"))
  end
  vim.wo[self.win].statusline = table.concat(parts) .. "%#StatusLine#"
end

-- a context to open the git screens in, on a new stack
---@private
function View:_start(open)
  local root = self.root
  local stack = require("gg.ui.git").stack(root, "commit")
  local ctx = { stack = stack, cfg = self.cfg, root = root }
  return stack:push(function(s)
    ctx.stack = s
    return open(ctx).screen
  end)
end

---@private
function View:key_context()
  return {
    keys = self.cfg.keymaps,
    title = "blame",
    sets = function()
      return { { list = M.ACTIONS, view = self } }
    end,
  }
end

---@private
function View:_maps()
  keys_of.bind(self:key_context(), self.buf, M.ACTIONS, self)
end

--- `<CR>`: the diff of the commit of this line, at the file.
function View:open_commit()
  local c = self:commit()
  if c then
    self:_start(function(ctx)
      return require("gg.ui.diff").open(ctx, require("gg.ui.git.source").spec(ctx, { root = self.root, kind = "commit", rev = c.sha, path = c.filename }))
    end)
  end
end

--- `l`: the file's history.
function View:log()
  require("gg.ui.git").open_log(self.root, { paths = { self.path } })
end

--- `y`: copy the sha of the line's commit.
function View:yank()
  local c = self:commit()
  if c then
    act.yank(c.sha)
  end
end

--- `gm` / `gx`: the merge request of the line's commit.
---@param browse boolean
function View:merge_request(browse)
  local c = self:commit()
  if c then
    local stack = require("gg.ui.git").stack(self.root, "commit")
    require("gg.ui.git.gitlab").commit_mr({ stack = stack, cfg = self.cfg, root = self.root }, c.sha, browse, function()
      return not self.closed
    end)
  end
end

---@private
function View:_autocmds()
  self.augroup = vim.api.nvim_create_augroup("gg.ui.git.blame." .. self.buf, { clear = true })
  local au = function(ev, o)
    o.group = self.augroup
    vim.api.nvim_create_autocmd(ev, o)
  end
  au("CursorMoved", {
    buffer = self.buf,
    callback = function()
      self:_current()
    end,
  })
  au("CursorMoved", {
    buffer = self.file_buf,
    callback = function()
      if vim.api.nvim_get_current_win() == self.file_win then
        self:_current()
      end
    end,
  })
  au("BufWritePost", {
    buffer = self.file_buf,
    callback = function()
      self:load()
    end,
  })
  au({ "TextChanged", "TextChangedI" }, {
    buffer = self.file_buf,
    callback = function()
      self.scope:after("edited", M.DEBOUNCE_MS, function()
        self:load()
      end)
    end,
  })
  -- the file's window shows another buffer, or either window closes
  au("BufWinLeave", {
    buffer = self.file_buf,
    callback = function()
      vim.schedule(function()
        if vim.api.nvim_win_is_valid(self.file_win) and vim.api.nvim_win_get_buf(self.file_win) ~= self.file_buf then
          self:close()
        end
      end)
    end,
  })
  au("WinClosed", {
    callback = function(ev)
      local w = tonumber(ev.match)
      if w == self.win or w == self.file_win then
        vim.schedule(function()
          self:close()
        end)
      end
    end,
  })
end

--- Close the column and give the file's window its options back.
function View:close()
  if self.closed then
    return
  end
  self.closed = true
  self.scope:close()
  pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
  if open_by_win[self.file_win] == self then
    open_by_win[self.file_win] = nil
  end
  if vim.api.nvim_buf_is_valid(self.file_buf) then
    vim.api.nvim_buf_clear_namespace(self.file_buf, ns_cur, 0, -1)
  end
  if vim.api.nvim_win_is_valid(self.file_win) then
    for name, value in pairs(self.saved) do
      pcall(function()
        vim.wo[self.file_win][name] = value
      end)
    end
  end
  if vim.api.nvim_win_is_valid(self.win) then
    pcall(vim.api.nvim_win_close, self.win, true)
  end
end

return M
