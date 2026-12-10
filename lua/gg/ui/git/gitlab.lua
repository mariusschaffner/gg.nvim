--- GitLab from the git screens (`:GG`) and the local repository from the
--- GitLab screens:
---
---   * the GitLab project of a repository (the remote that points to a
---     configured host: `origin` first),
---   * the current branch's open merge request and pipeline (status header),
---   * the merge requests that contain a commit (log and blame),
---   * a merge request offered after the first push of a branch,
---   * each commit's latest pipeline (log, opt-in),
---   * checking a merge request out locally (merge request view, `A`).
---
--- Without a GitLab host for the repository everything here stays silent:
--- the git screens work the same without GitLab.
local act = require("gg.ui.git.act")
local confirm = require("gg.ui.components.confirm")
local git = require("gg.git")
local gg = require("gg.gitlab")
local project = require("gg.ui.project")

local task = gg.task

local M = {}

--- Seconds the status view keeps the branch's merge request and pipeline
--- before asking GitLab again (sooner when the branch or HEAD changes).
M.TTL = 60
--- Pipelines read for the log, newest first, matched to its commits.
M.LOG_PIPELINES = 100

---@class gg.ui.git.Target : gg.ui.Target
---@field remote string the git remote that points to the project

local function same(a, b)
  return type(a) == "string" and type(b) == "string" and a:lower() == b:lower()
end

--- The GitLab project of the repository at `root`: the first remote
--- (`origin` first) whose URL is a project on a configured host. Resolves
--- with a `gg.ui.git.Target`, or `false` when there is none. Never fails.
---@param root string
---@return gg.Task resolves with gg.ui.git.Target|false
function M.target(root)
  return task.run(function()
    local remotes = git.repo.remotes(root):await()
    if not remotes then
      return false
    end
    table.sort(remotes, function(a, b)
      if (a.name == "origin") ~= (b.name == "origin") then
        return a.name == "origin"
      end
      return a.name < b.name
    end)
    for _, r in ipairs(remotes) do
      local url = r.fetch_url or r.push_url
      local t = url and project.parse(url)
      if t then
        return { host = t.host, project = t.project, remote = r.name }
      end
    end
    return false
  end)
end

--- The branches whose merge request is merged: the project's last 100
--- merged merge requests, by source branch (the newest wins).
---@param target { host: string, project: string }
---@return gg.Task resolves with table<string, { iid: integer, sha: string|nil }> branch -> its merged merge request
function M.merged_branches(target)
  return task.run(function()
    local page, err = gg.merge_requests
      .list({ host = target.host, project = target.project, state = "merged", order_by = "updated_at", sort = "desc" }, { per_page = 100 })
      :await()
    if err then
      return nil, err
    end
    local out = {}
    for _, mr in ipairs(page.items or {}) do
      if mr.source_branch and not out[mr.source_branch] then
        out[mr.source_branch] = { iid = mr.iid, sha = mr.sha }
      end
    end
    return out
  end)
end

--- The remote of `root` that points to `host` / `project_path`, or nil.
---@param root string
---@param host string
---@param project_path string
---@return gg.Task resolves with string|false
function M.remote_for(root, host, project_path)
  return task.run(function()
    for _, r in ipairs(git.repo.remotes(root):await() or {}) do
      local url = r.fetch_url or r.push_url
      local t = url and project.parse(url)
      if t and same(t.host, host) and same(t.project, project_path) then
        return r.name
      end
    end
    return false
  end)
end

---@class gg.ui.git.BranchInfo
---@field mr gg.MergeRequest|nil the branch's open merge request
---@field pipeline gg.Pipeline|nil the merge request's head pipeline, else the branch's latest

