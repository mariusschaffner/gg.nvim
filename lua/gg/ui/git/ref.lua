--- Picking a branch or a tag from a list, for the keys that need one
--- ("rebase onto…", "compare with…").
local act = require("gg.ui.git.act")
local confirm = require("gg.ui.components.confirm")
local git = require("gg.git")

local M = {}

--- Offer the branches, remote branches and tags of `root`.
---@param scope gg.ui.Scope the screen that asks
---@param root string
---@param prompt string
---@param skip fun(ref: gg.git.Ref): boolean leave this one out
---@param cb fun(name: string)
function M.pick(scope, root, prompt, skip, cb)
  scope:run("refs", git.refs.list(root), function(refs, err)
    if err then
      return act.refuse(act.failure("Reading the branches", err))
    end
    local names = {}
    for _, r in ipairs(refs) do
      if not skip(r) then
        table.insert(names, r.name)
      end
    end
    if #names == 0 then
      return act.refuse("No other branch or tag")
    end
    confirm.select(names, { prompt = prompt }, scope:guard(function(name)
      if name then
        cb(name)
      end
    end))
  end)
end

return M
