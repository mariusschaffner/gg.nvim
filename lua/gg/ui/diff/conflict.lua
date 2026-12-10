--- The conflicts of a file, from its conflict markers, and what taking a
--- side makes of one. Pure.
---
---   <<<<<<< ours label          open    (7 or more `<`)
---   ours lines
---   ||||||| base label          base    (diff3 / zdiff3 only)
---   base lines
---   =======                     split
---   theirs lines
---   >>>>>>> theirs label        close
---
--- A region's markers all have the length of its opening marker, so markers
--- of another length inside it (a conflict of a recursive merge) are lines
--- of its parts. A carriage return at the end of a marker line is ignored.
--- A region without its closing marker is no region.
local M = {}

---@class gg.ui.diff.Region one conflict: line numbers are 1-based lines of the file
---@field first integer the opening marker's line
---@field last integer the closing marker's line
---@field base_at integer|nil the base marker's line
---@field split integer the `=======` line
---@field ours string[]
---@field base string[]|nil nil: the markers have no base part
---@field theirs string[]
---@field labels { ours: string, base: string|nil, theirs: string }

---@alias gg.ui.diff.Take "ours"|"theirs"|"both"|"both_theirs_first"|"none"|"base"

-- the marker's text after `n` repetitions of `ch`, or nil when the line is
-- not such a marker (exactly `n` chars, then the end or a space)
local function marker(line, ch, n)
  line = line:gsub("\r$", "")
  if #line < n or line:sub(1, n) ~= ch:rep(n) then
    return nil
  end
  local rest = line:sub(n + 1)
  if rest == "" then
    return ""
  end
  if rest:sub(1, 1) ~= " " then
    return nil
  end
  return rest:sub(2)
end

-- the length of an opening marker on `line` (7 or more `<`), else nil
local function opening(line)
  local run = line:match("^(<+)")
  if not run or #run < 7 then
    return nil
  end
  return marker(line, "<", #run) and #run or nil
end

--- The regions of a file, in order.
---@param lines string[]
---@return gg.ui.diff.Region[]
function M.regions(lines)
  local out = {}
  local i = 1
  while i <= #lines do
    local n = opening(lines[i])
    if not n then
      i = i + 1
    else
      local r = { first = i, ours = {}, theirs = {}, labels = { ours = marker(lines[i], "<", n) } }
      local part = "ours"
      local j = i + 1
      local closed = false
      while j <= #lines do
        local l = lines[j]
        local base_label = part == "ours" and marker(l, "|", n) or nil
        if base_label then
          r.base_at, r.base, r.labels.base, part = j, {}, base_label, "base"
        elseif part ~= "theirs" and marker(l, "=", n) == "" then
          r.split, part = j, "theirs"
        elseif part == "theirs" and marker(l, ">", n) then
          r.last, r.labels.theirs, closed = j, marker(l, ">", n), true
          break
        elseif opening(l) == n then
          -- a new opening marker before this one closed: this one is broken
          break
        else
          table.insert(r[part], l)
        end
        j = j + 1
      end
      if closed then
        table.insert(out, r)
        i = r.last + 1
      else
        -- no region here: go on after the opening marker
        i = i + 1
      end
    end
  end
  return out
end

--- The index of the region line `lnum` is in, else nil.
---@param regions gg.ui.diff.Region[]
---@param lnum integer
---@return integer|nil
function M.at(regions, lnum)
  for k, r in ipairs(regions) do
    if lnum >= r.first and lnum <= r.last then
      return k
    elseif r.first > lnum then
      return nil
    end
  end
  return nil
end

--- The index of the next region after line `lnum` (`dir` 1) or the one
--- before it (`dir` -1); nil when there is none that way.
---@param regions gg.ui.diff.Region[]
---@param lnum integer
---@param dir 1|-1
---@return integer|nil
function M.step(regions, lnum, dir)
  if dir > 0 then
    for k, r in ipairs(regions) do
      if r.first > lnum then
        return k
      end
    end
  else
    for k = #regions, 1, -1 do
      if regions[k].last < lnum then
        return k
      end
    end
  end
  return nil
end

--- The lines a region becomes when `how` is taken. Fails (nil and a reason)
--- for "base" when the markers have no base part.
---@param region gg.ui.diff.Region
---@param how gg.ui.diff.Take
---@return string[]|nil
---@return string|nil why
function M.take(region, how)
  local out = {}
  if how == "ours" then
    vim.list_extend(out, region.ours)
  elseif how == "theirs" then
    vim.list_extend(out, region.theirs)
  elseif how == "both" then
    vim.list_extend(out, region.ours)
    vim.list_extend(out, region.theirs)
  elseif how == "both_theirs_first" then
    vim.list_extend(out, region.theirs)
    vim.list_extend(out, region.ours)
  elseif how == "base" then
    if not region.base then
      return nil, "no base"
    end
    vim.list_extend(out, region.base)
  elseif how ~= "none" then
    return nil, "unknown"
  end
  return out
end

--- The file with every region replaced by one side's part ("ours",
--- "theirs" or "base"; a region without a base part becomes nothing for
--- "base"), and for each line of it the file's line it comes from.
---@param lines string[]
---@param regions gg.ui.diff.Region[]
---@param side "ours"|"theirs"|"base"
---@return string[] view
---@return integer[] from view line -> file line
function M.view(lines, regions, side)
  local view, from = {}, {}
  local i = 1
  local function keep(a, b)
    for l = a, b do
      table.insert(view, lines[l])
      table.insert(from, l)
    end
  end
  for _, r in ipairs(regions) do
    keep(i, r.first - 1)
    local start, part
    if side == "ours" then
      start, part = r.first + 1, r.ours
    elseif side == "theirs" then
      start, part = r.split + 1, r.theirs
    else
      start, part = (r.base_at or r.split) + 1, r.base or {}
    end
    for k, l in ipairs(part) do
      table.insert(view, l)
      table.insert(from, start + k - 1)
    end
    i = r.last + 1
  end
  keep(i, #lines)
  return view, from
end

return M
