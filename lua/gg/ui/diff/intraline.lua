--- What changed inside a changed line: which removed line an added line
--- replaced, and the words that differ between the two. Pure.
---
--- In a run of removed lines followed by added lines, each removed line is
--- paired with the added line most like it, in order (`M.pair`); what is
--- left between two such pairs is paired by position. A pair is compared
--- word by word, never by character: `get_user` that became `fetch_member`
--- is one mark, not the letters the two do not share. Lines that have
--- little in common get no marks (the whole line is tinted already).
local M = {}

M.MAX_BYTES = 2000 -- longer lines are not compared
M.MAX_CHANGED = 0.7 -- more than this share of both lines differs: no marks
M.MIN_SIMILAR = 0.4 -- lines less alike than this are paired by position only
M.MAX_COMPARED = 10000 -- a run with more (removed x added) lines is paired by position

---@alias gg.ui.ByteRange { [1]: integer, [2]: integer } 0-based start, exclusive end

local WORD, SPACE, OTHER = 1, 2, 3

-- `s` in tokens: a word (letters, digits, `_`, two-byte characters such as
-- `é`), a run of blanks, an operator (`==`, `->`), or one other character.
-- The kind of each, and the byte offset each one starts at
local function tokens(s)
  local list, kinds, starts = {}, {}, {}
  local at = 1
  while at <= #s do
    local kind = WORD
    local tok = s:match("^[%w_\128-\191\194-\223]+", at)
    if not tok then
      kind, tok = SPACE, s:match("^%s+", at)
    end
    if not tok then
      kind, tok = OTHER, s:match("^[=~!<>&|+*/%%^:?-]+", at) or s:match("^[\224-\244][\128-\191]*", at) or s:sub(at, at)
    end
    table.insert(list, tok)
    table.insert(kinds, kind)
    table.insert(starts, at - 1)
    at = at + #tok
  end
  starts[#list + 1] = #s
  return list, kinds, starts
end

local function as_lines(list)
  local out = {}
  for i, tok in ipairs(list) do
    -- one token per line; a line break cannot be in one of them
    out[i] = (tok:gsub("\n", " "))
  end
  return table.concat(out, "\n") .. "\n"
end

-- the bytes of the tokens `kind` accepts, all of them and the changed ones
local function weigh(list, kinds, changed, counts)
  local all, diff = 0, 0
  for i, tok in ipairs(list) do
    if counts(kinds[i]) then
      all = all + #tok
      diff = diff + (changed[i] and #tok or 0)
    end
  end
  return all, diff
end

local function is_word(kind)
  return kind == WORD
end

local function not_blank(kind)
  return kind ~= SPACE
end

-- the changed tokens as byte ranges; two with a single blank or
-- punctuation token between them are one
local function to_ranges(kinds, starts, changed)
  local out = {}
  local last -- the last changed token
  for i = 1, #kinds do
    if changed[i] then
      local range = out[#out]
      if range and (last == i - 1 or (last == i - 2 and kinds[i - 1] ~= WORD)) then
        range[2] = starts[i + 1]
      else
        table.insert(out, { starts[i], starts[i + 1] })
      end
      last = i
    end
  end
  return out
end

--- The byte ranges that differ between `old` and `new`, or nil when the
--- lines are equal, too long or too different to mark.
---@param old string
---@param new string
---@return gg.ui.ByteRange[]|nil old_ranges
---@return gg.ui.ByteRange[]|nil new_ranges
function M.ranges(old, new)
  if old == new or old == "" or new == "" or #old > M.MAX_BYTES or #new > M.MAX_BYTES then
    return nil, nil
  end
  local a, a_kinds, a_starts = tokens(old)
  local b, b_kinds, b_starts = tokens(new)
  local hunks = vim.diff(as_lines(a), as_lines(b), { result_type = "indices", algorithm = "myers" })
  ---@cast hunks integer[][]
  local a_changed, b_changed = {}, {}
  for _, h in ipairs(hunks) do
    local i, j = h[1], h[3]
    if h[2] == 1 and h[4] == 1 and a_kinds[i] == SPACE and b_kinds[j] == SPACE then
      -- blanks that grew or shrank: only the difference is marked
      local same = 0
      while same < math.min(#a[i], #b[j]) and a[i]:byte(same + 1) == b[j]:byte(same + 1) do
        same = same + 1
      end
      a_changed[i], b_changed[j] = same < #a[i], same < #b[j]
      a_starts[i], b_starts[j] = a_starts[i] + same, b_starts[j] + same
    else
      for k = i, i + h[2] - 1 do
        a_changed[k] = true
      end
      for k = j, j + h[4] - 1 do
        b_changed[k] = true
      end
    end
  end
  -- how much is left of each line: its words, or without any the rest
  local a_all, a_diff = weigh(a, a_kinds, a_changed, is_word)
  local b_all, b_diff = weigh(b, b_kinds, b_changed, is_word)
  if a_all == 0 or b_all == 0 then
    a_all, a_diff = weigh(a, a_kinds, a_changed, not_blank)
    b_all, b_diff = weigh(b, b_kinds, b_changed, not_blank)
  end
  if a_diff > M.MAX_CHANGED * a_all and b_diff > M.MAX_CHANGED * b_all then
    return nil, nil
  end
  return to_ranges(a_kinds, a_starts, a_changed), to_ranges(b_kinds, b_starts, b_changed)
end

-- what a line is compared by: its words (how often each), their bytes
local function bag(s)
  local out = { text = vim.trim(s), words = {}, size = 0 }
  if #s <= M.MAX_BYTES then
    for word in s:gmatch("[%w_\128-\255]+") do
      out.words[word] = (out.words[word] or 0) + 1
      out.size = out.size + #word
    end
  end
  return out
end

-- how alike two lines are: 0 (not enough to pair them) to 1
local function similarity(a, b)
  if a.text == b.text then
    -- a blank line or a bracket says little about where it belongs
    return a.size > 0 and 1 or 0.1
  end
  -- (the shorter line in full is not enough: no need to count)
  if 2 * math.min(a.size, b.size) < M.MIN_SIMILAR * (a.size + b.size) or a.size + b.size == 0 then
    return 0
  end
  local common = 0
  for word, n in pairs(a.words) do
    common = common + #word * math.min(n, b.words[word] or 0)
  end
  local share = 2 * common / (a.size + b.size)
  return share >= M.MIN_SIMILAR and share or 0
end

---@class gg.ui.diff.LinePair
---@field left? integer the removed line (nil: nothing there)
---@field right? integer the added line

--- Pair the removed lines of a run with the added ones, in order: the
--- pairing whose lines are most alike in total; the lines between two of
--- its pairs by position, the rest beside nothing.
---@param olds string[]
---@param news string[]
---@return gg.ui.diff.LinePair[]
function M.pair(olds, news)
  local n, m = #olds, #news
  local out = {}
  local i, j = 1, 1
  -- the lines before `to_i` / `to_j`, by position
  local function upto(to_i, to_j)
    while i < to_i or j < to_j do
      table.insert(out, { left = i < to_i and i or nil, right = j < to_j and j or nil })
      i, j = math.min(i + 1, to_i), math.min(j + 1, to_j)
    end
  end
  if n * m > 1 and n * m <= M.MAX_COMPARED then
    local a, b = vim.tbl_map(bag, olds), vim.tbl_map(bag, news)
    -- best[x][y]: the most the lines from x and y on can add up to
    local best, score = {}, {}
    best[n + 1] = {}
    for y = 1, m + 1 do
      best[n + 1][y] = 0
    end
    for x = n, 1, -1 do
      best[x], score[x] = { [m + 1] = 0 }, {}
      for y = m, 1, -1 do
        local s = similarity(a[x], b[y])
        score[x][y] = s
        best[x][y] = math.max(best[x + 1][y], best[x][y + 1], s > 0 and s + best[x + 1][y + 1] or 0)
      end
    end
    local x, y = 1, 1
    while x <= n and y <= m do
      if score[x][y] > 0 and best[x][y] == score[x][y] + best[x + 1][y + 1] then
        upto(x, y)
        table.insert(out, { left = x, right = y })
        x, y = x + 1, y + 1
        i, j = x, y
      elseif best[x][y] == best[x + 1][y] then
        x = x + 1
      else
        y = y + 1
      end
    end
  end
  upto(n + 1, m + 1)
  return out
end

--- The changed byte ranges of every line that has a counterpart, by its
--- index in `list`.
---@param list any[] the lines of a diff, in order
---@param kind_of fun(item: any): string "delete", "add" or anything else
---@param text_of fun(item: any): string
---@return table<integer, gg.ui.ByteRange[]>
function M.changed(list, kind_of, text_of)
  local out = {}
  local i, n = 1, #list
  local function run(kind)
    local first, texts = i, {}
    while i <= n and kind_of(list[i]) == kind do
      table.insert(texts, text_of(list[i]))
      i = i + 1
    end
    return first, texts
  end
  while i <= n do
    if kind_of(list[i]) == "delete" then
      local dels, olds = run("delete")
      local adds, news = run("add")
      for _, p in ipairs(M.pair(olds, news)) do
        if p.left and p.right then
          local old_ranges, new_ranges = M.ranges(olds[p.left], news[p.right])
          if old_ranges then
            out[dels + p.left - 1], out[adds + p.right - 1] = old_ranges, new_ranges
          end
        end
      end
    else
      i = i + 1
    end
  end
  return out
end

--- `changed` for the rows of a diff (`gg.ui.diff.Row`).
---@param rows gg.ui.diff.Row[]
---@return table<integer, gg.ui.ByteRange[]>
function M.rows(rows)
  return M.changed(rows, function(r)
    return r.kind == "line" and r.type or r.kind
  end, function(r)
    return (r.text:gsub("\r", ""))
  end)
end

return M
