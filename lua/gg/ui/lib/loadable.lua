--- One part of a view that loads on its own: loading, ready or failed. Pure.
local M = {}

---@class gg.ui.Loadable
---@field status "loading"|"ready"|"error"
---@field value? any
---@field error? string

--- Still on its way.
---@return gg.ui.Loadable
function M.loading()
  return { status = "loading" }
end

--- What a request answered; `map` picks the value out of the result.
---@param result any
---@param err gg.Error|nil
---@param map? fun(result: any): any
---@return gg.ui.Loadable
function M.of(result, err, map)
  if err then
    return { status = "error", error = err.message or tostring(err) }
  end
  if map then
    result = map(result)
  end
  return { status = "ready", value = result }
end

return M
