--- Patches that stage, unstage or discard parts of a file (pure).
---
--- A patch is built from one file of a diff (`gg.DiffSection`) and the hunks,
--- or the lines of hunks, that are selected. The rest of the diff is left out
--- so that applying the patch changes only the selection:
---
---   * forward (stage: worktree diff applied to the index): an unselected
---     added line is dropped and an unselected deleted line becomes context.
---   * reverse (unstage: index diff applied to the index with `-R`; discard:
---     worktree diff applied to the working tree with `-R`): an unselected
---     added line becomes context and an unselected deleted line is dropped.
---
--- Line counts are recomputed, and the start lines follow the side the patch
--- is applied to.
local M = {}

---@class gg.git.PatchPart
---@field hunk gg.DiffHunk
---@field first integer|nil first selected index into `hunk.lines` (default 1)
---@field last integer|nil last selected index (default the hunk's last line)

-- C-style quoting git uses for paths with special characters
local function quote(path)
  if not path:find('[%c"\\]') then
    return path
  end
  local esc = { ["\n"] = "\\n", ["\t"] = "\\t", ['"'] = '\\"', ["\\"] = "\\\\" }
  return '"' .. path:gsub('[%c"\\]', function(c)
    return esc[c] or ("\\%03o"):format(c:byte())
  end) .. '"'
end

local function side(prefix, path)
  if not path then
    return "/dev/null"
  end
  local q = quote(path)
  if q:sub(1, 1) == '"' then
    return '"' .. prefix .. q:sub(2)
  end
  return prefix .. q
end

local function start_of(other_start, other_count, count, delta)
  local s = other_start + delta
  if other_count == 0 then
    s = s + 1
  end
  if count == 0 then
    s = s - 1
  end
  return math.max(s, 0)
end

-- the body of one hunk; nil when it selects no change
local function hunk_body(part, reverse)
  local h = part.hunk
  local first, last = part.first or 1, part.last or #h.lines
  local out = {}
  local old, new, changes, all = 0, 0, 0, true
  local function emit(marker, line)
    table.insert(out, marker .. line.text)
    if line.no_newline then
      table.insert(out, "\\ No newline at end of file")
    end
  end
  for i, line in ipairs(h.lines) do
    local sel = i >= first and i <= last
    if line.kind == "context" then
      emit(" ", line)
      old, new = old + 1, new + 1
    elseif sel then
      emit(line.kind == "add" and "+" or "-", line)
      changes = changes + 1
      if line.kind == "add" then
        new = new + 1
      else
        old = old + 1
      end
    else
      all = false
      if (line.kind == "add") == (reverse == true) then
        emit(" ", line)
        old, new = old + 1, new + 1
      end
    end
  end
  if changes == 0 then
    return nil
  end
  return { lines = out, old = old, new = new, all = all }
end

--- The patch for the selected parts of one file, or nil when they select no
--- added or deleted line.
---@param section gg.DiffSection the file (paths, status, modes)
---@param parts gg.git.PatchPart[] in file order
---@param reverse? boolean build for `git apply -R` (unstage, discard)
---@return string|nil
function M.build(section, parts, reverse)
  local bodies, all = {}, true
  for _, part in ipairs(parts) do
    local b = hunk_body(part, reverse)
    if b then
      b.hunk = part.hunk
      table.insert(bodies, b)
      all = all and b.all
    end
  end
  if #bodies == 0 then
    return nil
  end
  local path = section.new_path or section.old_path
  -- whether the patch creates or deletes the file (see the module comment)
  local creates = section.status == "A" and (not reverse or all)
  local deletes = section.status == "D" and (reverse or all)
  local out = { ("diff --git %s %s"):format(side("a/", path), side("b/", path)) }
  if creates then
    table.insert(out, "new file mode " .. (section.new_mode or "100644"))
  elseif deletes then
    table.insert(out, "deleted file mode " .. (section.old_mode or "100644"))
  end
  table.insert(out, "--- " .. side("a/", not creates and path or nil))
  table.insert(out, "+++ " .. side("b/", not deletes and path or nil))
  local delta = 0
  for _, b in ipairs(bodies) do
    local h = b.hunk
    -- the side the patch is applied to keeps its start; the other follows
    local os, ns
    if reverse then
      ns = h.new_start
      os = start_of(ns, b.new, b.old, -delta)
    else
      os = h.old_start
      ns = start_of(os, b.old, b.new, delta)
    end
    table.insert(out, ("@@ -%d,%d +%d,%d @@"):format(os, b.old, ns, b.new))
    vim.list_extend(out, b.lines)
    delta = delta + (b.new - b.old)
  end
  return table.concat(out, "\n") .. "\n"
end

return M
