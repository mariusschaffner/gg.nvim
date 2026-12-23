--- Completion matching (mentions in a comment). Pure.
local M = {}

---@class gg.ui.Candidate
---@field word string inserted
---@field menu? string shown beside it (e.g. the user's name)

--- The candidates matching `query`: prefixes first, then substrings
--- (case-insensitive), at most `max`; `exclude` drops some by their word.
---@param query string
---@param candidates gg.ui.Candidate[]
---@param exclude? string[]
---@param max? integer default 50
---@return gg.ui.Candidate[]
function M.match(query, candidates, exclude, max)
  local q = query:lower()
  local skip = {}
  for _, v in ipairs(exclude or {}) do
    skip[v:lower()] = true
  end
  local pre, sub = {}, {}
  for _, c in ipairs(candidates) do
    local w = c.word:lower()
    local m = (c.menu or ""):lower()
    if not skip[w] then
      if q == "" or vim.startswith(w, q) then
        table.insert(pre, c)
      elseif w:find(q, 1, true) or m:find(q, 1, true) then
        table.insert(sub, c)
      end
    end
  end
  local out = vim.list_extend(pre, sub)
  return vim.list_slice(out, 1, max or 50)
end

return M
