--- Detail views: issue, milestone, merge request and pipeline.
---
--- Each one is pushed onto the picker's stack (`gg.ui.runtime.stack`);
--- `q` goes back to the screen below, `Q` closes everything. Detail views
--- open each other through the same functions, so every jump can be undone
--- with `q`. An issue and its merge request share the screen (`gS`).
local M = {}

---@class gg.ui.DetailCtx
---@field stack gg.ui.Stack
---@field cfg gg.ui.Config
---@field host string
---@field project string full path of the project the item belongs to
---@field root? string|false the project's local repository; false: not cloned here; nil: the working directory's (see `gg.ui.project`)
---@field now? fun(): integer epoch seconds (tests)
---@field today? gg.ui.Date (tests)

-- an issue or a merge request: with its partner when there is one
local function push_split(ctx, kind, item)
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return require("gg.ui.detail.split.view").open(c, kind, item).screen
  end)
end

local function push(ctx, module, item)
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return require(module).open(c, item).screen
  end)
end

--- Open the detail view of `issue` (a full or partial `gg.Issue`; `iid` is
--- required, `project` overrides the context's project), split with its
--- merge request when there is one (`gg.ui.detail.split.view`).
---@param ctx gg.ui.DetailCtx
---@param issue gg.Issue|{ iid: integer, project?: string }
---@return gg.ui.Screen|nil
function M.issue(ctx, issue)
  return push_split(ctx, "issue", issue)
end

--- Open the detail view of `milestone` (`id` is required).
---@param ctx gg.ui.DetailCtx
---@param milestone gg.MilestoneRef|gg.Milestone
---@return gg.ui.Screen|nil
function M.milestone(ctx, milestone)
  return push(ctx, "gg.ui.detail.milestone.view", milestone)
end

--- Open the detail view of merge request `mr` (`iid` is required), split
--- with its issue when there is one (`gg.ui.detail.split.view`).
---@param ctx gg.ui.DetailCtx
---@param mr gg.MergeRequest|{ iid: integer, project?: string }
---@return gg.ui.Screen|nil
function M.merge_request(ctx, mr)
  return push_split(ctx, "merge_request", mr)
end

--- Open the detail view of `pipeline` (`id` is required).
---@param ctx gg.ui.DetailCtx
---@param pipeline gg.Pipeline|{ id: integer, project?: string }
---@return gg.ui.Screen|nil
function M.pipeline(ctx, pipeline)
  return push(ctx, "gg.ui.detail.pipeline.view", pipeline)
end

--- Open the review of merge request `mr`: its diff, threads and pending
--- comments (`iid` is required). `opts.path` is the file to start on; with
--- `opts.only` it is the only one shown.
---@param ctx gg.ui.DetailCtx
---@param mr gg.MergeRequest|{ iid: integer, project?: string }
---@param opts? { path?: string, only?: boolean }
---@return gg.ui.Screen|nil
function M.review(ctx, mr, opts)
  return push(ctx, "gg.ui.detail.review.view", { mr = mr, path = opts and opts.path or nil, only = opts and opts.only or nil })
end

return M
