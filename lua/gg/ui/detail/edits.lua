--- The pure side of editing: what a choice changes, dates typed into a
--- field, task toggles, branch names and which actions apply. Pure.
local M = {}

--- What a set of names changes: the added and the removed ones
--- (case-insensitive, original spelling kept).
---@param old string[]
---@param new string[]
---@return string[] added
---@return string[] removed
function M.diff(old, new)
  local function set(list)
    local s = {}
    for _, v in ipairs(list) do
      s[v:lower()] = true
    end
    return s
  end
  local o, n = set(old), set(new)
  local added, removed = {}, {}
  for _, v in ipairs(new) do
    if not o[v:lower()] then
      table.insert(added, v)
    end
  end
  for _, v in ipairs(old) do
    if not n[v:lower()] then
      table.insert(removed, v)
    end
  end
  return added, removed
end

--- Toggle the task on source line `lnum` (`- [ ]` <-> `- [x]`) of `src`.
---@param src string
---@param lnum integer 1-based
---@return string|nil new source, nil when that line is no task
---@return boolean|nil done the task's new state
function M.toggle_task(src, lnum)
  local lines = vim.split(src:gsub("\r", ""), "\n", { plain = true })
  local l = lines[lnum]
  if not l then
    return nil
  end
  local pre, mark, post = l:match("^(%s*[-*+] %[)([ xX])(%].*)$")
  if not pre then
    return nil
  end
  local done = mark == " "
  lines[lnum] = pre .. (done and "x" or " ") .. post
  return table.concat(lines, "\n"), done
end

--- The default branch name for an issue: "<iid>-<slug of the title>",
--- lower case, at most 50 characters.
---@param iid integer
---@param title string|nil
---@return string
function M.branch_name(iid, title)
  local slug = tostring(title or ""):lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  local name = tostring(iid) .. (slug ~= "" and ("-" .. slug) or "")
  if #name > 50 then
    name = name:sub(1, 50):gsub("%-+$", "")
  end
  return name
end

--- A date typed into a field: "" clears it (false), "YYYY-MM-DD" sets it.
---@param text string
---@return string|false|nil date nil when the text is no date
function M.date(text)
  local t = vim.trim(text or "")
  if t == "" then
    return false
  end
  local y, m, d = t:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not y then
    return nil
  end
  m, d = tonumber(m), tonumber(d)
  if m < 1 or m > 12 or d < 1 or d > 31 then
    return nil
  end
  return t
end

--- The usernames to complete after "@" in a comment: the author, the
--- assignees and everyone who commented, each once, in that order.
---@param item { author?: gg.User, assignees?: gg.User[] }
---@param discussions? gg.Discussion[]
---@return gg.ui.Candidate[]
function M.mentions(item, discussions)
  local out, seen = {}, {}
  local function add(u)
    if u and u.username and not seen[u.username] then
      seen[u.username] = true
      table.insert(out, { word = u.username, menu = u.name })
    end
  end
  add(item.author)
  for _, u in ipairs(item.assignees or {}) do
    add(u)
  end
  for _, d in ipairs(discussions or {}) do
    for _, n in ipairs(d.notes or {}) do
      if not n.system then
        add(n.author)
      end
    end
  end
  return out
end

--- Who may change what on an item: `open` (the item can still change) and
--- which actions the `A` menu offers.
---@param kind "issue"|"milestone"|"merge_request"
---@param item table
---@return { open: boolean, actions: string[] }
function M.actions(kind, item)
  local state = item.state
  if kind == "issue" then
    local open = state ~= "closed"
    return { open = open, actions = { open and "close" or "reopen" } }
  elseif kind == "milestone" then
    local open = state ~= "closed"
    return { open = open, actions = { open and "close" or "activate" } }
  end
  local open = state == "opened" or state == "locked"
  local actions = {}
  if open then
    table.insert(actions, item.approved_by_me and "unapprove" or "approve")
    if not item.draft then
      table.insert(actions, "merge")
    end
    table.insert(actions, item.draft and "ready" or "draft")
    table.insert(actions, "close")
  elseif state == "closed" then
    table.insert(actions, "reopen")
  end
  return { open = open, actions = actions }
end

return M
