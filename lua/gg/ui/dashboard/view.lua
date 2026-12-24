--- The dashboard's screen: a filter above the wall of projects.
---
--- What it shows comes in this order, each drawn as it arrives:
---   1. the repositories below the folders (`gg.ui.dashboard.scan`);
---   2. per repository, from git: its GitLab project, branch, changes and
---      commits (`CONCURRENCY` repositories at a time);
---   3. per GitLab host of those projects: the pending to-dos and the user's
---      open merge requests with their pipelines; and the latest pipeline of
---      each project's branch.
---
--- The to-dos are what waits for the user: GitLab takes one away once they
--- have acted on it (a review, a comment, a label, …). Git is read again whenever the dashboard is on
--- top again and when Neovim gets the focus; GitLab then only after `TTL`
--- seconds, after a change made in a screen above, and on `R`.
---
--- A project opens on the same stack (its tables, its git status), so `q`
--- comes back here.
local actions = require("gg.ui.runtime.actions")
local cursor = require("gg.ui.components.cursor")
local edit = require("gg.ui.runtime.edit")
local float = require("gg.ui.components.float")
local float_group = require("gg.ui.components.float_group")
local format = require("gg.ui.git.format")
local git = require("gg.git")
local gg = require("gg.gitlab")
local gitlab = require("gg.ui.git.gitlab")
local hint = require("gg.ui.lib.hint")
local keymap = require("gg.ui.lib.keymap")
local keys_of = require("gg.ui.runtime.keys")
local layout = require("gg.ui.components.layout")
local model = require("gg.ui.dashboard.model")
local prompt = require("gg.ui.components.prompt")
local queue = require("gg.ui.components.queue")
local render = require("gg.ui.dashboard.render")
local scan = require("gg.ui.dashboard.scan")
local scopes = require("gg.ui.runtime.scope")

local M = {}

--- Repositories read, and projects asked for, at a time.
M.CONCURRENCY = 4
--- Seconds before GitLab is asked again when the dashboard is shown again.
M.TTL = 60
--- The most to-dos and merge requests read per host.
M.LIMIT = 200
--- The newest commits looked at for the last commit and the activity.
M.COMMITS = 300

local WALL_WIN_OPTS = {
  cursorline = false,
  wrap = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  spell = false,
  list = false,
  scrolloff = 0,
}

---@class gg.ui.dashboard.Host the inbox of one GitLab host
---@field todos gg.Todo[]|nil
---@field mrs gg.MergeRequest[]
---@field pipelines table<string, gg.Pipeline> by `model.mr_key`
---@field err string|nil
---@field truncated boolean
---@field at integer when it was asked last

---@class gg.ui.DashboardView
---@field stack gg.ui.Stack
---@field cfg gg.ui.Config
---@field keys gg.ui.Keymaps
---@field dirs string[]
---@field otherwise string[] where to look when `dirs` has nothing
---@field table string|nil the table a project opens on
---@field scope gg.ui.Scope
---@field screen gg.ui.Screen
---@field group gg.ui.FloatGroup
---@field status "loading"|"ready"
---@field projects gg.ui.dashboard.Project[]
---@field hosts table<string, gg.ui.dashboard.Host>
---@field query string
---@field selected string|nil the selected tile's id
---@field item integer|nil the selected item, while the keys are in the tile
---@field wall gg.ui.dashboard.Wall|nil what is shown
---@field spots gg.ui.dashboard.Spot[]
---@field closed boolean
local View = {}
View.__index = View
M.View = View

-- Actions -----------------------------------------------------------------------

local DIRS = { "left", "down", "up", "right" }

local function shared(key, desc, run, when)
  return { key = key, desc = desc, section = "Screen", run = run, when = when }
end

