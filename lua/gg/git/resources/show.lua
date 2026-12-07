--- File content at a revision or in the index.
local common = require("gg.git.resources.common")
local task = require("gg.core.task")

local M = {}

--- The content of `path` at `rev`, or in the index when `rev` is nil (the
--- bytes as stored, no conversion). Fails with `not_found` when the file
--- does not exist there.
---@param root string
---@param path string relative to the root
---@param rev? string
---@return gg.Task resolves with string
function M.file(root, path, rev)
  local err = common.first(common.check_root(root), common.check_paths({ path }), common.check_name("rev", rev, true))
  if err then
    return task.failed(err)
  end
  local object = (rev or "") .. ":" .. path:gsub("^%./", "")
  return common.git(root, { "cat-file", "blob", object }, nil, function(res)
    return res.stdout
  end)
end

return M
