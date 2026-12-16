--- Which merge request goes with an issue, and which issue with a merge
--- request, in the split detail view. Pure.
---
--- The link is the branch: GitLab names an issue's branch `<iid>-<title>`
--- (`12-fix-login`), so a merge request whose source branch starts with
--- `<iid>-` belongs to issue `<iid>` of its own project. A branch can also
--- be named freely; then there is no telling, and the user picks from the
--- candidates: the merge requests related to the issue, or the issues the
--- merge request's description closes.
local M = {}

---@class gg.ui.SplitIssueRef
---@field iid integer
---@field project string
---@field title? string
---@field state? string

---@class gg.ui.SplitMatch
---@field status "loading"|"found"|"choose"|"none"
---@field item? table the partner ("found")
---@field candidates? table[] to pick from ("choose")

--- The issue `branch` is named after (`12-fix-login` -> 12), or nil. Like
--- GitLab, `<n>-<m>-stable` names a release branch, not an issue.
---@param branch string|nil
---@return integer|nil
function M.issue_iid(branch)
  if type(branch) ~= "string" or branch:match("^%d+%-%d+%-stable") then
    return nil
  end
  local n = branch:match("^(%d+)%-")
  return n and tonumber(n) or nil
end

local function same_project(a, b)
  return a ~= nil and b ~= nil and a:lower() == b:lower()
end

-- a merge request from a fork: its branch lives in another project
local function from_fork(mr)
  return mr.source_project_id ~= nil and mr.target_project_id ~= nil and mr.source_project_id ~= mr.target_project_id
end

local RANK = { opened = 1, locked = 2, merged = 3, closed = 4 }

--- Merge requests, open ones first, then merged, then closed; newest
--- first within each. A new list.
---@param mrs gg.MergeRequest[]
---@return gg.MergeRequest[]
function M.order(mrs)
  local out = vim.list_extend({}, mrs)
  table.sort(out, function(a, b)
    local ra, rb = RANK[a.state] or 5, RANK[b.state] or 5
    if ra ~= rb then
      return ra < rb
    end
    if (a.updated_at or "") ~= (b.updated_at or "") then
      return (a.updated_at or "") > (b.updated_at or "")
    end
    return (a.iid or 0) > (b.iid or 0)
  end)
  return out
end

--- The merge request of issue `iid` in `project` among `mrs`: one of the
--- same project whose source branch is named after the issue (open before
--- merged before closed, then the newest), or nil.
---@param iid integer
---@param project string
---@param mrs gg.MergeRequest[]
---@return gg.MergeRequest|nil
function M.mr_for_issue(iid, project, mrs)
  for _, mr in ipairs(M.order(mrs)) do
    if M.issue_iid(mr.source_branch) == iid and same_project(mr.project or project, project) and not from_fork(mr) then
      return mr
    end
  end
  return nil
end

--- The partner of an issue view.
---@param data { iid: integer, project: string, mrs: gg.ui.Loadable|nil } `mrs`: the related merge requests
---@return gg.ui.SplitMatch
function M.for_issue(data)
  local mrs = data.mrs
  if not mrs or mrs.status == "loading" then
    return { status = "loading" }
  end
  if mrs.status ~= "ready" or #(mrs.value or {}) == 0 then
    return { status = "none" }
  end
  local mr = M.mr_for_issue(data.iid, data.project, mrs.value)
  if mr then
    return { status = "found", item = mr }
  end
  return { status = "choose", candidates = M.order(mrs.value) }
end

--- The partner of a merge request view.
---
--- `refs` are the issues the description closes (`gg.ui.ClosingRef`) and
--- `issues` what was loaded of them by key (false: not found, nil: still
--- loading). `full`: the merge request has loaded (with its description).
---@param data { mr: gg.MergeRequest, project: string, full: boolean, refs: gg.ui.ClosingRef[], issues: table<string, gg.Issue|false> }
---@return gg.ui.SplitMatch
function M.for_mr(data)
  local mr = data.mr
  local project = mr.project or data.project
  local iid = M.issue_iid(mr.source_branch)
  if iid and not from_fork(mr) then
    return { status = "found", item = { iid = iid, project = project } }
  end
  if not data.full then
    return { status = "loading" }
  end
  local candidates = {}
  for _, r in ipairs(data.refs or {}) do
    local issue = data.issues and data.issues[r.key]
    if issue == nil then
      return { status = "loading" }
    end
    if issue then
      table.insert(candidates, {
        iid = r.iid,
        project = r.project or project,
        title = issue.title,
        state = issue.state,
      })
    end
  end
  if #candidates == 0 then
    return { status = "none" }
  end
  return { status = "choose", candidates = candidates }
end

--- A line of the picker: "!88 Title (merged)" / "#12 Title".
---@param kind "merge_request"|"issue"
---@param item table
---@return string
function M.label(kind, item)
  local text = ("%s%d %s"):format(kind == "merge_request" and "!" or "#", item.iid, item.title or "")
  if item.state and item.state ~= "opened" then
    text = text .. (" (%s)"):format(item.state)
  end
  return text
end

return M