--- The open merge request of `branch` and its pipeline (the merge
--- request's head pipeline, else the branch's latest pipeline).
---@param target gg.ui.Target
---@param branch string
---@return gg.Task resolves with gg.ui.git.BranchInfo
function M.branch(target, branch)
  local base = { host = target.host, project = target.project }
  return task.run(function()
    local page, err = gg.merge_requests.list(vim.tbl_extend("force", base, { source_branch = branch, state = "opened" }), { per_page = 1 }):await()
    if err then
      return nil, err
    end
    local mr = page.items[1]
    local pipeline
    if mr then
      local sums = gg.merge_requests.summaries(vim.tbl_extend("force", base, { iids = { mr.iid } })):await()
      pipeline = sums and sums[1] and sums[1].head_pipeline or nil
    end
    if not pipeline then
      local pp, perr = gg.pipelines.list(vim.tbl_extend("force", base, { ref = branch }), { per_page = 1 }):await()
      if perr then
        return nil, perr
      end
      pipeline = pp.items[1]
    end
    return { mr = mr, pipeline = pipeline }
  end)
end

--- The latest pipeline of each commit among the last `M.LOG_PIPELINES`
--- pipelines of `ref` (of the project when `ref` is nil), by full sha.
---@param target gg.ui.Target
---@param ref string|nil
---@return gg.Task resolves with table<string, gg.Pipeline>
function M.pipelines_by_sha(target, ref)
  return task.run(function()
    local page, err = gg.pipelines.list({ host = target.host, project = target.project, ref = ref }, { per_page = M.LOG_PIPELINES }):await()
    if err then
      return nil, err
    end
    local out = {}
    for _, p in ipairs(page.items) do
      -- newest first: the first one of a sha is its latest
      if p.sha and not out[p.sha] then
        out[p.sha] = p
      end
    end
    return out
  end)
end

---@class gg.ui.git.GitlabCtx
---@field stack gg.ui.Stack
---@field cfg gg.ui.Config
---@field root string
---@field now? fun(): integer

local function detail_ctx(ctx, target)
  return { stack = ctx.stack, cfg = ctx.cfg, host = target.host, project = target.project, now = ctx.now }
end

local NO_PROJECT = "No GitLab project for this repository (no remote points to a configured GitLab host)"

local function mr_label(mr)
  return ("!%d %s (%s)"):format(mr.iid, mr.title or "", mr.state or "")
end

--- Open the merge request `mr` in its detail view, or with `browse` in the
--- browser.
---@param ctx gg.ui.git.GitlabCtx
---@param target gg.ui.Target
---@param mr gg.MergeRequest
---@param browse? boolean
function M.open_mr(ctx, target, mr, browse)
  if browse then
    if not mr.web_url then
      return act.refuse("The merge request has no web URL")
    end
    return vim.ui.open(mr.web_url)
  end
  require("gg.ui.detail").merge_request(detail_ctx(ctx, target), mr)
end

--- Open the pipeline `pipeline` in its detail view, or with `browse` in the
--- browser.
---@param ctx gg.ui.git.GitlabCtx
---@param target gg.ui.Target
---@param pipeline gg.Pipeline
---@param browse? boolean
function M.open_pipeline(ctx, target, pipeline, browse)
  if browse then
    if not pipeline.web_url then
      return act.refuse("The pipeline has no web URL")
    end
    return vim.ui.open(pipeline.web_url)
  end
  require("gg.ui.detail").pipeline(detail_ctx(ctx, target), pipeline)
end

--- The merge request of commit `sha` (`gm` in the log and the blame): the
--- one that contains it, or the user picks when there are several. Opens
--- it in its detail view, or with `browse` in the browser.
---@param ctx gg.ui.git.GitlabCtx
---@param sha string
---@param browse? boolean
---@param alive? fun(): boolean
function M.commit_mr(ctx, sha, browse, alive)
  local short = sha:sub(1, 8)
  M.target(ctx.root):on_done(function(target)
    if alive and not alive() then
      return
    end
    if not target then
      return act.refuse(NO_PROJECT)
    end
    gg.merge_requests.for_commit({ host = target.host, project = target.project, sha = sha }):on_done(function(page, err)
      if alive and not alive() then
        return
      end
      if err then
        -- a commit GitLab does not have yet
        if err.kind == "not_found" then
          return act.refuse(("%s is not on GitLab (push it first)"):format(short))
        end
        return act.refuse(act.failure("Merge requests of " .. short, err))
      end
      local mrs = page.items
      if #mrs == 0 then
        return act.refuse(("No merge request contains %s"):format(short))
      end
      if #mrs == 1 then
        return M.open_mr(ctx, target, mrs[1], browse)
      end
      confirm.select(mrs, { prompt = ("Merge requests with %s"):format(short), format_item = mr_label }, function(choice)
        if choice then
          M.open_mr(ctx, target, choice, browse)
        end
      end)
    end)
  end)
