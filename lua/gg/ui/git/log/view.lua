--- The git log screen (`l` in the status view, `:GG log [rev]`): 100
--- commits at a time, `P` loads more; `<CR>` opens a commit in the diff
--- viewer, `y` copies its sha, `gm` opens the merge request that contains
--- it (`gx` in the browser). With `git.log_pipelines` each commit shows its
--- latest GitLab pipeline (see `docs/git_log_design_spec.md`).
local act = require("gg.ui.git.act")
local git = require("gg.git")
local gitlab = require("gg.ui.git.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.detail.host")
local picker = require("gg.ui.components.picker")
local render = require("gg.ui.git.log.render")
local source = require("gg.ui.git.source")

local M = {}

M.TAB = "main"
M.PER_PAGE = 100

---@class gg.ui.git.LogOpts
---@field rev? string default HEAD
---@field paths? string[]

---@class gg.ui.git.LogView
---@field ctx gg.ui.git.Ctx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field data gg.ui.git.LogData
local View = {}
View.__index = View
M.View = View

local function fk(k)
  return picker.first_key(k)
end

--- Open the log screen on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@param opts? gg.ui.git.LogOpts
---@return gg.ui.git.LogView
function M.open(ctx, opts)
  opts = opts or {}
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    root = ctx.root,
    tasks = {},
    data = {
      root = ctx.root,
      rev = opts.rev,
      paths = opts.paths,
      commits = {},
      status = "loading",
      more = false,
      loading_more = false,
      now = os.time(),
    },
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "git_log",
    on_render = function()
      self:render()
    end,
    on_refresh = function()
      self:load()
    end,
  })
  self.screen = self.h.screen
  self.screen.teardown = function()
    for _, t in pairs(self.tasks) do
      t:cancel()
    end
    self.tasks = {}
  end
  self:_maps()
  self:render()
  self:load()
  return self
end

---@private
function View:_run(name, t, done)
  if self.tasks[name] then
    self.tasks[name]:cancel()
  end
  self.tasks[name] = t
  t:on_done(function(v, err)
    if self.h.closed or self.tasks[name] ~= t then
      return
    end
    self.tasks[name] = nil
    done(v, err)
  end)
end

---@private
function View:_page(skip, done)
  local d = self.data
  self:_run("page", git.log.list(self.root, { rev = d.rev, paths = d.paths, skip = skip, per_page = M.PER_PAGE }), done)
end

--- (Re)load the first page and the branch line.
function View:load()
  local d = self.data
  d.status = "loading"
  self.next = nil
  self:_run("branch", git.status.get(self.root, { untracked = "no" }), function(s)
    if s then
      d.branch = s.branch
      self:render()
    end
  end)
  self:_page(0, function(page, err)
    d.loading_more = false
    if err then
      d.status, d.err = "error", err.message or tostring(err)
      return self:render()
    end
    d.status, d.err = "ready", nil
    d.commits = page.items
    self.next = page.next
    d.more = page.next ~= nil
    self:render()
  end)
  self:_pipelines()
  self:render()
end

-- each commit's latest pipeline (`git.log_pipelines`): those of the
-- current branch for a log of HEAD, else the project's latest
---@private
function View:_pipelines()
  local opts = self.ctx.cfg.git or {}
  if not opts.log_pipelines then
    return
  end
  local d, root = self.data, self.root
  self:_run(
    "pipelines",
    git.task.run(function()
      local target = gitlab.target(root):await()
      if not target then
        return false
      end
      local ref
      if not d.rev then
        local head = git.repo.head(root):await()
        ref = head and head.branch or nil
      end
      return gitlab.pipelines_by_sha(target, ref):await()
    end),
    function(map)
      d.pipelines = map or nil
      self:render()
    end
  )
end

--- `P`: the next page, below the rows already shown.
function View:more()
  local d = self.data
  if not self.next or d.loading_more then
    return
  end
  d.loading_more = true
  self:render()
  self:_page(self.next, function(page, err)
    d.loading_more = false
    if err then
      act.refuse(act.failure("Log", err))
      return self:render()
    end
    vim.list_extend(d.commits, page.items)
    self.next = page.next
    d.more = page.next ~= nil
    self:render()
  end)
end

--- Redraw.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  local k = h.keys
  self.data.now = self.ctx.now and self.ctx.now() or os.time()
  self.data.more_key = fk(k.next_page)
  local body, title = render.header(self.data, h:header_width())
  h:set_header(body, title)
  local _, lnum = h:current()
  h:set_content(M.TAB, render.content(self.data, h:content_width()))
  if lnum then
    h:set_cursor(lnum)
  end
  h:set_hints(M.TAB, {
    { key = fk(k.open_item), desc = "Diff" },
    { key = fk(k.git_yank), desc = "Copy the sha" },
    { key = fk(k.next_page), desc = "More" },
    { key = fk(k.git_branches), desc = "Branches" },
    { key = fk(k.git_mr), desc = "Merge request" },
  })
end

--- The commit under the cursor, or nil.
---@return gg.git.Commit|nil
function View:commit()
  local info = self.h:current()
  return info and info.commit or nil
end

---@private
function View:_maps()
  local h, k = self.h, self.h.keys
  h:map_all(k.open_item, function()
    local info = h:current()
    if info and info.kind == "more" then
      return self:more()
    end
    local c = self:commit()
    if c then
      source.open({ stack = self.ctx.stack, cfg = self.ctx.cfg }, { root = self.root, kind = "commit", rev = c.sha, commit = c })
    end
  end, "Diff of the commit")
  h:map_all(k.git_yank, function()
    local c = self:commit()
    if c then
      act.yank(c.sha)
    end
  end, "Copy the sha")
  h:map_all(k.next_page, function()
    self:more()
  end, "More commits")
  for key, browse in pairs({ git_mr = false, git_browse = true }) do
    h:map_all(k[key], function()
      local c = self:commit()
      if c then
        gitlab.commit_mr({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }, c.sha, browse, function()
          return not h.closed
        end)
      end
    end, browse and "The commit's merge request in the browser" or "The commit's merge request")
  end
  h:map_all(k.git_branches, function()
    require("gg.ui.git").branches({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now })
  end, "Branches")
end

return M
