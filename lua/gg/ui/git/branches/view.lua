--- The git branches screen (`b` in the status view, `:GG branches`): switch
--- (`<CR>`), create (`n`), rename (`r`), delete (`x`), set the upstream
--- (`u`), the log of a branch (`l`), compare it with the current one
--- (`d`) or with any branch or tag (`D`), fetch with prune (`f`) and clean up
--- (`X`: delete the merged and gone branches). See
--- `docs/git_log_design_spec.md`.
local act = require("gg.ui.git.act")
local confirm = require("gg.ui.components.confirm")
local git = require("gg.git")
local gitlab = require("gg.ui.git.gitlab")
local highlights = require("gg.ui.highlights")
local host = require("gg.ui.detail.host")
local picker = require("gg.ui.components.picker")
local render = require("gg.ui.git.branches.render")

local M = {}

M.TAB = "main"

---@class gg.ui.git.BranchesView
---@field ctx gg.ui.git.Ctx
---@field h gg.ui.DetailHost
---@field screen gg.ui.Screen
---@field data gg.ui.git.BranchesData
local View = {}
View.__index = View
M.View = View

local function fk(k)
  return picker.first_key(k)
end

--- Open the branches screen on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@return gg.ui.git.BranchesView
function M.open(ctx)
  highlights.setup()
  local self = setmetatable({
    ctx = ctx,
    root = ctx.root,
    tasks = {},
    data = { root = ctx.root, sections = {}, folded = {}, status = "loading", now = os.time() },
  }, View)
  self.h = host.new({
    stack = ctx.stack,
    cfg = ctx.cfg,
    name = "git_branches",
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

--- (Re)load the refs (marked merged into the default branch) and the
--- branch line; then, with a GitLab project, the merged merge requests.
function View:load()
  local d = self.data
  local root = self.root
  self:_run(
    "load",
    git.task.run(function()
      local default = git.refs.default(root):await()
      local res, err = git.task.all({ git.refs.list(root, { merged = default or nil }), git.status.get(root, { untracked = "no" }) }):await()
      if err then
        return nil, err
      end
      return { refs = res[1], status = res[2], default = default or nil }
    end),
    function(res, err)
      if err then
        d.status, d.err = "error", err.message or tostring(err)
        return self:render()
      end
      d.status, d.err = "ready", nil
      d.refs = res.refs
      d.default = res.default
      d.default_local = render.default_local(res.default, res.refs)
      d.sections = render.sections(res.refs)
      d.branch = res.status.branch
      if self.merged_mrs then
        d.mrs = render.mr_merged(d.refs, self.merged_mrs)
      end
      self:_gitlab()
      self:render()
      if not self.placed then
        self.placed = true
        self:_first()
      end
    end
  )
end

---@private
function View:_first()
  local h = self.h
  local doc = h.docs[h:buf(M.TAB)]
  for lnum = 1, doc and #doc.lines or 0 do
    if doc.rows[lnum] and doc.rows[lnum].kind == "ref" then
      h:set_cursor(lnum)
      return self:_hints()
    end
  end
end

--- Redraw; the cursor stays on its ref.
function View:render()
  local h = self.h
  if h.closed then
    return
  end
  self.data.now = self.ctx.now and self.ctx.now() or os.time()
  local info, lnum = h:current()
  local body, title = render.header(self.data, h:header_width())
  h:set_header(body, title)
  h:set_content(M.TAB, render.content(self.data, h:content_width()))
  local doc = h.docs[h:buf(M.TAB)]
  local want = info and info.ref and info.ref.ref
  local found
  for l = 1, want and doc and #doc.lines or 0 do
    local r = doc.rows[l]
    if r and r.ref and r.ref.ref == want then
      found = l
    end
  end
  if found or lnum then
    h:set_cursor(found or lnum)
  end
  self:_hints(true)
end

-- what the row under the cursor is: "branch", "current" (the branch
-- checked out), "remote", "tag", "section" or "none"
---@private
function View:_context()
  local info = self.h:current()
  local r = info and info.ref
  if r then
    return r.current and "current" or r.kind
  end
  return info and info.section and "section" or "none"
end

--- The key hints of the row under the cursor: only the keys that do
--- something there.
---@param context? string default: the row under the cursor (see `_context`)
---@return { key: string|nil, desc: string }[]
function View:hints(context)
  local k = self.h.keys
  context = context or self:_context()
  local list = {}
  local function add(key, desc)
    table.insert(list, { key = fk(key), desc = desc })
  end
  local ref = context == "branch" or context == "current" or context == "remote" or context == "tag"
  if context == "branch" or context == "remote" then
    add(k.git_switch, "Switch")
  elseif context == "tag" then
    add(k.git_switch, "Check out")
  end
  add(k.git_new_branch, ref and "New from here" or "New branch")
  if context == "branch" or context == "current" then
    add(k.git_rename_branch, "Rename")
  end
  if context == "branch" or context == "remote" then
    add(k.git_delete_branch, "Delete")
  end
  if context == "branch" or context == "current" then
    add(k.git_upstream, "Upstream")
  end
  if context == "branch" or context == "remote" or context == "tag" then
    add(k.git_rebase_onto, "Rebase onto")
  end
  if context == "branch" or context == "remote" or context == "tag" then
    add(k.git_compare, "Compare")
  end
  if ref then
    add(k.git_compare_with, "Compare with…")
  end
  if ref then
    add(k.git_log, "Log")
  elseif context == "section" then
    add(k.toggle_fold, "Fold")
  end
  if #self:stale() > 0 then
    add(k.git_cleanup, "Clean up")
  end
  add(k.git_fetch, "Fetch")
  return list
end

-- the footer's hints; on a cursor move only when the kind of row changed
---@private
function View:_hints(force)
  local context = self:_context()
  if context == self.hint_context and not force then
    return
  end
  self.hint_context = context
  self.h:set_hints(M.TAB, self:hints(context))
end

-- once per screen: the merged merge requests of the GitLab project, if
-- the repository has one (silent without)
---@private
function View:_gitlab()
  if self.gitlab_asked then
    return
  end
  self.gitlab_asked = true
  self:_run(
    "gitlab",
    git.task.run(function()
      local target = gitlab.target(self.root):await()
      if not target then
        return false
      end
      return gitlab.merged_branches(target):await()
    end),
    function(merged)
      if not merged then
        return
      end
      self.merged_mrs = merged
      self.data.mrs = render.mr_merged(self.data.refs or {}, merged)
      self:render()
    end
  )
end

--- The local branches `X` deletes (see `render.stale`).
---@return gg.ui.git.Stale[]
function View:stale()
  return render.stale(self.data.refs or {}, self.data.default, self.data.mrs)
end

--- `X`: delete the merged branches, those whose upstream is gone and those
--- whose merge request is merged, after one confirm that lists them.
function View:cleanup()
  local list = self:stale()
  if #list == 0 then
    return act.refuse("No merged or gone branches")
  end
  local lines, forced = {}, 0
  for _, s in ipairs(list) do
    table.insert(lines, ("  %s  (%s%s)"):format(s.ref.name, s.why, s.force and ", not merged into " .. (self.data.default_local or "the default branch") or ""))
    forced = forced + (s.force and 1 or 0)
  end
  local q = ("Delete %d branch%s?\n%s"):format(#list, #list == 1 and "" or "es", table.concat(lines, "\n"))
  confirm.ask(q, function()
    local root = self.root
    self:_change("Clean up", function()
      return git.task.run(function()
        local n = 0
        for _, s in ipairs(list) do
          local _, err = git.refs.delete(root, s.ref.name, { force = s.force }):await()
          if err then
            return nil, err
          end
          n = n + 1
        end
        return n
      end)
    end, ("Deleted %d branch%s"):format(#list, #list == 1 and "" or "es"))
  end)
end

--- `d`: what the ref under the cursor has that the current branch (or
--- HEAD) does not, since their merge base, in the diff viewer.
function View:compare()
  local r = self:ref({ branch = true, remote = true, tag = true }, "Put the cursor on a branch or a tag")
  if not r then
    return
  end
  if r.current then
    return act.refuse("That is the current branch")
  end
  local base = (self.data.branch and self.data.branch.head) or "HEAD"
  require("gg.ui.git.compare").branch({ stack = self.ctx.stack, cfg = self.ctx.cfg, now = self.ctx.now }, self.root, base, r.name)
end

--- `D`: what the ref under the cursor has that a branch or tag picked
--- from a list does not, since their merge base.
function View:compare_with()
  local r = self:ref(nil, "Put the cursor on a branch or a tag")
  if not r then
    return
  end
  local choices = {}
  for _, s in ipairs(self.data.sections) do
    for _, o in ipairs(s.refs) do
      if o.name ~= r.name then
        table.insert(choices, o.name)
      end
    end
  end
  if #choices == 0 then
    return act.refuse("No other branch or tag")
  end
  confirm.select(choices, { prompt = ("Compare %s with"):format(r.name) }, function(base)
    if not base or self.h.closed then
      return
    end
    require("gg.ui.git.compare").branch({ stack = self.ctx.stack, cfg = self.ctx.cfg, now = self.ctx.now }, self.root, base, r.name)
  end)
end

--- `f`: fetch every remote and prune the remote branches that are gone.
function View:fetch()
  require("gg.ui.git.remote").fetch(self.ctx, { all = true, prune = true }, function()
    if not self.h.closed then
      self:load()
    end
  end)
end

--- The ref under the cursor, or nil (says why).
---@param kinds? table<string, boolean> the kinds allowed (default all)
---@param why? string
---@return gg.git.Ref|nil
function View:ref(kinds, why)
  local info = self.h:current()
  local r = info and info.ref
  if not r or (kinds and not kinds[r.kind]) then
    act.refuse(why or "Put the cursor on a branch")
    return nil
  end
  return r
end

---@private
function View:_change(what, start, success, done)
  return act.run({
    what = what,
    task = start,
    stack = self.ctx.stack,
    alive = function()
      return not self.h.closed
    end,
    success = success,
    done = function(res, err)
      self:load()
      if done then
        done(res, err)
      end
    end,
  })
end

-- the local branch named `name`, if any
---@private
function View:_local(name)
  for _, s in ipairs(self.data.sections) do
    if s.key == "local" then
      for _, r in ipairs(s.refs) do
        if r.name == name then
          return r
        end
      end
    end
  end
  return nil
end

--- `<CR>`: switch to the branch; a remote branch gets a local tracking
--- branch (or its local branch of the same name); a tag is checked out
--- detached (asks first).
function View:switch()
  local r = self:ref()
  if not r then
    return
  end
  local root = self.root
  if r.current then
    return act.refuse("Already on " .. r.name)
  end
  if r.kind == "branch" then
    return self:_change("Switch", function()
      return git.refs.switch(root, r.name)
    end, "Switched to " .. r.name)
  end
  if r.kind == "remote" then
    local short = r.name:sub(#(r.remote or "") + 2)
    if self:_local(short) then
      return self:_change("Switch", function()
        return git.refs.switch(root, short)
      end, "Switched to " .. short)
    end
    return self:_change("Switch", function()
      return git.refs.switch(root, r.name, { track = true })
    end, ("Switched to a new branch %s tracking %s"):format(short, r.name))
  end
  confirm.ask(("Check out %s without a branch (detached HEAD)?"):format(r.name), function()
    self:_change("Checkout", function()
      return git.refs.switch(root, r.name, { detach = true })
    end, "HEAD is now at " .. r.name)
  end)
end

--- `n`: a new branch from the ref under the cursor (or HEAD), then switch.
function View:create()
  local info = self.h:current()
  local start = info and info.ref and info.ref.name or nil
  local prompt = start and ("New branch from %s: "):format(start) or "New branch: "
  confirm.input({ prompt = prompt }, function(name)
    name = name and vim.trim(name) or ""
    if name == "" then
      return
    end
    self:_change("Create", function()
      return git.refs.create(self.root, name, { start = start, switch = true })
    end, "Switched to a new branch " .. name)
  end)
end

--- `r`: rename the local branch under the cursor.
function View:rename()
  local r = self:ref({ branch = true }, "Put the cursor on a local branch")
  if not r then
    return
  end
  confirm.input({ prompt = ("Rename %s to: "):format(r.name), default = r.name }, function(name)
    name = name and vim.trim(name) or ""
    if name == "" or name == r.name then
      return
    end
    self:_change("Rename", function()
      return git.refs.rename(self.root, r.name, name)
    end, ("Renamed %s to %s"):format(r.name, name))
  end)
end

--- `x`: delete the branch under the cursor (asks; an unmerged one asks
--- again to force). A remote branch is deleted on its remote.
function View:delete()
  local r = self:ref({ branch = true, remote = true }, "Put the cursor on a branch")
  if not r then
    return
  end
  local root = self.root
  if r.current then
    return act.refuse("Switch to another branch first")
  end
  if r.kind == "remote" then
    local short = r.name:sub(#(r.remote or "") + 2)
    return confirm.ask(("Delete %s on the remote %s?"):format(short, r.remote), function()
      self:_change("Delete", function()
        return git.remote.delete_branch(root, short, { remote = r.remote })
      end, "Deleted " .. r.name)
    end)
  end
  confirm.ask(("Delete the branch %s?"):format(r.name), function()
    act.run({
      what = "Delete",
      task = function()
        return git.refs.delete(root, r.name)
      end,
      alive = function()
        return not self.h.closed
      end,
      stack = self.ctx.stack,
      success = "Deleted " .. r.name,
      done = function(_, err)
        local msg = err and ((err.message or "") .. " " .. ((err.details or {}).stderr or "")) or ""
        if err and msg:find("not fully merged", 1, true) then
          return confirm.ask(("%s is not fully merged. Delete it anyway?"):format(r.name), function()
            self:_change("Delete", function()
              return git.refs.delete(root, r.name, { force = true })
            end, "Deleted " .. r.name)
          end)
        end
        self:load()
      end,
    })
  end)
end

--- `u`: choose the upstream of the local branch under the cursor (or none).
function View:upstream()
  local r = self:ref({ branch = true }, "Put the cursor on a local branch")
  if not r then
    return
  end
  local choices = {}
  for _, s in ipairs(self.data.sections) do
    if s.key == "remote" then
      for _, rr in ipairs(s.refs) do
        table.insert(choices, rr.name)
      end
    end
  end
  if r.upstream then
    table.insert(choices, 1, "(none)")
  end
  if #choices == 0 then
    return act.refuse("No remote branches: fetch first")
  end
  confirm.select(choices, { prompt = ("Upstream of %s"):format(r.name) }, function(choice)
    if not choice then
      return
    end
    local up = choice ~= "(none)" and choice or nil
    self:_change("Upstream", function()
      return git.refs.set_upstream(self.root, r.name, up)
    end, up and ("%s now tracks %s"):format(r.name, up) or ("%s has no upstream now"):format(r.name))
  end)
end

--- `za`: fold the section under the cursor.
function View:toggle_fold()
  local info = self.h:current()
  local key = info and info.section
  if not key then
    return
  end
  self.data.folded[key] = not self.data.folded[key] or nil
  self:render()
end

---@private
function View:_maps()
  local h, k = self.h, self.h.keys
  local function m(key, fn, desc)
    h:map_all(key, fn, desc)
  end
  m(k.git_switch, function()
    self:switch()
  end, "Switch")
  m(k.git_new_branch, function()
    self:create()
  end, "New branch")
  m(k.git_rename_branch, function()
    self:rename()
  end, "Rename")
  m(k.git_delete_branch, function()
    self:delete()
  end, "Delete")
  m(k.git_upstream, function()
    self:upstream()
  end, "Set the upstream")
  m(k.toggle_fold, function()
    self:toggle_fold()
  end, "Fold the section")
  m(k.git_compare, function()
    self:compare()
  end, "Compare with the current branch")
  m(k.git_compare_with, function()
    self:compare_with()
  end, "Compare with a branch or tag")
  m(k.git_cleanup, function()
    self:cleanup()
  end, "Delete the merged and gone branches")
  m(k.git_fetch, function()
    self:fetch()
  end, "Fetch and prune")
  m(k.git_rebase_onto, function()
    local r = self:ref({ branch = true, remote = true, tag = true }, "Put the cursor on a branch or a tag")
    if not r then
      return
    end
    if r.current then
      return act.refuse("That is the current branch")
    end
    require("gg.ui.git.rebase").onto({
      stack = self.ctx.stack,
      cfg = self.ctx.cfg,
      root = self.root,
      now = self.ctx.now,
      alive = function()
        return not h.closed
      end,
    }, r.name)
  end, "Rebase the current branch onto this one")
  m(k.git_log, function()
    local info = h:current()
    local rev = info and info.ref and info.ref.name or nil
    require("gg.ui.git").log({ stack = self.ctx.stack, cfg = self.ctx.cfg, root = self.root, now = self.ctx.now }, { rev = rev })
  end, "Log")
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = h.augroup,
    buffer = h:buf(M.TAB),
    callback = function()
      if not h.closed then
        self:_hints()
      end
    end,
  })
end

return M
