--- Parse `git remote -v` (pure).
local M = {}

---@class gg.git.Remote
---@field name string
---@field fetch_url string|nil
---@field push_url string|nil

--- Parse the output, in the order git lists the remotes.
---@param text string
---@return gg.git.Remote[]
function M.parse(text)
  local out, by_name = {}, {}
  for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
    local name, url, which = line:match("^(%S+)\t(.-)%s+%((%a+)%)%s*$")
    if name then
      local r = by_name[name]
      if not r then
        r = { name = name }
        by_name[name] = r
        table.insert(out, r)
      end
      if which == "fetch" then
        r.fetch_url = url
      elseif which == "push" then
        r.push_url = url
      end
    end
  end
  return out
end

return M