end

--- After a push of `branch`: when GitLab has no open merge request for it
--- and it is not the project's default branch, offer to create one (the
--- creation popup, on `ctx.stack`). Silent without a GitLab project.
---@param ctx gg.ui.git.GitlabCtx
---@param branch string
---@param alive? fun(): boolean
function M.offer_mr(ctx, branch, alive)
  task
    .run(function()
      local target = M.target(ctx.root):await()
      if not target then
        return false
      end
      local base = { host = target.host, project = target.project }
      local p = gg.projects.get(base):await()
      if not p or p.default_branch == branch then
        return false
      end
      local page = gg.merge_requests.list(vim.tbl_extend("force", base, { source_branch = branch, state = "opened" }), { per_page = 1 }):await()
      if not page or #page.items > 0 then
        return false
      end
      return target
    end)
    :on_done(function(target)
      if not target or (alive and not alive()) then
        return
      end
      confirm.ask(("Create a merge request for %s?"):format(branch), function()
        if alive and not alive() then
          return
        end
        require("gg.ui.create").merge_request(detail_ctx(ctx, target), { source_branch = branch, cwd = ctx.root })
      end)
    end)
end

---@class gg.ui.git.CheckoutPlan
---@field remote string
---@field refspec string what to fetch
---@field branch string the local branch to end on
---@field track string|nil the remote branch to track when `branch` is new

--- How to check out merge request `mr` from `remote` (pure): its source
--- branch when it comes from the same project, else `mr-<iid>` from GitLab's
--- `refs/merge-requests/<iid>/head`.
---@param mr gg.MergeRequest
---@param remote string
---@return gg.ui.git.CheckoutPlan
function M.checkout_plan(mr, remote)
  local fork = mr.source_project_id and mr.target_project_id and mr.source_project_id ~= mr.target_project_id
  if fork or not mr.source_branch or mr.source_branch == "" then
    local name = "mr-" .. mr.iid
    return { remote = remote, refspec = ("refs/merge-requests/%d/head:refs/heads/%s"):format(mr.iid, name), branch = name }
  end
  local b = mr.source_branch
  return { remote = remote, refspec = ("+refs/heads/%s:refs/remotes/%s/%s"):format(b, remote, b), branch = b, track = remote .. "/" .. b }
end

---@class gg.ui.git.CheckoutOpts
---@field cwd? string default: the working directory
---@field stack? gg.ui.Stack told `changed("git")` after a success
---@field alive? fun(): boolean
---@field done? fun(ok: boolean)

--- Check out merge request `mr` (of `host` / `project_path`) in the
--- repository at `opts.cwd`: fetch it from the remote that points to the
--- project, then switch to its branch (see `checkout_in`).
---@param mr gg.MergeRequest
---@param host string
---@param project_path string
---@param opts? gg.ui.git.CheckoutOpts
function M.checkout(mr, host, project_path, opts)
  opts = opts or {}
  task
    .run(function()
      local root = git.repo.root(opts.cwd or vim.fn.getcwd()):await()
      if not root then
        return { refuse = "The working directory is not a git repository" }
      end
      local remote = M.remote_for(root, host, project_path):await()
      if not remote then
        return { refuse = ("The working directory is not a clone of %s (no remote points to it)"):format(project_path) }
      end
      return { root = root, remote = remote }
    end)
    :on_done(function(r, err)
      if opts.alive and not opts.alive() then
        return
      end
      if not r or r.refuse then
        act.refuse(r and r.refuse or act.failure("Check out", err))
        if opts.done then
          opts.done(false)
        end
        return
      end
      M.checkout_in(r.root, r.remote, mr, opts)
    end)
end