---@type gg.ui.Action[]
M.ACTIONS = {
  {
    key = { "tile_left", "tile_down", "tile_up", "tile_right" },
    desc = "Move",
    run = function(v, i)
      v:move(DIRS[i])
    end,
  },
  {
    key = "open_item",
    desc = "Open the project, or the item",
    hint = "Open",
    when = function(v)
      return v:tile() ~= nil
    end,
    run = function(v)
      v:inspect()
    end,
  },
  {
    key = "todo_done",
    desc = "Mark the item's to-dos as done",
    hint = "Done",
    when = function(v)
      local it = v:current_item()
      return it ~= nil and #it.todos > 0
    end,
    run = function(v)
      v:done()
    end,
  },
  {
    key = "tile_git",
    desc = "Git status of the project",
    hint = "Git status",
    when = function(v)
      return v:project() ~= nil
    end,
    run = function(v)
      v:git_status()
    end,
  },
  {
    key = "tile_items",
    desc = "Into the tile's items, and back",
    hint = function(v)
      return v.item and "Back" or "Items"
    end,
    when = function(v)
      return v.item ~= nil or (v:tile() ~= nil and #v:tile().items > 0)
    end,
    run = function(v)
      v:toggle_items()
    end,
  },
  {
    key = "tile_leave",
    desc = "Out of the tile's items",
    when = function(v)
      return v.item ~= nil
    end,
    run = function(v)
      v:toggle_items()
    end,
  },
  {
    key = "first",
    lhs = "gg",
    desc = "First project",
    run = function(v)
      v:select(1)
    end,
  },
  {
    key = "last",
    lhs = "G",
    desc = "Last tile",
    run = function(v)
      v:select(#v.wall.tiles)
    end,
  },
  shared("focus_filter", "Filter", function(v)
    v:focus_filter()
  end),
  shared("refresh", "Reload", function(v)
    v:load({ all = true })
  end),
  shared("close", "Close", function(v)
    v.stack:back()
  end),
  shared("close_all", "Close gg", function(v)
    v.stack:quit()
  end),
  shared("jump_back", "Back to what the window showed before", function(v)
    v.stack:jump_back()
  end),
  keys_of.help_action(function(v)
    return v:key_context()
  end),
}

-- Windows -----------------------------------------------------------------------

---@class gg.ui.dashboard.Ctx
---@field stack gg.ui.Stack
---@field cfg gg.ui.Config
---@field dirs string[]
---@field otherwise? string[]
---@field view? string
---@field now? fun(): integer epoch seconds (tests)

--- Open the dashboard on `ctx.stack`.
---@param ctx gg.ui.dashboard.Ctx
---@return gg.ui.DashboardView
function M.open(ctx)
  local self = setmetatable({
    stack = ctx.stack,
    cfg = ctx.cfg,
    keys = ctx.cfg.keymaps,
    dirs = ctx.dirs,
    otherwise = ctx.otherwise or {},
    table = ctx.view,
    now = ctx.now or os.time,
    status = "loading",
    projects = {},
    hosts = {},
    missing = {},
    query = "",
    spots = {},
    cursor = cursor.new(),
    ns = vim.api.nvim_create_namespace("gg.ui.dashboard"),
    queue = queue.new({ concurrency = M.CONCURRENCY }),
    closed = false,
  }, View)
  self.scope = scopes.new(function()
    self:_draw()
  end)
  self.scope:defer(function()
    self.queue:cancel_all()
  end)
  self:_windows()
  self:_keymaps()
  self:_watch()
  self.scope:redraw()
  self:load()
  return self
end

---@private
function View:_windows()
  self.group = float_group.new({
    frame = self.stack:open_frame(),
    layout = function()
      local area = self.stack:area()
      local rects = layout.stack({ { height = 1 }, { fill = true } }, { gap = 0, area = area })
      -- the tiles have borders of their own: the wall takes the whole room
      local wall = rects[2]
      wall.width, wall.height = wall.width + 2, wall.height + 2
      return layout.offset({ filter = rects[1], wall = wall }, area.row, area.col)
    end,
  })
  self.filter_float = self.group:add({ name = "filter", title = " Filter ", footer = " ", filetype = "gg_ui_filter", win_opts = { wrap = false } })
  self.wall_float = self.group:add({ name = "wall", enter = true, border = "none", filetype = "gg_ui_dashboard", win_opts = WALL_WIN_OPTS })
  float.name(self.wall_float.buf, "gg dashboard")
  vim.bo[self.wall_float.buf].modifiable = false
  local key = keymap.first(self.keys.focus_filter)
  if key then
    float.set_text(self.filter_float.win, { title = hint.chunks({ { key = key, desc = "Filter" } }, { desc_hl = "GitlabPickerTitle" }) })
  end
  self.prompt = prompt.new({
    buf = self.filter_float.buf,
    placeholder = "Filter projects by name",
    debounce_ms = self.cfg.filter_debounce_ms,
    on_change = function(s)
      self:set_query(s)
    end,
  })
  self.group:on_resize(function()
    self.scope:redraw()
  end)
  self.group:on_close(function()
    self:_teardown()
  end)
  self.screen = {
    group = self.group,
    scope = self.scope,
    suspend = function()
      self.cursor:hide(false)
    end,
    resume = function()
      self:_sync_cursor()
    end,
  }
  self:_filter_footer(false)
  self.group:focus("wall")
  self:_sync_cursor()
end

-- the tiles show what is selected, so the cursor is hidden there
---@private
function View:_sync_cursor()
  self.cursor:hide(not self.closed and vim.api.nvim_get_current_win() == self.wall_float.win)
end

---@private
function View:_keymaps()
  keys_of.bind(self:key_context(), self.wall_float.buf, M.ACTIONS, self)
  local function map(k, fn, desc)
    for _, lhs in ipairs(keymap.list(k)) do
      vim.keymap.set({ "i", "n" }, lhs, fn, { buffer = self.filter_float.buf, nowait = true, silent = true, desc = desc })
    end
  end
  map(self.keys.filter_submit, function()
    self:focus_wall()
  end, "To the projects")
  map(self.keys.filter_clear, function()
    self.prompt:set_text("")
    self:focus_wall()
  end, "Clear the filter")
end

---@private
function View:_watch()
  self.augroup = vim.api.nvim_create_augroup(("gg.ui.dashboard.%d"):format(self.wall_float.buf), { clear = true })
  local function au(event, opts)
    opts.group = self.augroup
    vim.api.nvim_create_autocmd(event, opts)
  end
  au({ "WinEnter", "WinLeave" }, {
    buffer = self.wall_float.buf,
    callback = function(ev)
      self.cursor:hide(ev.event == "WinEnter" and vim.api.nvim_get_current_win() == self.wall_float.win)
    end,
  })
  au({ "WinEnter", "WinLeave" }, {
    buffer = self.filter_float.buf,
    callback = function(ev)
      self:_filter_footer(ev.event == "WinEnter")
    end,
  })
  -- the cursor went somewhere by itself (a click, a search, <C-d>): what is
  -- there is selected
  au("CursorMoved", {
    buffer = self.wall_float.buf,
    callback = function()
      if vim.api.nvim_get_current_win() == self.wall_float.win then
        self:_follow()
      end
    end,
  })
  au("ColorScheme", {
    callback = function()
      self.scope:invalidate()
    end,
  })
  au("FocusGained", {
    callback = function()
      self.scope:when_shown("again", function()
        self:_again()
      end)
    end,
  })
  self.scope:on_resume(function()
    self:_again()
  end)
  self.stack.store:subscribe(self.scope, {
    kinds = { "issue", "merge_request", "pipeline" },
    on_change = function()
      self:_ask_gitlab()
    end,
  })
end

-- the filter's border: its keys while it has the focus, else the help (the
-- tiles have room for their own keys only)
---@private
function View:_filter_footer(focused)
  local out = {}
  for _, h in ipairs(focused and { { "filter_submit", "To the projects" }, { "filter_clear", "Clear" } } or { { "refresh", "Reload" }, { "help", "Help" } }) do
    local key = keymap.first(self.keys[h[1]])
    if key then
      table.insert(out, { key = key, desc = h[2] })
    end
  end
  float.set_text(self.filter_float.win, { footer = #out > 0 and hint.chunks(out) or " " })
end

--- What the menus and the help need.
---@return gg.ui.KeyContext
function View:key_context()
  return {
    keys = self.keys,
    title = "Dashboard",
    area = function()
      return self.stack:area()
    end,
    sets = function()
      return { { list = M.ACTIONS, view = self } }
    end,
  }
end

---@private
function View:_teardown()
  if self.closed then
    return
  end
  self.closed = true
  self.cursor:hide(false)
  self.scope:close()
  pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
  self.prompt:destroy()
end

--- Close the dashboard, and what is on top of it.
function View:close()
  self.stack:close()
end

-- Loading -----------------------------------------------------------------------

--- Look for the repositories again, then read them; with `all` GitLab is
--- asked again too, however recent its answers are.
---@param opts? { all?: boolean }
function View:load(opts)
  local all = opts and opts.all
  if all then
    for _, h in pairs(self.hosts) do
      h.at = 0
    end
  end
  local task = gg.task.run(function()
    local found, err = scan.find(self.dirs):await()
    if err then
      return nil, err
    end
    if #found.repos == 0 and #self.otherwise > 0 then
      local other = scan.find(self.otherwise):await()
      if other and #other.repos > 0 then
        return { repos = other.repos, truncated = other.truncated, dirs = self.otherwise }
      end
    end
    return { repos = found.repos, truncated = found.truncated, dirs = self.dirs }
  end)
  self.scope:run("scan", task, function(found, err)
    if err then
      self.failure = err.message
      return self.scope:invalidate()
    end
    self.status, self.failure, self.shown_dirs = "ready", nil, found.dirs
    self.truncated = found.truncated
    local known = {}
    for _, p in ipairs(self.projects) do
      known[p.root] = p
    end
    self.projects = vim.tbl_map(function(root)
      return known[root] or { root = root, folder = self:_folder(root, found.dirs) }
    end, found.repos)
    self.scope:invalidate()
    self:_read_repos(all)
  end)
end

-- the path of repository `root` below the folder it was found in
---@private
function View:_folder(root, dirs)
  for _, dir in ipairs(dirs) do
    if vim.startswith(root, dir .. "/") then
      return root:sub(#dir + 2)
    end
  end
  return vim.fs.basename(root)
end

-- shown again: the repositories may have changed, GitLab's answers may be old
---@private
function View:_again()
  if self.status == "ready" then
    self:_read_repos(false)
  end
end

-- what git knows of the repository at `root`
local function read_repo(root, now)
  return gg.task.run(function()
    local target = gitlab.target(root):await()
    local res, err = git.task.all({ git.status.get(root), git.log.list(root, { per_page = M.COMMITS }) }):await()
    if err then
      return nil, err
    end
    local b, commits = res[1].branch, res[2].items
    return {
      target = target and { host = target.host, project = target.project } or false,
      git = {
        branch = b.head,
        sha = b.oid and b.oid:sub(1, 7) or nil,
        changed = #res[1].entries,
        ahead = b.ahead or 0,
        behind = b.behind or 0,
        last = commits[1] and commits[1].committed_at or nil,
        activity = model.activity(
          vim.tbl_map(function(c)
            return c.committed_at
          end, commits),
          now
        ),
      },
    }
  end)
end

---@private
function View:_read_repos(all)
  for _, p in ipairs(self.projects) do
    self.queue:push("git:" .. p.root, function()
      return read_repo(p.root, self.now())
    end, function(res, err)
      if err then
        p.git_err = err.message or tostring(err)
        if p.target == nil then
          p.target = false
        end
      else
        local moved = not p.git or p.git.branch ~= res.git.branch or not vim.deep_equal(p.target, res.target)
        p.git, p.target, p.git_err = res.git, res.target, nil
        if moved then
          p.pipeline, p.pipeline_at = nil, nil
        end
      end
      if p.target then
        self:_ask_host(p.target.host)
        self:_ask_pipeline(p, all)
      end
      self.scope:invalidate()
    end)
  end
end

local function stale(self, at)
  return not at or self.now() - at >= M.TTL
end

-- the latest pipeline of the project's branch
---@private
function View:_ask_pipeline(p, force)
  if not (force or stale(self, p.pipeline_at)) then
    return
  end
  local branch = p.git and p.git.branch
  p.pipeline_at = self.now()
  if not branch then
    p.pipeline = false
    return
  end
  self.queue:push("pipeline:" .. p.root, function()
    return gg.pipelines.list({ host = p.target.host, project = p.target.project, ref = branch }, { per_page = 1 })
  end, function(page)
    -- (what cannot be read shows like a project without pipelines: the
    -- inbox says when GitLab itself does not answer)
    p.pipeline = page and page.items[1] or false
    self.scope:invalidate()
  end)
end

-- every host again, and the pipelines: something changed in a screen above
---@private
function View:_ask_gitlab()
  for host in pairs(self.hosts) do
    self:_ask_host(host, true)
  end
  for _, p in ipairs(self.projects) do
    if p.target then
      self:_ask_pipeline(p, true)
    end
  end
end

-- the pipelines of the user's merge requests, by `model.mr_key`
local function mr_pipelines(host, mrs)
  local by, tasks, projects = {}, {}, {}
  for _, mr in ipairs(mrs) do
    if mr.project then
      by[mr.project] = by[mr.project] or {}
      table.insert(by[mr.project], mr.iid)
    end
  end
  for project, iids in pairs(by) do
    table.insert(projects, project)
    -- one project that cannot be read does not take the others along
    table.insert(
      tasks,
      gg.task.run(function()
        return gg.merge_requests.summaries({ host = host, project = project, iids = iids }):await() or {}
      end)
    )
  end
  return gg.task.run(function()
    local out = {}
    for i, sums in ipairs(#tasks > 0 and gg.task.all(tasks):await() or {}) do
      for _, s in ipairs(sums) do
        out[model.mr_key(projects[i], s.iid)] = s.head_pipeline
      end
    end
    return out
  end)
end

-- the inbox of `host`, unless it was asked a moment ago
---@private
function View:_ask_host(host, force)
  local h = self.hosts[host]
  if not h then
    h = { mrs = {}, pipelines = {}, truncated = false, at = 0 }
    self.hosts[host] = h
  end
  if not (force or stale(self, h.at)) then
    return
  end
  h.at = self.now()
  local both = gg.task.all({
    gg.todos.list_all({ host = host }, { limit = M.LIMIT }),
    gg.merge_requests.list_all({ host = host, scope = "created_by_me", state = "opened" }, { limit = M.LIMIT }),
  })
  self.scope:run("inbox:" .. host, both, function(res, err)
    if err then
      h.err = err.message or tostring(err)
      return self.scope:invalidate()
    end
    h.err, h.todos, h.mrs = nil, res[1].items, res[2].items
    h.truncated = res[1].truncated or res[2].truncated
    self.scope:invalidate()
    self.scope:run("pipelines:" .. host, mr_pipelines(host, h.mrs), function(by)
      h.pipelines = by or h.pipelines
      self.scope:invalidate()
    end)
  end)
end

-- Drawing -----------------------------------------------------------------------

---@private
function View:_items()
  local out = {}
  for host, h in pairs(self.hosts) do
    vim.list_extend(out, model.inbox(host, h.todos or {}, h.mrs, h.pipelines))
  end
  model.sort_items(out)
  return out
end

-- what is said above the tiles
---@private
function View:_notices()
  local out = {}
  if self.failure then
    table.insert(out, { self.failure, "GitlabDetailError" })
  end
  local retry = keymap.first(self.keys.refresh)
  for host, h in vim.spairs(self.hosts) do
    if h.err then
      table.insert(out, { ("%s: %s%s"):format(host, h.err, retry and " · [" .. retry .. "] Reload" or ""), "GitlabDetailError" })
    elseif h.truncated then
      table.insert(out, { ("%s: only the newest %d to-dos and merge requests are shown"):format(host, M.LIMIT), "GitlabDetailMuted" })
    end
  end
  if self.truncated then
    table.insert(out, { ("Only the first %d folders were searched"):format(scan.MAX_DIRS), "GitlabDetailMuted" })
  end
  return out
end

---@private
function View:_draw()
  if self.closed or not vim.api.nvim_win_is_valid(self.wall_float.win) then
    return
  end
  local width = vim.api.nvim_win_get_width(self.wall_float.win)
  local wall = model.wall(self.projects, self:_items(), self.query)
  local columns = model.columns(width)
  model.place(wall.tiles, columns)
  local before = self.wall and self:index() or 1
  local was = self:current_item()
  self.wall = wall
  -- nothing chosen yet: stay on the first tile while the order settles
  if not self.touched then
    self.selected = nil
  end
  if not self:tile() then
    local t = wall.tiles[math.min(before, #wall.tiles)]
    self.selected, self.item = t and t.id or nil, nil
  end
  if self.item then
    self:_keep_item(was)
  end
  local inbox = true
  for _, h in pairs(self.hosts) do
    inbox = inbox and (h.todos ~= nil or h.err ~= nil)
  end
  local dirs = {}
  for _, d in ipairs(self.shown_dirs or self.dirs) do
    table.insert(dirs, format.home(d))
  end
  local d, spots = render.render({
    width = width,
    wall = wall,
    columns = columns,
    status = self.failure and "ready" or self.status,
    selected = self.selected,
    item = self.item,
    now = self.now(),
    query = self.query,
    dirs = table.concat(dirs, ", "),
    help = {
      "Open Neovim in the folder your projects are cloned to,",
      'or set require("gg.ui").setup({ projects = { "~/work/gitlab" } }).',
      "A single project: :Gitlab group/project",
    },
    notices = self:_notices(),
    inbox = inbox,
    hints = actions.hints(M.ACTIONS, self, self.keys),
  })
  self.spots = spots
  self._placing = true
  float.write(self.wall_float.buf, d, self.ns)
  self:_place()
  self._placing = false
  self.prompt:set_counter(self.query ~= "" and ("%d of %d projects"):format(wall.shown, wall.total) or nil)
  -- `:GG log` and the like typed here are about the selected project
  if self.stack.frame then
    local p = self:project()
    self.stack.frame.root = p and p.root or nil
  end
end

-- the cursor on the selected tile (or item), and the whole tile in view
---@private
function View:_place()
  local i = self:index()
  local spot = i and self.spots[i]
  if not spot then
    return
  end
  local at = self.item and spot.items[self.item] or { lnum = spot.top, col = spot.col }
  local win = self.wall_float.win
  vim.api.nvim_win_call(win, function()
    local height = vim.api.nvim_win_get_height(win)
    local top = vim.fn.winsaveview().topline
    if i <= 1 or spot.top == self.spots[1].top then
      top = 1 -- with the notices above the first row
    elseif spot.top < top then
      top = spot.top
    end
    if spot.bottom > top + height - 1 then
      top = math.min(spot.bottom - height + 1, spot.top)
    end
    vim.fn.winrestview({ topline = top, lnum = at.lnum, col = at.col, curswant = at.col, leftcol = 0 })
  end)
end

-- Selection ---------------------------------------------------------------------

--- The number of the selected tile, or nil.
---@return integer|nil
function View:index()
  for i, t in ipairs(self.wall and self.wall.tiles or {}) do
    if t.id == self.selected then
      return i
    end
  end
end

--- The selected tile.
---@return gg.ui.dashboard.Tile|nil
function View:tile()
  local i = self:index()
  return i and self.wall.tiles[i] or nil
end

--- The selected project; nil on the tile of the other projects.
---@return gg.ui.dashboard.Project|nil
function View:project()
  local t = self:tile()
  return t and t.project or nil
end

--- The selected item, while the keys are in the tile.
---@return gg.ui.dashboard.Item|nil
function View:current_item()
  local t = self.item and self:tile()
  return t and t.items[self.item] or nil
end

-- the items changed: stay on the same one, else on the one in its place
---@private
function View:_keep_item(was)
  local items = self:tile().items
  for i, it in ipairs(items) do
    if was and it.key == was.key then
      self.item = i
      return
    end
  end
  self.item = #items > 0 and math.min(self.item, #items) or nil
end

--- Select tile `i`, or its item `item`.
---@param i integer
---@param item? integer
function View:select(i, item)
  local t = self.wall and self.wall.tiles[i]
  if not t then
    return
  end
  self.touched = true
  self.selected, self.item = t.id, item
  self.scope:redraw()
end

--- Move to the next tile in a direction (`v:count` times); in a tile's items,
--- up and down go through them.
---@param dir "left"|"right"|"up"|"down"
function View:move(dir)
  local i = self:index()
  if not i then
    return
  end
  local vertical = dir == "up" or dir == "down"
  if self.item and vertical then
    local want = self.item + (dir == "down" and 1 or -1) * vim.v.count1
    return self:select(i, math.max(1, math.min(#self:tile().items, want)))
  end
  for _ = 1, vim.v.count1 do
    i = model.move(self.wall.tiles, i, dir)
  end
  -- from items to the items of the tile beside it
  self:select(i, self.item and #self.wall.tiles[i].items > 0 and 1 or nil)
end

--- `<Tab>`: into the selected tile's items, and back.
function View:toggle_items()
  self:select(self:index(), not self.item and 1 or nil)
end

-- the user put the cursor somewhere: select what is there
---@private
function View:_follow()
  if self._placing or self.closed then
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local cell = vim.fn.virtcol(".") - 1
  local near, distance
  for i, s in ipairs(self.spots) do
    -- a line has the tiles of one row; between two columns, the nearer
    if lnum >= s.top and lnum <= s.bottom then
      local d = cell < s.from and s.from - cell or cell >= s.to and cell - s.to + 1 or 0
      if not distance or d < distance then
        near, distance = i, d
      end
    end
  end
  if not near then
    return
  end
  local item
  for i, at in pairs(self.spots[near].items) do
    if self.item and at.lnum == lnum then
      item = i
    end
  end
  if self.wall.tiles[near].id ~= self.selected or item ~= self.item then
    self:select(near, item)
  else
    self._placing = true
    self:_place()
    self._placing = false
  end
end

-- Filter ------------------------------------------------------------------------

--- Set the filter: only the projects whose name matches are shown.
---@param s string
function View:set_query(s)
  if self.closed or s == self.query then
    return
  end
  self.query, self.item = s, nil
  self.scope:redraw()
end

--- Focus the filter in insert mode, at the end of the text.
function View:focus_filter()
  self.group:focus("filter")
  vim.cmd("startinsert!")
end

--- Back to the projects (the filter stays).
function View:focus_wall()
  vim.cmd("stopinsert")
  self.group:focus("wall")
end

-- What the user does ------------------------------------------------------------

--- `i`: open the selected project's tables, or the selected item. A project
--- that is not on GitLab opens its git status.
function View:inspect()
  local t = self:tile()
  if not t then
    return
  end
  if self.item then
    return self:open_item(self:current_item(), t.project)
  end
  if t.kind == "others" then
    return self:toggle_items()
  end
  local p = t.project
  if p.target == nil then
    return edit.refuse("Still reading " .. p.folder)
  elseif p.target == false then
    return self:git_status()
  end
  local modules = require("gg.ui.runtime.picker").MODULES
  require(modules[self.table or "issues"] or modules.issues).open({
    config = self.cfg,
    stack = self.stack,
    host = p.target.host,
    project = p.target.project,
    root = p.root,
  })
end

--- Open an item in its detail view; what gg has none for (a commit, an
--- epic) in the browser.
---@param it gg.ui.dashboard.Item
---@param p gg.ui.dashboard.Project|nil the project's clone
function View:open_item(it, p)
  local open = ({ merge_request = "merge_request", issue = "issue", work_item = "issue" })[it.kind]
  if open and it.iid and it.project then
    local ctx = { stack = self.stack, cfg = self.cfg, host = it.host, project = it.project, root = p and p.root or false }
    return require("gg.ui.detail")[open](ctx, { iid = it.iid, project = it.project, title = it.title })
  end
  if not it.url then
    return edit.refuse("It has no web URL")
  end
  vim.ui.open(it.url)
end

--- `s`: the git status of the selected project.
function View:git_status()
  local p = self:project()
  if p then
    require("gg.ui.git").push_status({ stack = self.stack, cfg = self.cfg, root = p.root })
  end
end

--- `x`: mark every to-do of the selected item as done. It goes at once, and
--- comes back when GitLab refuses.
function View:done()
  local it = self:current_item()
  if not it or #it.todos == 0 then
    return
  end
  local h, gone, kept = self.hosts[it.host], {}, {}
  for _, id in ipairs(it.todos) do
    gone[id] = true
  end
  local before = h.todos
  for _, t in ipairs(before) do
    if not gone[t.id] then
      table.insert(kept, t)
    end
  end
  h.todos = kept
  self.scope:redraw()
  edit.run({
    what = "to-do",
    busy = "Marking as done…",
    success = "Marked as done",
    alive = function()
      return not self.closed
    end,
    task = function()
      return gg.task.all(vim.tbl_map(function(id)
        return gg.todos.mark_done({ host = it.host, id = id })
      end, it.todos))
    end,
    rollback = function()
      -- (some may be done: GitLab knows)
      if h.todos == kept then
        h.todos = before
      end
      self:_ask_host(it.host, true)
    end,
    render = function()
      self.scope:invalidate()
    end,
  })
end

return M
