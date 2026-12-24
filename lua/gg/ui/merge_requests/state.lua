--- The state badge of a merge request in the table: the one thing it waits
--- for. Pure.
---
--- The first that applies:
---   Merged / Closed   not open any more
---   Conflict          it conflicts with the target branch
---   Changes           a reviewer requested changes
---   N threads         unresolved threads block the merge
---   Draft
---   Rebase / Blocked  GitLab blocks the merge for another reason
---   Approved          someone approved and no required approval is missing
---   N threads         unresolved threads that do not block the merge
---   Review            reviewers were asked, or an approval is required
---   Pipeline          the pipeline has to pass first
---   Ready             nothing is missing
---   Open              GitLab has not checked it (yet)
--- GitLab often answers "unchecked" as `detailed_merge_status`, so the
--- facts behind it (from the summary) count as much as the status itself.
local M = {}

M.THREADS_MAX = 99

---@alias gg.ui.MrStateKey "merged"|"closed"|"conflict"|"changes"|"threads"|"draft"|"rebase"|"blocked"|"approved"|"review"|"pipeline"|"ready"|"open"

---@class gg.ui.MrState
---@field key gg.ui.MrStateKey
---@field label string
---@field hl string

local STATES = {
  merged = { "Merged", "GitlabPillMerged" },
  closed = { "Closed", "GitlabPillDeclined" },
  conflict = { "Conflict", "GitlabPillConflict" },
  changes = { "Changes", "GitlabPillChanges" },
  threads = { "Threads", "GitlabPillThreads" },
  draft = { "Draft", "GitlabPillDraft" },
  rebase = { "Rebase", "GitlabPillBlocked" },
  blocked = { "Blocked", "GitlabPillBlocked" },
  approved = { "Approved", "GitlabPillApproved" },
  review = { "Review", "GitlabPillReview" },
  pipeline = { "Pipeline", "GitlabPillPending" },
  ready = { "Ready", "GitlabPillApproved" },
  open = { "Open", "GitlabPillOpen" },
}

-- detailed_merge_status values that block for a reason of their own
local BLOCKED = {
  blocked_status = true,
  merge_request_blocked = true,
  external_status_checks = true,
  jira_association_missing = true,
  locked_paths = true,
  locked_lfs_files = true,
  security_policy_violations = true,
  security_policy_pipeline_check = true,
  title_regex = true,
  merge_time = true,
}

local function state(key, label)
  local s = STATES[key]
  return { key = key, label = label or s[1], hl = s[2] }
end

local function threads(open)
  if open <= 0 or open > M.THREADS_MAX then
    return state("threads")
  end
  return state("threads", ("%d thread%s"):format(open, open == 1 and "" or "s"))
end

--- The state of a merge request, or nil while it cannot be told: its
--- summary is still loading or could not be fetched.
---@param mr gg.MergeRequest
---@param summary? gg.MergeRequestSummary
---@return gg.ui.MrState|nil
function M.of(mr, summary)
  if mr.state == "merged" or mr.state == "closed" then
    return state(mr.state)
  end
  local dms = mr.detailed_merge_status
  if mr.has_conflicts or dms == "conflict" then
    return state("conflict")
  end
  local checks = summary and summary.checks
  if not checks then
    return nil
  end
  if checks.changes_requested or dms == "requested_changes" then
    return state("changes")
  end
  local open = math.max(0, (checks.resolvable_discussions or 0) - (checks.resolved_discussions or 0))
  if checks.discussions_resolved == false or dms == "discussions_not_resolved" then
    return threads(open)
  end
  if mr.draft then
    return state("draft")
  end
  if dms == "need_rebase" then
    return state("rebase")
  elseif BLOCKED[dms] then
    return state("blocked")
  end
  -- `approved` is also true when no approval is required and nobody gave one
  local missing = checks.approved == false or dms == "not_approved"
  if checks.has_approvals and not missing then
    return state("approved")
  end
  if open > 0 then
    return threads(open)
  end
  if missing or #(mr.reviewers or {}) > 0 then
    return state("review")
  end
  if dms == "ci_must_pass" or dms == "ci_still_running" then
    return state("pipeline")
  end
  return state(dms == "mergeable" and "ready" or "open")
end

return M
