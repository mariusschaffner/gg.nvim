--- Unified diffs. Pure: shared by the GitLab layer (merge request diffs come
--- back per file) and the git layer (`git diff` prints many files at once).
local M = {}

---@class gg.DiffLine
---@field kind "context"|"add"|"delete"
---@field old_line integer|nil line number before the change (context, delete)
---@field new_line integer|nil line number after the change (context, add)
---@field text string the line without its diff marker
---@field no_newline boolean|nil the file does not end with a newline here

---@class gg.DiffHunk
---@field old_start integer
---@field old_count integer
---@field new_start integer
---@field new_count integer
---@field section string the text after the second `@@` (often a function name)
---@field header string the whole `@@ ... @@` line
---@field lines gg.DiffLine[]

---@class gg.DiffSection one file of a multi-file diff (`git diff`)
---@field old_path string
---@field new_path string
---@field status "A"|"M"|"D"|"R"|"C"|"T" added, modified, deleted, renamed, copied, type changed
---@field old_mode string|nil
---@field new_mode string|nil
---@field similarity integer|nil percent, for renames and copies
---@field binary boolean
---@field diff string the hunks (from the first `@@` line), "" when there are none
---@field additions integer
---@field deletions integer

--- Parse the unified diff text of one file into hunks with old and new line
--- numbers per line. Anything before the first hunk header is skipped.
---@param diff string|nil
---@return gg.DiffHunk[]
function M.parse(diff)
  local hunks = {}
  if type(diff) ~= "string" or diff == "" then
    return hunks
  end
  local hunk, old, new
  for raw in (diff:gsub("\r\n", "\n") .. "\n"):gmatch("([^\n]*)\n") do
    local os_, oc, ns, nc, section = raw:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@ ?(.*)$")
    if os_ then
      old, new = tonumber(os_), tonumber(ns)
      hunk = {
        old_start = old,
        old_count = oc == "" and 1 or tonumber(oc),
        new_start = new,
        new_count = nc == "" and 1 or tonumber(nc),
        section = section,
        header = raw,
        lines = {},
      }
      table.insert(hunks, hunk)
    elseif hunk then
      local c, text = raw:sub(1, 1), raw:sub(2)
      if c == "+" then
        table.insert(hunk.lines, { kind = "add", new_line = new, text = text })
        new = new + 1
      elseif c == "-" then
        table.insert(hunk.lines, { kind = "delete", old_line = old, text = text })
        old = old + 1
      elseif c == " " then
        table.insert(hunk.lines, { kind = "context", old_line = old, new_line = new, text = text })
        old, new = old + 1, new + 1
      elseif c == "\\" then
        local last = hunk.lines[#hunk.lines]
        if last then
          last.no_newline = true
        end
      end
    end
  end
  return hunks
end

--- Count added and removed lines of a unified diff body. Lines before the
--- first hunk header (`---`/`+++` file headers) are not counted.
---@param diff string
---@return integer additions
---@return integer deletions
function M.count_lines(diff)
  local add, del = 0, 0
  local in_hunk = false
  for line in (diff .. "\n"):gmatch("([^\n]*)\n") do
    if line:sub(1, 2) == "@@" then
      in_hunk = true
    elseif in_hunk then
      local c = line:sub(1, 1)
      if c == "+" then
        add = add + 1
      elseif c == "-" then
        del = del + 1
      end
    end
  end
  return add, del
end

local ESCAPES = { a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v", ['"'] = '"', ["\\"] = "\\" }

--- Undo git's C-style quoting of a path (`"a\tb"`); other text is returned
--- as it is.
---@param s string
---@return string
function M.unquote(s)
  if s:sub(1, 1) ~= '"' or s:sub(-1) ~= '"' or #s < 2 then
    return s
  end
  s = s:sub(2, -2)
  local out, i = {}, 1
  while i <= #s do
    local c = s:sub(i, i)
    if c == "\\" then
      local n = s:sub(i + 1, i + 1)
      local oct = s:match("^[0-7][0-7][0-7]", i + 1)
      if oct then
        table.insert(out, string.char(tonumber(oct, 8)))
        i = i + 4
      else
        table.insert(out, ESCAPES[n] or n)
        i = i + 2
      end
    else
      table.insert(out, c)
      i = i + 1
    end
  end
  return table.concat(out)
end

-- "a/x b/x" (both the same, unquoted, maybe with spaces) or quoted parts
local function header_paths(rest)
  if rest:sub(1, 1) == '"' then
    local a, b = rest:match('^(".-[^\\]") (.+)$')
    if a then
      return M.unquote(a):gsub("^a/", ""), M.unquote(b):gsub("^b/", "")
    end
  end
  local n = (#rest - 5) / 2
  if n >= 1 and n == math.floor(n) then
    local p = rest:sub(3, 2 + n)
    if rest:sub(1, 2) == "a/" and rest:sub(3 + n) == " b/" .. p then
      return p, p
    end
  end
  local a, b = rest:match("^a/(.-) b/(.+)$")
  return a or rest, b or rest
end

local function strip_side(path, side)
  path = M.unquote(path)
  if path == "/dev/null" then
    return nil
  end
  return (path:gsub("^" .. side .. "/", ""))
end

--- Split the output of `git diff` (any number of files, default `a/` and
--- `b/` prefixes) into one section per file.
---@param text string|nil
---@return gg.DiffSection[]
function M.split(text)
  local out = {}
  if type(text) ~= "string" or text == "" then
    return out
  end
  local cur, body
  local function finish()
    if cur then
      while body[#body] == "" do
        table.remove(body)
      end
      cur.diff = #body > 0 and (table.concat(body, "\n") .. "\n") or ""
      cur.additions, cur.deletions = M.count_lines(cur.diff)
      table.insert(out, cur)
    end
  end
  for line in (text:gsub("\r\n", "\n") .. "\n"):gmatch("([^\n]*)\n") do
    local rest = line:match("^diff %-%-git (.+)$")
    if rest then
      finish()
      local a, b = header_paths(rest)
      cur = { old_path = a, new_path = b, status = "M", binary = false, additions = 0, deletions = 0 }
      body = {}
    elseif cur and #body > 0 then
      table.insert(body, line)
    elseif cur then
      if line:sub(1, 2) == "@@" then
        table.insert(body, line)
      elseif line:match("^new file mode ") then
        cur.status, cur.new_mode = "A", line:match("^new file mode (%d+)")
      elseif line:match("^deleted file mode ") then
        cur.status, cur.old_mode = "D", line:match("^deleted file mode (%d+)")
      elseif line:match("^old mode ") then
        cur.old_mode = line:match("^old mode (%d+)")
      elseif line:match("^new mode ") then
        cur.new_mode = line:match("^new mode (%d+)")
        if cur.old_mode and cur.old_mode:sub(1, 2) ~= cur.new_mode:sub(1, 2) then
          cur.status = "T"
        end
      elseif line:match("^rename from ") then
        cur.status, cur.old_path = "R", M.unquote(line:sub(13))
      elseif line:match("^rename to ") then
        cur.new_path = M.unquote(line:sub(11))
      elseif line:match("^copy from ") then
        cur.status, cur.old_path = "C", M.unquote(line:sub(11))
      elseif line:match("^copy to ") then
        cur.new_path = M.unquote(line:sub(9))
      elseif line:match("^similarity index ") then
        cur.similarity = tonumber(line:match("(%d+)%%"))
      elseif line:match("^Binary files ") or line == "GIT binary patch" then
        cur.binary = true
      elseif line:match("^%-%-%- ") then
        cur.old_path = strip_side(line:sub(5), "a") or cur.old_path
      elseif line:match("^%+%+%+ ") then
        cur.new_path = strip_side(line:sub(5), "b") or cur.new_path
      end
    end
  end
  finish()
  return out
end

return M
