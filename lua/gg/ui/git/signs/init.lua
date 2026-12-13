--- Git signs in the sign column of every file in a repository, like
--- gitsigns (|gg-ui-git-signs|): the unstaged changes (the buffer against
--- the index) and, dimmer, the staged ones (the index against HEAD), which
--- go away when they are committed. A file git does not track shows every
--- line as added; an ignored one shows nothing.
---
--- `plugin/gg.lua` attaches every file buffer when it is read or written.
--- The file's index and HEAD versions are read once (`gg.git.show.file`)
--- and again when the repository's git directory changes (a stage, a
--- commit, a checkout: a watcher on it) or Neovim gets the focus; while
--- the buffer is edited the signs are worked out again in memory, no git
--- runs. Options: `signs` in `require("gg.ui").setup()`.
local git = require("gg.git")
local highlights = require("gg.ui.highlights")
local model = require("gg.ui.git.signs.model")

local M = {}

M.DEBOUNCE_MS = 100 -- after an edit, before the signs are worked out again
M.WATCH_DEBOUNCE_MS = 200 -- after a change in the git directory, before the files are read again

local ns = vim.api.nvim_create_namespace("gg.ui.git.signs")

local HL = {
  add = "GitlabGitSignAdd",
  change = "GitlabGitSignChange",
  delete = "GitlabGitSignDelete",
  topdelete = "GitlabGitSignTopDelete",
  changedelete = "GitlabGitSignChangeDelete",
  untracked = "GitlabGitSignUntracked",
}
local STAGED_HL = {}
for kind, group in pairs(HL) do
  STAGED_HL[kind] = group:gsub("^GitlabGitSign", "GitlabGitSignStaged")
end

---@class gg.ui.git.SignsBuffer
---@field root string
---@field path string relative to the root
---@field state "loading"|"tracked"|"untracked"|"off"
---@field index? string the index version, normalized
---@field staged gg.ui.git.SignHunk[] HEAD -> index
---@field gen integer bumped on every read, so older reads are dropped
---@field timer? uv.uv_timer_t
---@field task? gg.Task the read in progress

---@type table<integer, gg.ui.git.SignsBuffer>
local buffers = {}
-- repository roots by directory (false: not in a repository)
---@type table<string, string|false>
local roots = {}
-- one watcher per repository with attached buffers
---@type table<string, { handle?: uv.uv_fs_event_t, timer?: uv.uv_timer_t }>
local repos = {}
---@type gg.ui.SignsConfig|nil
local opts
local group

local function options()
  if not opts then
    opts = require("gg.ui.config").get().signs
  end
  return opts
end

local function close_handle(h)
  if h and not h:is_closing() then
    h:stop()
    h:close()
  end
end

--- True for a buffer that can have signs: a file on disk, shown as text.
---@param buf integer
---@return string|nil path the file's real path
local function file_of(buf)
  if not vim.api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" or vim.bo[buf].binary then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(buf)
  -- `fugitive://`, `oil://`, ...: not a file
  if name == "" or name:match("^%a[%w+.-]*://") then
    return nil
  end
  local real = vim.uv.fs_realpath(name)
  local stat = real and vim.uv.fs_stat(real)
  if not stat or stat.type ~= "file" then
    return nil
  end
  return vim.fs.normalize(real)
end

-- the buffer's text options that change what its lines look like
local function text_opts(buf)
  return { dos = vim.bo[buf].fileformat == "dos", bomb = vim.bo[buf].bomb }
end

--- Draw buffer `buf`'s signs from what is known.
---@param buf integer
function M.render(buf)
  local b = buffers[buf]
  if not b or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local o = options()
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local n = vim.api.nvim_buf_line_count(buf)
  if n > o.max_lines then
    return
  end
  local unstaged, staged = {}, {}
  if b.state == "untracked" then
    if o.untracked then
      unstaged = model.untracked(n)
    end
  elseif b.state == "tracked" then
    local hunks = model.hunks(b.index, model.join(vim.api.nvim_buf_get_lines(buf, 0, -1, false)))
    unstaged = model.place(hunks)
    if o.staged then
      staged = model.staged(b.staged, hunks, unstaged)
    end
  end
  local function put(signs, texts, groups)
    for line, kind in pairs(signs) do
      if line <= n then
        pcall(vim.api.nvim_buf_set_extmark, buf, ns, line - 1, 0, {
          sign_text = texts[kind],
          sign_hl_group = groups[kind],
          priority = o.priority,
        })
      end
    end
  end
  put(staged, o.staged_text, STAGED_HL)
  put(unstaged, o.text, HL)
end

local function schedule_render(buf)
  local b = buffers[buf]
  if not b then
    return
  end
  b.timer = b.timer or vim.uv.new_timer()
  b.timer:start(M.DEBOUNCE_MS, 0, vim.schedule_wrap(function()
    M.render(buf)
  end))
end

--- Read buffer `buf`'s index and HEAD versions again, then draw.
---@param buf integer
---@return gg.Task|nil
function M.refresh(buf)
  local b = buffers[buf]
  if not b then
    return nil
  end
  b.gen = b.gen + 1
  local gen = b.gen
  if b.task then
    b.task:cancel()
  end
  local tx = text_opts(buf)
  b.task = git.task.run(function()
    local index, err = git.show.file(b.root, b.path):await()
    local state, staged = "off", {}
    if index then
      index = model.normalize(index, tx)
      if not model.binary(index) then
        state = "tracked"
        if options().staged then
          local head, herr = git.show.file(b.root, b.path, "HEAD"):await()
          -- not in HEAD (a new file, or no commit yet): every line staged as added
          if head or (herr and herr.kind == "not_found") then
            staged = model.hunks(model.normalize(head or "", tx), index)
          end
        end
      end
    elseif err and err.kind == "not_found" then
      local ignored = git.status.ignored(b.root, { b.path }):await()
      if ignored and #ignored == 0 then
        state = "untracked"
      end
    end
    return { state = state, index = index, staged = staged }
  end)
  b.task:on_done(function(res)
    local cur = buffers[buf]
    if cur ~= b or cur.gen ~= gen or not res then
      return
    end
    b.task = nil
    b.state, b.index, b.staged = res.state, res.index, res.staged
    M.render(buf)
  end)
  return b.task
