--- The git blame screen (`B` on a file in the status view, `:GG blame`):
--- who changed each line last. The header shows the commit of the line
--- under the cursor; `<CR>` opens it in the diff viewer, `y` copies its sha,
--- `gm` opens the merge request that contains it (`gx` in the browser), `l`
--- the file's history.
local act = require("gg.ui.git.act")
local git = require("gg.git")
local gitlab = require("gg.ui.git.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.detail.host")
local picker = require("gg.ui.components.picker")
local render = require("gg.ui.git.blame.render")
local source = require("gg.ui.git.source")

local M = {}

M.TAB = "main"

---@class gg.ui.git.BlameOpts
---@field path string relative to the root
---@field rev? string blame the file at this revision
---@field contents? string blame this text (an unsaved buffer)
---@field lnum? integer the line to start on

---@class gg.ui.git.BlameView
---@field ctx gg.ui.git.Ctx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field data gg.ui.git.BlameData
local View = {}
View.__index = View
M.View = View

local function fk(k)
  return picker.first_key(k)
end

--- Open the blame screen on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@param opts gg.ui.git.BlameOpts
---@return gg.ui.git.BlameView
function M.open(ctx, opts)
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    root = ctx.root,
    opts = opts,
    data = { root = ctx.root, path = opts.path, rev = opts.rev, status = "loading", now = os.time() },
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "git_blame",
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
  })
  self.screen = self.h.screen
  self.screen.teardown = function()
    if self.task then
      self.task:cancel()
    end
  end
  self:_maps()
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = self.h.augroup,
    buffer = self.h:buf(M.TAB),
    callback = function()
      self:_header()
    end,
  })
  self:render()
  self:load()
  return self
end

--- (Re)load the blame. The unsaved text is used once; a reload blames the
--- file on disk.
function View:load()
  local d = self.data
  if self.task then
    self.task:cancel()
  end
  local contents = self.opts.contents
  self.opts.contents = nil
  local t = git.blame.file(self.root, self.opts.path, { rev = self.opts.rev, contents = contents })
  self.task = t
  t:on_done(function(b, err)
    if self.h.closed or self.task ~= t then
      return
    end
    self.task = nil
    if err then
      d.status, d.err = "error", err.message or tostring(err)
      return self:render()
    end
    d.status, d.err, d.blame = "ready", nil, b
    self:render()
    if not self.placed then
      self.placed = true
      -- the empty first line of the content comes before line 1
      self.h:set_cursor((self.opts.lnum or 1) + 1)
      self:_header()
    end
  end)
end

---@private
function View:_header()
  local h = self.h
  if h.closed then
    return
  end
  local info = h:current()
  local body, title = render.header(self.data, h:header_width(), info and info.commit or nil)
  h:set_header(body, title)
end

--- Redraw.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  self.data.now = self.ctx.now and self.ctx.now() or os.time()
  local _, lnum = h:current()
  h:set_content(M.TAB, render.content(self.data, h:content_width()))
  if lnum then
    h:set_cursor(lnum)
  end
  self:_header()
  local k = h.keys
  h:set_hints(M.TAB, {
    { key = fk(k.open_item), desc = "Diff of the commit" },
    { key = fk(k.git_yank), desc = "Copy the sha" },
    { key = fk(k.git_mr), desc = "Merge request" },
    { key = fk(k.git_log), desc = "File history" },
  })
end

---@private
function View:_commit()
  local info = self.h:current()
  local c = info and info.commit
  if not c then
    act.refuse("Put the cursor on a line")
    return nil
  end
  if c.uncommitted then
    act.refuse("The line is not committed yet")
    return nil
  end
  return c
end

---@private
function View:_maps()
  local h, k = self.h, self.h.keys
  h:map_all(k.open_item, function()
    local c = self:_commit()
    if c then
      source.open({ stack = self.ctx.stack, cfg = self.ctx.cfg }, { root = self.root, kind = "commit", rev = c.sha, path = c.filename })
    end
  end, "Diff of the commit")
  h:map_all(k.git_log, function()
    require("gg.ui.git").log({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }, { paths = { self.data.path } })
  end, "The file's history")
  h:map_all(k.git_yank, function()
    local c = self:_commit()
    if c then
      act.yank(c.sha)
    end
  end, "Copy the sha")
  for key, browse in pairs({ git_mr = false, git_browse = true }) do
    h:map_all(k[key], function()
      local c = self:_commit()
      if c then
        gitlab.commit_mr({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }, c.sha, browse, function()
          return not h.closed
        end)
      end
    end, browse and "The commit's merge request in the browser" or "The commit's merge request")
  end
end

return M
