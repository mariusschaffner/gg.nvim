--- The local repository as a source of the diff viewer (`gg.ui.diff`): the
--- unstaged changes (untracked files included), the staged changes, a
--- commit, a stash, or two revisions.
---
--- Unstaged changes stage (`s`) or discard (`x`) a hunk, or the lines
--- selected in visual mode; staged changes unstage (`u`). `o` edits the
--- file. After a change the diff reloads and the screens below refresh.
local confirm = require("gg.ui.components.confirm")
local act = require("gg.ui.git.act")
local doc = require("gg.ui.lib.doc")
local format = require("gg.ui.git.format")
local git = require("gg.git")
local task = git.task
local header = require("gg.ui.detail.header")
local line = require("gg.ui.lib.line")
local model = require("gg.ui.git.status.model")
local keymap = require("gg.ui.lib.keymap")
local text = require("gg.ui.lib.text")

local M = {}

---@alias gg.ui.git.DiffKind "worktree"|"index"|"commit"|"stash"|"revs"

---@class gg.ui.git.DiffOpts
---@field root string
---@field kind gg.ui.git.DiffKind
---@field rev? string the commit or stash (commit, stash)
---@field commit? gg.git.Commit the commit, when known (commit)
---@field stash? gg.git.Stash the stash, when known (stash)
---@field from? string revs: the old side
---@field to? string|nil revs: the new side (nil: the working tree)
---@field range? gg.ui.git.Range revs: the commits selected in the log or the status (`gg.ui.git.compare`)
---@field merge_base? boolean revs: from the merge base of `from` and `to` (`from...to`)
---@field compare? { base: string, head: string } revs: a branch compared with the current one (`gg.ui.git.compare.branch`)
---@field commits_rev? string revs: the log range of the diff's commits ("a..b"): the Commits pane, where `<CR>` narrows the diff to one commit
---@field path? string the file to open on
---@field paths? string[] commit: only these files
---@field history? gg.ui.git.History commit: a step of a file's history (`[c` / `]c` step to its other changes)

---@class gg.ui.git.History
---@field file string the file, as it is named now
---@field commits gg.git.Commit[] the history's commits, newest first (with `path` / `old_path`, `gg.git.log` follow)
---@field index integer the commit shown
---@field more? fun(): boolean the history has more commits than `commits`

M.TITLES = {
  worktree = "Unstaged changes",
  index = "Staged changes",
}

--- The viewer's file specs of a diff's sections, then the untracked files
--- (their whole content added; `diff` nil for a binary or large file).
---@param sections gg.DiffSection[]
---@param untracked? { path: string, diff?: string }[]
---@return gg.ui.diff.FileSpec[]
function M.specs(sections, untracked)
  local out = {}
  for _, s in ipairs(sections or {}) do
    table.insert(out, {
      old_path = s.old_path,
      new_path = s.new_path,
      status = s.status,
      diff = s.diff,
      unavailable = s.binary and "binary" or nil,
      raw = s,
    })
  end
  for _, u in ipairs(untracked or {}) do
    table.insert(out, {
      old_path = u.path,
      new_path = u.path,
      status = "A",
      diff = u.diff,
      unavailable = not u.diff and "binary or too large" or nil,
      raw = { untracked = true, path = u.path },
    })
  end
  return out
end

--- The paths of the untracked files in a status.
---@param status gg.git.Status
---@return string[]
function M.untracked(status)
  local out = {}
  for _, e in ipairs(status and status.entries or {}) do
    if e.kind == "untracked" then
      table.insert(out, e.path)
    end
  end
  return out
end

M.MAX_UNTRACKED = 512 * 1024

--- The diff that adds file `path` whole, or nil for a binary file or one
--- larger than `MAX_UNTRACKED`.
---@param path string absolute
---@return string|nil
function M.added_diff(path)
  local st = vim.uv.fs_stat(path)
  if not st or st.type ~= "file" or st.size > M.MAX_UNTRACKED then
    return nil
  end
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local data = f:read("*a")
  f:close()
  if data:sub(1, 8000):find("\0", 1, true) then
    return nil
  end
  if data == "" then
    return ""
  end
  return vim.diff("", data, { result_type = "unified", ctxlen = 3 }) --[[@as string]]