end

-- watch the repository's git directory: the index, HEAD and the refs
-- next to it change on a stage, a commit, a checkout or a reset
local function watch(root)
  if repos[root] then
    return
  end
  local r = {}
  repos[root] = r
  git.repo.git_dir(root):on_done(function(dir)
    if repos[root] ~= r or not dir then
      return
    end
    local handle = vim.uv.new_fs_event()
    if not handle then
      return
    end
    r.handle, r.timer = handle, vim.uv.new_timer()
    local ok = handle:start(dir, {}, function(_, name)
      -- a lock file comes and goes around every write; the rename after it counts
      if name and name:match("%.lock$") then
        return
      end
      if r.timer and not r.timer:is_closing() then
        r.timer:start(M.WATCH_DEBOUNCE_MS, 0, vim.schedule_wrap(function()
          M.refresh_repo(root)
        end))
      end
    end)
    if not ok then
      close_handle(handle)
      close_handle(r.timer)
      r.handle, r.timer = nil, nil
    end
  end)
end

local function unwatch_unused()
  local used = {}
  for _, b in pairs(buffers) do
    used[b.root] = true
  end
  for root, r in pairs(repos) do
    if not used[root] then
      close_handle(r.handle)
      close_handle(r.timer)
      repos[root] = nil
    end
  end
end

--- Read every attached buffer of repository `root` again.
---@param root string
function M.refresh_repo(root)
  for buf, b in pairs(buffers) do
    if b.root == root then
      M.refresh(buf)
    end
  end
end

--- Read every attached buffer again.
function M.refresh_all()
  for buf in pairs(buffers) do
    M.refresh(buf)
  end
end

local function setup_autocmds()
  if group then
    return
  end
  -- the groups once (again on every ColorScheme, see gg.ui.highlights)
  highlights.setup()
  group = vim.api.nvim_create_augroup("gg.ui.git.signs.attached", { clear = true })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      M.refresh_all()
    end,
  })
end

--- Stop showing signs in buffer `buf`.
---@param buf integer
function M.detach(buf)
  local b = buffers[buf]
  if not b then
    return
  end
  buffers[buf] = nil
  if b.task then
    b.task:cancel()
  end
  close_handle(b.timer)
  if vim.api.nvim_buf_is_valid(buf) then
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  end
  unwatch_unused()
end

--- Show signs in buffer `buf` when it is a file in a git repository (and
--- the signs are on). Nothing happens for other buffers; an attached
--- buffer is read again.
---@param buf? integer default: the current buffer
---@return gg.Task|nil
function M.attach(buf)
  buf = (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  if not options().enabled then
    return nil
  end
  local file = file_of(buf)
  local b = buffers[buf]
  if b then
    -- renamed: attach afresh
    if file and file == vim.fs.joinpath(b.root, b.path) then
      return M.refresh(buf)
    end
    M.detach(buf)
  end
  if not file then
    return nil
  end
  local dir = vim.fs.dirname(file)
  return git.task.run(function()
    local root = roots[dir]
    if root == nil then
      local found = git.repo.root(dir):await()
      root = found and vim.fs.normalize(vim.uv.fs_realpath(found) or found) or false
      roots[dir] = root
    end
    return root
  end):on_done(function(root)
    if not root or buffers[buf] or not vim.api.nvim_buf_is_valid(buf) or file_of(buf) ~= file then
      return
    end
    if file:sub(1, #root + 1) ~= root .. "/" then
      return
    end
    setup_autocmds()
    buffers[buf] = { root = root, path = file:sub(#root + 2), state = "loading", staged = {}, gen = 0 }
    vim.api.nvim_buf_attach(buf, false, {
      on_lines = function()
        if not buffers[buf] then
          return true -- detached: stop listening
        end
        schedule_render(buf)
      end,
      on_reload = function()
        schedule_render(buf)
      end,
      on_detach = function()
        M.detach(buf)
      end,
    })
    vim.api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
      group = group,
      buffer = buf,
      once = true,
      callback = function()
        M.detach(buf)
      end,
    })
    watch(root)
    M.refresh(buf)
  end)
end

--- Attach every loaded buffer.
function M.attach_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      M.attach(buf)
    end
  end
end

--- Detach every buffer.
function M.detach_all()
  for buf in pairs(buffers) do
    M.detach(buf)
  end
end

--- Take the `signs` options again (after `require("gg.ui").setup()`):
--- turned off, every buffer is cleared; on, every buffer is attached and
--- drawn again.
function M.reconfigure()
  opts = nil
  if not options().enabled then
    M.detach_all()
    return
  end
  highlights.setup()
  M.attach_all()
end

--- The buffer's state (tests and `:checkhealth`).
---@param buf integer
---@return gg.ui.git.SignsBuffer|nil
function M.state(buf)
  return buffers[buf]
end

--- The signs drawn in `buf`: { line, text, group } sorted by line (tests).
---@param buf integer
---@return { [1]: integer, [2]: string, [3]: string }[]
function M.placed(buf)
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    table.insert(out, { m[2] + 1, vim.trim(m[4].sign_text or ""), m[4].sign_hl_group })
  end
  table.sort(out, function(a, b)
    return a[1] < b[1]
  end)
  return out
end

return M
