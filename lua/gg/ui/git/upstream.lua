--- What a branch and its upstream do not share, for the commit graph
--- (`gg.ui.git.graph.upstream`): the commits not pushed yet and the
--- commits not pulled yet.
local git = require("gg.git")

local M = {}

--- The most commits read on either side.
M.MAX = 500

---@class gg.ui.git.Upstream
---@field incoming gg.git.Commit[] only on the upstream, newest first (at most the limit)
---@field ahead table<string, boolean> the shas only on the branch

--- Read both sides of `branch` (from `gg.git.status.get`). Without an
--- upstream, or when reading fails, both are empty: the graph is drawn as
--- it is.
---@param root string
---@param branch gg.git.StatusBranch|nil
---@param limit integer the most incoming commits to read
---@return gg.Task resolves with gg.ui.git.Upstream
function M.read(root, branch, limit)
  local task = git.task
  return task.run(function()
    local out = { incoming = {}, ahead = {} }
    if not branch or branch.detached or not branch.upstream then
      return out
    end
    local ahead, behind = branch.ahead or 0, branch.behind or 0
    local none = task.resolved({ items = {} })
    local res = task
      .all({
        ahead > 0 and git.log.list(root, { rev = branch.upstream .. "..HEAD", per_page = math.min(ahead, M.MAX) }) or none,
        (behind > 0 and limit > 0)
            and git.log.list(root, { rev = "HEAD.." .. branch.upstream, graph = true, per_page = math.min(behind, limit, M.MAX) })
          or none,
      })
      :await()
    if not res then
      return out
    end
    for _, c in ipairs(res[1].items) do
      out.ahead[c.sha] = true
    end
    out.incoming = res[2].items
    return out
  end)
end

return M
