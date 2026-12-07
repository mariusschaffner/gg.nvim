--- Parse `git blame --porcelain` (pure).
local M = {}

---@class gg.git.BlameCommit
---@field sha string
---@field author gg.git.Person
---@field authored_at integer unix time
---@field author_tz string e.g. "+0100"
---@field committer gg.git.Person
---@field committed_at integer
---@field summary string the subject
---@field previous_sha string|nil the commit before this one changed the line
---@field previous_path string|nil the file's path in `previous_sha`
---@field filename string the file's path in this commit
---@field boundary boolean the commit is at the edge of the blamed range
---@field uncommitted boolean the line is not committed yet (all-zero sha)

---@class gg.git.BlameLine
---@field line integer line number in the blamed file
---@field orig_line integer line number in the commit's version of the file
---@field sha string
---@field text string

---@class gg.git.Blame
---@field lines gg.git.BlameLine[] in file order
---@field commits table<string, gg.git.BlameCommit> by sha

local function strip_mail(s)
  return (s or ""):gsub("^<", ""):gsub(">$", "")
end

--- Parse the output.
---@param text string
---@return gg.git.Blame
function M.parse(text)
  local lines, commits = {}, {}
  local cur, commit
  for _, line in ipairs(vim.split(text or "", "\n", { plain = true })) do
    if line:sub(1, 1) == "\t" then
      if cur then
        cur.text = line:sub(2)
        table.insert(lines, cur)
        cur = nil
      end
    else
      local sha, orig, final = line:match("^(%x+) (%d+) (%d+)")
      if sha and (#sha == 40 or #sha == 64) then
        cur = { sha = sha, orig_line = tonumber(orig), line = tonumber(final), text = "" }
        commit = commits[sha]
        if not commit then
          commit = {
            sha = sha,
            author = { name = "", email = "" },
            authored_at = 0,
            author_tz = "",
            committer = { name = "", email = "" },
            committed_at = 0,
            summary = "",
            filename = "",
            boundary = false,
            uncommitted = sha:match("^0+$") ~= nil,
          }
          commits[sha] = commit
        end
      elseif commit then
        local key, value = line:match("^(%S+) ?(.*)$")
        if key == "author" then
          commit.author.name = value
        elseif key == "author-mail" then
          commit.author.email = strip_mail(value)
        elseif key == "author-time" then
          commit.authored_at = tonumber(value) or 0
        elseif key == "author-tz" then
          commit.author_tz = value
        elseif key == "committer" then
          commit.committer.name = value
        elseif key == "committer-mail" then
          commit.committer.email = strip_mail(value)
        elseif key == "committer-time" then
          commit.committed_at = tonumber(value) or 0
        elseif key == "summary" then
          commit.summary = value
        elseif key == "previous" then
          local psha, ppath = value:match("^(%x+) (.*)$")
          commit.previous_sha, commit.previous_path = psha, ppath
        elseif key == "boundary" then
          commit.boundary = true
        elseif key == "filename" then
          commit.filename = value
        end
      end
    end
  end
  return { lines = lines, commits = commits }
end

return M