end

--- The diff lines between buffer lines `first` and `last` of the diff box
--- with the focus, as `{ hunk, line }` (indexes into the file's hunks and
--- their lines); context lines are left out.
---@param dv gg.ui.DiffView
---@param file gg.ui.diff.File
---@param first integer
---@param last integer
---@return { hunk: integer, line: integer }[]
function M.selected(dv, file, first, last)
  local p = dv:pane()
  local d = dv.h.docs[p.buf]
  local rows = dv:rows(file)
  local out = {}
  for lnum = first, last do
    local info = d and d.rows[lnum]
    local r = info and info.index and rows[info.index]
    if r and r.kind == "line" and r.hunk and r.type ~= "context" then
      local li = model.line_index(file.hunks[r.hunk], r)
      if li then
        table.insert(out, { hunk = r.hunk, line = li })
      end
    end
  end
  return out
end

--- The hunk index of the row under the cursor (a hunk header or one of its
--- lines), or nil.
---@param dv gg.ui.DiffView
---@param file gg.ui.diff.File
---@return integer|nil
function M.hunk_at(dv, file)
  local info = dv:current()
  local r = info and info.index and dv:rows(file)[info.index]
  return r and r.hunk or nil
end

local function read_lines(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return nil, { message = "cannot read " .. path }
  end
  return lines
end

local function split_lines(s)
  local lines = vim.split(s or "", "\n", { plain = true })
  if lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

-- the revision the new side of `opts` is at; nil: the working tree, "": the index
local function new_side(opts, state)
  if state and state.only then
    return state.only.sha
  end
  if opts.kind == "worktree" then
    return nil
  elseif opts.kind == "index" then
    return ""
  elseif opts.kind == "revs" then
    return opts.to
  end
  return opts.rev
end

local function name_of(root)
  return root:match("([^/]+)/*$") or root
end

-- the header: what the diff is, with the commit or stash it shows
local function draw_header(dv, opts, state)
  local h = dv.h
  local width = h:header_width()
  local d = doc.new()
  if opts.kind == "worktree" or opts.kind == "index" then
    d:text(" " .. M.TITLES[opts.kind], "GitlabGitSection")
  elseif opts.kind == "stash" then
    local s = state.stash
    local l = line.new():add(" "):add(s and s.ref or "stash", "GitlabSha"):add("  ")
    l:add(text.truncate(s and s.message or "", math.max(1, width - l.cells - 1)))
    d:line(l)
  elseif opts.kind == "revs" and (opts.range or opts.compare) and state.only then
    local c, n, i = state.only, #state.commits, 0
    for j, x in ipairs(state.commits) do
      if x.sha == c.sha then
        i = j
      end
    end
    local l = line.new():add(" "):add(("commit %d of %d%s"):format(n - i + 1, n, state.commits_more and "+" or ""), "GitlabDetailMuted")
    l:add(opts.compare and ("  of %s compared with %s"):format(opts.compare.head, opts.compare.base) or "  of the selected commits", "GitlabDetailMuted")
    d:line(l)
    local s = line.new():add(" "):add(c.short_sha, "GitlabSha"):add("  ")
    s:add(text.truncate(c.subject, math.max(1, width - s.cells - 1)))
    d:line(s)
    local ago = format.ago(c.committed_at, os.time())
    local m = line.new():add(" "):add(c.author.name, "GitlabGitAuthor")
    if ago ~= "" then
      m:add(" · " .. ago, "GitlabDetailMuted")
    end
    d:line(m)
  elseif opts.kind == "revs" and opts.compare then
    local cmp = opts.compare
    local l = line.new():add(" "):add(cmp.head, "GitlabBranchSource")
    l:add("  compared with ", "GitlabDetailMuted"):add(cmp.base, "GitlabGitHead")
    l:add(", since their merge base", "GitlabDetailMuted")
    d:line(l)
    if state.commits then
      local n = #state.commits
      d:line(line.new():add(" "):add(("%d%s commit%s on %s that %s does not have"):format(n, state.commits_more and "+" or "", n == 1 and "" or "s", cmp.head, cmp.base), "GitlabDetailMuted"))
    end
  elseif opts.kind == "revs" and opts.range then
    local r = opts.range
    local l = line.new():add(" "):add(r.bottom.short_sha .. (r.span and "^" or ""), "GitlabSha")
    l:add(" → ", "GitlabDetailMuted"):add(r.top.short_sha, "GitlabSha")
    l:add(r.span and "  the selected commits" or "  compared directly", "GitlabDetailMuted")
    d:line(l)
    for _, c in ipairs({ r.top, r.bottom }) do
      local s = line.new():add(" "):add(c.short_sha, "GitlabSha"):add("  ")
      s:add(text.truncate(c.subject, math.max(1, width - s.cells - 1)))
      d:line(s)
    end
  elseif opts.kind == "revs" then
    local l = line.new():add(" "):add(opts.from, "GitlabSha"):add(" → ", "GitlabDetailMuted")
    l:add(opts.to or "working tree", opts.to and "GitlabSha" or "GitlabDetailMuted")
    d:line(l)
  else
    local c = state.commit
    if c then
      local l = line.new():add(" "):add(c.short_sha, "GitlabSha"):add("  ")
      l:add(text.truncate(c.subject, math.max(1, width - l.cells - 1)))
      d:line(l)
      local ago = format.ago(c.committed_at, os.time())
      local m = line.new():add(" "):add(c.author.name, "GitlabGitAuthor")
      if ago ~= "" then
        m:add(" · " .. ago, "GitlabDetailMuted")
      end
      d:line(m)
      local hist = opts.history
      if hist then
        local n = #hist.commits .. ((hist.more and hist.more()) and "+" or "")
        local hl = line.new():add(" "):add(("change %d of %s"):format(#hist.commits - hist.index + 1, n), "GitlabDetailMuted")
        hl:add("  "):add(opts.paths and opts.paths[1] or hist.file, "GitlabDetailTitle")
        if opts.paths and opts.paths[2] then
          hl:add("  ← " .. opts.paths[2], "GitlabDetailMuted")
        end
        d:line(hl)
      end
    else
      d:text(" " .. (opts.rev or ""), "GitlabSha")
    end
  end
  local meta = {}
  if dv.status == "ready" then
    table.insert(meta, { ("%d file%s"):format(#dv.list, #dv.list == 1 and "" or "s") })
  end
  h:set_header(d, header.border_title(width, "git › " .. name_of(opts.root) .. " › ", opts.history and "history" or "diff", meta))
end

-- the diff's sections (and the untracked files of the working tree)
local function load_task(opts, state)
  local root = opts.root
  if state and state.only then
    return task.run(function()
      local sections, err = git.diff.commit(root, state.only.sha):await()
      if not sections then
        return nil, err
      end
      return { sections = sections }
    end)
  end
  if opts.kind == "worktree" then
    return task.run(function()
      local res, err = task.all({ git.diff.worktree(root), git.status.get(root, { untracked = "all" }) }):await()
      if not res then
        return nil, err
      end
      local untracked = {}
      for _, path in ipairs(M.untracked(res[2])) do
        table.insert(untracked, { path = path, diff = M.added_diff(root .. "/" .. path) })
      end
      return { sections = res[1], untracked = untracked }
    end)
  end
  local t
  if opts.kind == "index" then
    t = git.diff.index(root)
  elseif opts.kind == "revs" then
    t = git.diff.revs(root, opts.from, opts.to, { merge_base = opts.merge_base })
  else
    t = git.diff.commit(root, opts.rev, { paths = opts.paths })
  end
  return task.run(function()
    local sections, err = t:await()
    if not sections then
      return nil, err
    end
    return { sections = sections }
  end)
end

--- The Commits pane of a diff of several commits: "All" first, then the
--- commits newest first; the one the diff is narrowed to (else All) is
--- marked.
---@param commits gg.git.Commit[]|nil nil: still loading
---@param only gg.git.Commit|nil
---@param width integer
---@param now integer
---@param more? boolean more commits than listed
---@return gg.ui.Doc
function M.commits_doc(commits, only, width, now, more)
  local d = doc.new()
  if not commits then
    d:text(" Loading…", "GitlabDetailMuted")
    return d
  end
  local function mark(on)
    return on and "▶ " or "  "
  end
  local all = line.new():add(" "):add(mark(not only), "GitlabGitHead")
  all:add(("All %d%s commits"):format(#commits, more and "+" or ""), only and "GitlabDetailMuted" or "GitlabDetailTitle")
  d:line(all, { kind = "all" })
  for _, c in ipairs(commits) do
    local on = only and only.sha == c.sha
    local l = line.new():add(" "):add(mark(on), "GitlabGitHead"):add(c.short_sha, "GitlabSha"):add(" ")
    local ago = format.ago(c.committed_at, now)
    local room = math.max(1, width - l.cells - text.width(ago) - 2)
    l:cell(c.subject, room, on and "GitlabDetailTitle" or nil):add(" "):add(ago, "GitlabDetailMuted")
    d:line(l, { kind = "commit", commit = c })
  end
  return d
end

--- The paths of a file's history at commit `c`: its name there, and its
--- name before when `c` renamed it.
---@param c gg.git.Commit
---@param file string the file's name now
---@return string[]
function M.history_paths(c, file)
  local out = { c.path or file }
  if c.old_path and c.old_path ~= out[1] then
    table.insert(out, c.old_path)
  end
  return out
end

--- The viewer's spec of a git diff.
---@param ctx gg.ui.DetailCtx
---@param opts gg.ui.git.DiffOpts
---@return gg.ui.diff.Spec
function M.spec(ctx, opts)
  local root = opts.root
  local state = { commit = opts.commit, stash = opts.stash }
  local k = ctx.cfg.keymaps
  local COMMITS_MAX = 500

  local function reload(dv)
    if not dv.h.closed then
      dv:load()
    end
  end

  -- stage, unstage or discard the parts of the file under the cursor
  local function change(dv, action, first, last)
    local file = dv:file()
    if not file then
      return
    end
    local raw = file.raw or {}
    if raw.untracked then
      if action == "stage" then
        return act.run({
          what = "Stage",
          task = function()
            return git.stage.add(root, { raw.path })
          end,
          stack = ctx.stack,
          done = function()
            reload(dv)
          end,
        })
      end
      return confirm.ask(("Delete the untracked file %s?"):format(raw.path), function()
        act.run({
          what = "Delete",
          task = function()
            return git.stage.clean(root, { raw.path })
          end,
          stack = ctx.stack,
          success = "Deleted " .. raw.path,
          done = function()
            reload(dv)
          end,
        })
      end)
    end
    if raw.binary then
      return act.refuse("A binary file cannot be changed in parts")
    end
    local parts
    if first then
      parts = model.parts(file.hunks, M.selected(dv, file, first, last))
    else
      local hi = M.hunk_at(dv, file)
      if not hi then
        return act.refuse("Put the cursor on a hunk, or select lines")
      end
      parts = { { hunk = file.hunks[hi] } }
    end
    if #parts == 0 then
      return act.refuse("No changed line selected")
    end
    local function run()
      act.run({
        what = action:gsub("^%l", string.upper),
        task = function()
          return git.stage.hunks(root, raw, parts, action)
        end,
        stack = ctx.stack,
        done = function(_, err)
          if not err then
            reload(dv)
          end
        end,
      })
    end
    if action == "discard" then
      return confirm.ask("Discard the selected changes? This cannot be undone.", run)
    end
    run()
  end

  local actions = {}
  local hist = opts.kind == "commit" and opts.history or nil
  -- show the history's commit `i`
  local function step(dv, i)
    local c = hist.commits[i]
    hist.index = i
    opts.rev, opts.paths, state.commit = c.sha, M.history_paths(c, hist.file), c
    dv.want_path = opts.paths[1]
    dv:load()
    draw_header(dv, opts, state)
  end
  if hist then
    opts.paths = M.history_paths(hist.commits[hist.index], hist.file)
    opts.path = opts.path or opts.paths[1]
    table.insert(actions, {
      key = "git_history_older",
      desc = "Older",
      hint = "Older",
      run = function(dv)
        if hist.index >= #hist.commits then
          return act.refuse(hist.more and hist.more() and "The older changes are not loaded yet: [P] in the history" or "The file's first change")
        end
        step(dv, hist.index + 1)
      end,
    })
    table.insert(actions, {
      key = "git_history_newer",
      desc = "Newer",
      hint = "Newer",
      run = function(dv)
        if hist.index <= 1 then
          return act.refuse("The file's latest change")
        end
        step(dv, hist.index - 1)
      end,
    })
  end
  -- the diff narrowed to commit `c` of the Commits pane (nil: every commit)
  local function narrow(dv, c)
    if (state.only and state.only.sha) == (c and c.sha) then
      return
    end
    state.only = c
    dv:load()
  end
  local pane
  if opts.kind == "revs" and opts.commits_rev then
    local function step(dv, by)
      local list = state.commits
      if not list or #list == 0 then
        return act.refuse("No commits")
      end
      local i
      if state.only then
        for j, x in ipairs(list) do
          if x.sha == state.only.sha then
            i = j
          end
        end
      end
      -- from All, older shows the newest commit; newer than the newest is All
      if not i and by < 0 then
        return act.refuse("Every commit is shown")
      end
      local to = i and i + by or 1
      if to < 1 then
        return narrow(dv, nil)
      end
      if to > #list then
        return act.refuse("The oldest commit of the diff")
      end
      narrow(dv, list[to])
    end
    table.insert(actions, {
      key = "git_history_older",
      desc = "Older commit",
      hint = "Older commit",
      run = function(dv)
        step(dv, 1)
      end,
    })
    table.insert(actions, {
      key = "git_history_newer",
      desc = "Newer commit",
      hint = "Newer commit",
      run = function(dv)
        step(dv, -1)
      end,
    })
    pane = {
      name = "commits",
      -- it chooses what the diff shows, however few files that has
      keep = function()
        return state.commits ~= nil and #state.commits > 1
      end,
      render = function(dv, width)
        local n = state.commits and (#state.commits .. (state.commits_more and "+" or "")) or ""
        return M.commits_doc(state.commits, state.only, width, os.time(), state.commits_more),
          { { (" Commits %s "):format(n), "GitlabDetailTabActive" } },
          { { " [<CR>] Show ", "GitlabDetailMuted" } }
      end,
      actions = {
        {
          key = "open_item",
          desc = "Narrow the diff to the commit",
          run = function(dv)
            local f = dv.h.group.members.commits
            if not (f and vim.api.nvim_win_is_valid(f.win)) then
              return
            end
            local d = dv.h.docs[f.buf]
            local info = d and d.rows[vim.api.nvim_win_get_cursor(f.win)[1]]
            if info then
              narrow(dv, info.kind == "commit" and info.commit or nil)
            end
          end,
        },
      },
    }
  end
  if opts.kind == "worktree" then
    table.insert(actions, {
      key = "git_stage",
      desc = "Stage",
      hint = "Stage",
      run = function(dv)
        change(dv, "stage")
      end,
      visual = function(dv, first, last)
        change(dv, "stage", first, last)
      end,
    })
    table.insert(actions, {
      key = "git_discard",
      desc = "Discard",
      hint = "Discard",
      run = function(dv)
        change(dv, "discard")
      end,
      visual = function(dv, first, last)
        change(dv, "discard", first, last)
      end,
    })
  elseif opts.kind == "index" then
    table.insert(actions, {
      key = "git_unstage",
      desc = "Unstage",
      hint = "Unstage",
      run = function(dv)
        change(dv, "unstage")
      end,
      visual = function(dv, first, last)
        change(dv, "unstage", first, last)
      end,
    })
  end
  local editable = opts.kind == "worktree" or opts.kind == "index" or (opts.kind == "revs" and opts.to == nil)
  if editable then
    table.insert(actions, {
      key = "open_file",
      desc = "Edit the file",
      hint = "Edit the file",
      run = function(dv)
        local file = dv:file()
        if not file or file.status == "D" then
          return act.refuse("The file does not exist in the working tree")
        end
        local info = dv:current()
        act.edit_file(ctx.stack, root, file.new_path, info and info.new_line or nil)
      end,
    })
  end
  if opts.kind == "commit" or opts.kind == "stash" or pane then
    table.insert(actions, {
      key = "git_yank",
      desc = "Copy the sha",
      run = function()
        if pane and not state.only then
          return act.refuse("Show one commit first ([<CR>] in Commits)")
        end
        local sha = (state.only and state.only.sha) or (state.commit and state.commit.sha) or (state.stash and state.stash.sha) or opts.rev
        act.yank(sha)
      end,
    })
  end

  return {
    name = "git_diff",
    path = opts.path,
    viewed = false,
    empty = opts.kind == "worktree" and "No unstaged changes" or (opts.kind == "index" and "Nothing staged" or "No changes"),
    files_title = "Files",
    pane = pane,
    load = function(dv)
      -- (a reload cancels a load still running: it starts again here)
      if pane and not state.commits then
        dv:run("commits", git.log.list(root, { rev = opts.commits_rev, per_page = COMMITS_MAX }), function(page, err)
          if err then
            state.commits = {}
          else
            state.commits, state.commits_more = page.items, page.next ~= nil
          end
          draw_header(dv, opts, state)
          dv:render()
        end)
      end
      if opts.kind == "commit" and not state.commit then
        dv:run("commit", git.log.get(root, opts.rev), function(c)
          if c then
            state.commit = c
            draw_header(dv, opts, state)
          end
        end)
      end
      dv:run("diff", load_task(opts, state), function(res, err)
        if err then
          return dv:fail(err.message or tostring(err))
        end
        dv:set_files(M.specs(res.sections, res.untracked))
      end)
    end,
    header = function(dv)
      draw_header(dv, opts, state)
    end,
    hints = function(dv, _, hints)
      local out = {}
      for _, a in ipairs(actions) do
        if a.hint then
          table.insert(out, dv:hint(a.key, a.hint))
        end
      end
      table.insert(out, hints.next_file)
      table.insert(out, hints.split)
      return out
    end,
    actions = actions,
    -- the new side, for the unchanged lines between hunks
    content = function(dv, file, done)
      if file.status == "D" then
        return false, "The file was deleted"
      end
      local rev = new_side(opts, state)
      if rev == nil then
        local lines, err = read_lines(root .. "/" .. file.new_path)
        done(lines, err)
        return true
      end
      dv:run("show:" .. file.new_path, git.show.file(root, file.new_path, rev ~= "" and rev or nil), function(s, err)
        done(s and split_lines(s) or nil, err)
      end)
      return true
    end,
  }
end

--- Open the diff viewer on a git diff (pushed on `ctx.stack`).
---@param ctx gg.ui.DetailCtx
---@param opts gg.ui.git.DiffOpts
---@return gg.ui.Screen|nil
function M.open(ctx, opts)
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return require("gg.ui.diff").open(c, M.spec(c, opts)).screen
  end)
end

return M