--- Check out merge request `mr` in the repository `root` from `remote`
--- (see `checkout_plan`): fetch, then switch to the branch, creating it
--- (tracking the remote branch) when it is new. A branch that would not
--- fast-forward to the merge request's head is left alone (an error).
---@param root string
---@param remote string
---@param mr gg.MergeRequest
---@param opts? gg.ui.git.CheckoutOpts
function M.checkout_in(root, remote, mr, opts)
  opts = opts or {}
  local plan = M.checkout_plan(mr, remote)
  local function done(ok)
    if opts.done then
      opts.done(ok)
    end
  end
  task
    .run(function()
      local current = git.refs.current(root):await()
      if not plan.track and current == plan.branch then
        return { refuse = ("Already on %s: switch to another branch to update it"):format(plan.branch) }
      end
      local exists = false
      for _, b in ipairs(git.refs.list(root, { kinds = { "branch" } }):await() or {}) do
        if b.name == plan.branch then
          exists = true
        end
      end
      return { exists = exists, current = current }
    end)
    :on_done(function(r, err)
      if opts.alive and not opts.alive() then
        return
      end
      if not r or r.refuse then
        act.refuse(r and r.refuse or act.failure("Check out", err))
        return done(false)
      end
      act.run({
        what = "Check out",
        busy = ("Fetching !%d…"):format(mr.iid),
        stack = opts.stack,
        alive = opts.alive,
        task = function()
          return task.run(function()
            local _, err = git.remote.fetch(root, { remote = plan.remote, refspecs = { plan.refspec } }):await()
            if err then
              return nil, err
            end
            if r.current == plan.branch then
              return true
            end
            if plan.track and not r.exists then
              return git.refs.switch(root, plan.track, { track = true }):await()
            end
            return git.refs.switch(root, plan.branch):await()
          end)
        end,
        success = ("Checked out !%d on %s"):format(mr.iid, plan.branch),
        done = function(_, err)
          done(err == nil)
        end,
      })
    end)
end

---@class gg.ui.git.RebaseLocallyOpts
---@field cwd? string default: the working directory
---@field stack gg.ui.Stack the editor is pushed on it
---@field cfg gg.ui.Config
---@field alive? fun(): boolean

--- Rebase merge request `mr`'s source branch onto its target branch in the
--- local repository: the current branch must be the source branch; the
--- target is fetched from the remote that points to the project, then the
--- rebase editor opens on `opts.stack` onto `<remote>/<target>`. After the
--- rebase, a push is offered (a force push asks first).
---@param mr gg.MergeRequest
---@param host string
---@param project_path string
---@param opts gg.ui.git.RebaseLocallyOpts
function M.rebase_locally(mr, host, project_path, opts)
  local alive = opts.alive or function()
    return true
  end
  local target = mr.target_branch
  task
    .run(function()
      local root = git.repo.root(opts.cwd or vim.fn.getcwd()):await()
      if not root then
        return { refuse = "The working directory is not a git repository" }
      end
      local remote = M.remote_for(root, host, project_path):await()
      if not remote then
        return { refuse = ("The working directory is not a clone of %s (no remote points to it)"):format(project_path) }
      end
      if not M.checkout_plan(mr, remote).track then
        return { refuse = "The merge request comes from a fork: rebase it there" }
      end
      local current = git.refs.current(root):await()
      if current ~= mr.source_branch then
        return { refuse = ("Check out %s first (Check out locally in this menu)"):format(mr.source_branch) }
      end
      return { root = root, remote = remote }
    end)
    :on_done(function(r, err)
      if not alive() then
        return
      end
      if not r or r.refuse then
        return act.refuse(r and r.refuse or act.failure("Rebase", err))
      end
      act.notice(("Fetching %s…"):format(target))
      local refspec = ("+refs/heads/%s:refs/remotes/%s/%s"):format(target, r.remote, target)
      git.remote.fetch(r.root, { remote = r.remote, refspecs = { refspec } }):on_done(function(_, ferr)
        if not alive() then
          return
        end
        if ferr then
          return act.refuse(act.failure("Fetch", ferr))
        end
        local ctx = { stack = opts.stack, cfg = opts.cfg, root = r.root, alive = alive }
        require("gg.ui.git.rebase").onto(ctx, r.remote .. "/" .. target, {
          on_done = function(res)
            opts.stack:changed("merge_request")
            if res and res.done then
              require("gg.ui.git.remote").push({ root = r.root, stack = opts.stack, alive = alive })
            end
          end,
        })
      end)
    end)
end

return M
