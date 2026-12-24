--- Comparing commits: the commits selected in visual mode in the log or
--- the status's recent commits, shown in the diff viewer as one diff; and
--- a branch compared with the current one (`dc` in the branches view).
--- Both have the viewer's Commits pane, where `<CR>` narrows the diff to
--- one commit.
---
--- The ends are the top and the bottom commit of the selection (rows are
--- in graph order, children above their parents). When the bottom one is
--- an ancestor of the top one, the diff covers both: from the bottom
--- commit's parent (the empty tree for a root commit) to the top commit,
--- like a merge request of those commits. Otherwise the two are compared
--- directly, bottom → top.
local act = require("gg.ui.git.act")
local git = require("gg.git")

local M = {}

-- the empty tree of a SHA-1 and of a SHA-256 repository
M.EMPTY_TREE = {
  [40] = "4b825dc642cb6eb9a060e54bf8d69288fbee4904",
  [64] = "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321",
}

---@class gg.ui.git.Range
---@field top gg.git.Commit the newest end (the new side)
---@field bottom gg.git.Commit the oldest end
---@field span boolean the bottom commit is an ancestor of the top one: its own changes are included

--- The two ends of the selected commits, in the order they are shown;
--- nil when fewer than two distinct commits are selected.
---@param commits gg.git.Commit[]
---@return gg.git.Commit|nil top
---@return gg.git.Commit|nil bottom
function M.ends(commits)
  local top, bottom = commits[1], commits[#commits]
  if not top or not bottom or top.sha == bottom.sha then
    return nil, nil
  end
  return top, bottom
end

--- The old side of a range: the bottom commit's parent (the empty tree for
--- a root commit) when the range spans it, else the bottom commit.
---@param range gg.ui.git.Range
---@return string
function M.from(range)
  local b = range.bottom
  if not range.span then
    return b.sha
  end
  if b.parents and #b.parents == 0 then
    return M.EMPTY_TREE[#b.sha] or M.EMPTY_TREE[40]
  end
  return b.sha .. "^"
end

--- The log range of the commits a range's diff is made of: nil when the
--- two ends are compared directly (the diff is not their commits').
---@param range gg.ui.git.Range
---@return string|nil
function M.commits_rev(range)
  if not range.span then
    return nil
  end
  local b = range.bottom
  if b.parents and #b.parents == 0 then
    return range.top.sha
  end
  return b.sha .. "^.." .. range.top.sha
end

--- Compare branch `head` with `base` (the current branch, or HEAD): what
--- `head` has since their merge base (`base...head`), like a merge request
--- of `head` into `base`.
---@param ctx { stack: gg.ui.Stack, cfg: table, now?: fun(): integer }
---@param root string
---@param base string
---@param head string
function M.branch(ctx, root, base, head)
  require("gg.ui.git.source").open(ctx, {
    root = root,
    kind = "revs",
    from = base,
    to = head,
    merge_base = true,
    compare = { base = base, head = head },
    commits_rev = base .. ".." .. head,
  })
end

--- Open the diff of the selected commits on `ctx.stack`: one commit opens
--- that commit's diff, several the diff between the ends.
---@param ctx { stack: gg.ui.Stack, cfg: table, now?: fun(): integer }
---@param root string
---@param commits gg.git.Commit[] in the order they are shown
---@param alive? fun(): boolean false once the screen that asked is closed
function M.open(ctx, root, commits, alive)
  local source = require("gg.ui.git.source")
  if #commits == 0 then
    return act.refuse("No commit selected")
  end
  local top, bottom = M.ends(commits)
  if not top then
    local c = commits[1]
    return source.open(ctx, { root = root, kind = "commit", rev = c.sha, commit = c })
  end
  git.log.is_ancestor(root, bottom.sha, top.sha):on_done(function(span, err)
    if alive and not alive() then
      return
    end
    if err then
      return act.refuse(act.failure("Compare", err))
    end
    local range = { top = top, bottom = bottom, span = span }
    source.open(ctx, { root = root, kind = "revs", from = M.from(range), to = top.sha, range = range, commits_rev = M.commits_rev(range) })
  end)
end

return M
