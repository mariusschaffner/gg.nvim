--- The git repositories below a folder, found asynchronously (`vim.uv`). A
--- repository is a folder with a `.git` in it (a file in a worktree); nothing
--- is looked for inside one. Hidden folders are skipped.
local task = require("gg.gitlab").task
local uv = vim.uv

local M = {}

--- How deep to look: `<folder>/<group>/<subgroup>/<subgroup>/<project>`.
M.DEPTH = 5
--- The most folders one scan reads (Neovim opened in the home directory).
M.MAX_DIRS = 3000
--- Folders read at a time.
M.CONCURRENCY = 16

local SKIP = { node_modules = true }

---@class gg.ui.dashboard.Scan
---@field repos string[] their paths, sorted
---@field truncated boolean there were more folders than `MAX_DIRS`

--- `path` as the scan writes it: `~` expanded, forward slashes, no slash at
--- the end.
---@param path string
---@return string
function M.normalize(path)
  return vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(path), ":p")):gsub("(.)/$", "%1")
end

--- Find the repositories in `dirs` and below. A folder that does not exist
--- has none; one that is a repository itself is its only one.
---@param dirs string[] normalized paths
---@param opts? { depth?: integer, max_dirs?: integer }
---@return gg.Task resolves with gg.ui.dashboard.Scan
function M.find(dirs, opts)
  local depth = opts and opts.depth or M.DEPTH
  local max = opts and opts.max_dirs or M.MAX_DIRS
  return task.new(function(resolve, _, on_cancel)
    local waiting, repos, seen = {}, {}, {}
    local running, read, stopped, truncated = 0, 0, false, false
    on_cancel(function()
      stopped = true
    end)
    local pump

    local function add(path, level, leaf)
      table.insert(waiting, { path = path, level = level, leaf = leaf })
    end

    local function finish()
      running = running - 1
      if not stopped then
        pump()
      end
    end

    -- a link is followed to see whether it is a repository, never deeper: it
    -- may lead back up
    local function look(dir)
      uv.fs_scandir(dir.path, function(err, handle)
        if err or not handle then
          return finish()
        end
        local subs, repo = {}, false
        while true do
          local name, kind = uv.fs_scandir_next(handle)
          if not name then
            break
          end
          if name == ".git" then
            repo = true
            break
          elseif name:sub(1, 1) ~= "." and not SKIP[name] and (kind == "directory" or kind == "link" or kind == nil or kind == "unknown") then
            table.insert(subs, { name = name, link = kind ~= "directory" })
          end
        end
        if repo then
          if not seen[dir.path] then
            seen[dir.path] = true
            table.insert(repos, dir.path)
          end
        elseif dir.level < depth and not dir.leaf then
          for _, s in ipairs(subs) do
            add((dir.path == "/" and "" or dir.path) .. "/" .. s.name, dir.level + 1, s.link)
          end
        end
        finish()
      end)
    end

    pump = function()
      while running < M.CONCURRENCY and #waiting > 0 do
        if read >= max then
          truncated, waiting = true, {}
          break
        end
        read = read + 1
        running = running + 1
        look(table.remove(waiting, 1))
      end
      if running == 0 and #waiting == 0 then
        stopped = true
        table.sort(repos)
        vim.schedule(function()
          resolve({ repos = repos, truncated = truncated })
        end)
      end
    end

    for _, d in ipairs(dirs) do
      add(d, 0)
    end
    pump()
  end)
end

return M
