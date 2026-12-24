--- Treesitter's colours of a text, by line. Pure (it parses strings, never
--- a buffer).
local M = {}

M.MAX_LINES = 5000 -- longer texts are not parsed

---@alias gg.ui.diff.Capture { [1]: integer, [2]: integer, [3]: string } 0-based start, exclusive end (bytes), highlight group

--- The language of a file, nil without a parser or highlights for it.
---@param path string
---@return string|nil
function M.lang(path)
  local ft = vim.filetype.match({ filename = path })
  local lang = ft and vim.treesitter.language.get_lang(ft) or nil
  if not lang then
    return nil
  end
  local ok, query = pcall(vim.treesitter.query.get, lang, "highlights")
  return ok and query and lang or nil
end

local SKIP = { spell = true, nospell = true, conceal = true }

---@class gg.ui.diff.Syntax a text parsed for its colours
---@field lang string
---@field lines string[]
---@field src string
---@field root TSNode

--- Parse a text. Nil when it is too long or cannot be parsed.
---@param lines string[]
---@param lang string
---@return gg.ui.diff.Syntax|nil
function M.parse(lines, lang)
  if #lines == 0 or #lines > M.MAX_LINES then
    return nil
  end
  local src = table.concat(lines, "\n")
  local ok, trees = pcall(function()
    return vim.treesitter.get_string_parser(src, lang):parse()
  end)
  if not ok or not trees or not trees[1] then
    return nil
  end
  return { lang = lang, lines = lines, src = src, root = trees[1]:root() }
end

-- line numbers in ascending order as { first, last } runs
local function runs(nums)
  local out = {}
  for _, n in ipairs(nums) do
    local run = out[#out]
    if run and n == run[2] + 1 then
      run[2] = n
    else
      table.insert(out, { n, n })
    end
  end
  return out
end

--- The highlights of some lines of a parsed text, each line's in the order
--- they are laid over each other. (Only of those: asking for a whole file
--- is what takes long, not parsing it.)
---@param text gg.ui.diff.Syntax
---@param nums integer[] line numbers, ascending
---@return table<integer, gg.ui.diff.Capture[]>
function M.captures(text, nums)
  local out = {}
  pcall(function()
    local query = assert(vim.treesitter.query.get(text.lang, "highlights"))
    for _, run in ipairs(runs(nums)) do
      for id, node in query:iter_captures(text.root, text.src, run[1] - 1, run[2]) do
        local name = query.captures[id]
        if name:sub(1, 1) ~= "_" and not SKIP[name] then
          local sr, sc, er, ec = node:range()
          for r = math.max(sr, run[1] - 1), math.min(er, run[2] - 1, #text.lines - 1) do
            local from = r == sr and sc or 0
            local to = r == er and ec or #text.lines[r + 1]
            if to > from then
              out[r + 1] = out[r + 1] or {}
              table.insert(out[r + 1], { from, to, "@" .. name .. "." .. text.lang })
            end
          end
        end
      end
    end
  end)
  return out
end

return M
