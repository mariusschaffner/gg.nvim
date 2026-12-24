--- Resolving conflicts: the local repository as the source of the diff
--- viewer's merge layout (`gg.ui.diff.merge`).
---
--- The files are the ones in conflict when the viewer opened, kept for the
--- whole visit: a file marked resolved stays in the list (`✓`) and shows
--- what it now stages. The sides are named after the operation in progress
--- ("main" and "topic" for a merge; the commit being replayed in a rebase).
---
--- Keys of its own: `gs` writes the file and marks it resolved, `cO` / `cT`
--- take a whole side (also for a file one side deleted), `gR` writes the
--- conflicts again, `o` edits the file.
local act = require("gg.ui.git.act")
local conflict = require("gg.ui.diff.conflict")
local confirm = require("gg.ui.components.confirm")
local doc = require("gg.ui.lib.doc")
local git = require("gg.git")
local header = require("gg.ui.detail.header")
local line = require("gg.ui.lib.line")
local keymap = require("gg.ui.lib.keymap")
local progress = require("gg.ui.git.operation.progress")
local task = git.task

local M = {}

---@class gg.ui.git.ResolveOpts
---@field root string
---@field path? string the file to open on
---@field on_resolved? fun() the last conflict was resolved (instead of the notice)

local function short(sha)
  return (sha or ""):sub(1, 7)
end

--- The names of the two sides of the operation in progress (pure).
---@param op gg.git.Operation|false|nil
---@return { ours: string, theirs: string, base: string }
function M.labels(op)
  if not op then
    return { ours = "HEAD", theirs = "incoming", base = "base" }
  end
  local branch = op.branch or "HEAD"
  if op.kind == "rebase" then
    local st = op.rebase or {}
    local cur = st.done and st.done[#st.done] or nil
    local theirs = cur and cur.sha and (short(cur.sha) .. (cur.subject and (" " .. cur.subject) or "")) or "the commit"
    return { ours = st.onto and ("onto " .. short(st.onto)) or "onto", theirs = theirs, base = "base" }
  elseif op.kind == "merge" then
    return { ours = branch, theirs = op.name or (op.heads[1] and short(op.heads[1])) or "MERGE_HEAD", base = "base" }
  elseif op.kind == "cherry_pick" then
    local c = op.current
    return { ours = branch, theirs = c and (short(c.sha) .. (c.subject and (" " .. c.subject) or "")) or "the commit", base = "base" }
  elseif op.kind == "revert" then
    local c = op.current
    return { ours = branch, theirs = c and ("revert of " .. short(c.sha)) or "the revert", base = "base" }
  end
  return { ours = branch, theirs = "incoming", base = "base" }
end

-- the lines of a blob's text (no "\r" at their ends)
local function lines_of(text)
  local out = vim.split(text or "", "\n", { plain = true })
  if out[#out] == "" then
    table.remove(out)
  end
  for i, l in ipairs(out) do
    out[i] = l:gsub("\r$", "")
  end
  return out
end

-- one version as a side of the merge layout
local function side_of(v, deleted_note)
  if not v then
    return { note = deleted_note }
  end
  if v.kind == "submodule" then
    return { note = "submodule at " .. short(v.sha) }
  end
  if v.binary then
    return { note = "binary file" }
  end
  if v.kind == "symlink" then
    return { note = "symbolic link to " .. (v.text or "") }
  end
  return { lines = lines_of(v.text) }
end

--- The merge layout's versions of a conflicted file (pure).
---@param root string
---@param v gg.git.ConflictVersions
---@param labels { ours: string, theirs: string, base: string }
---@param keys { ours?: string, theirs?: string } the keys of the whole-file choices
---@return gg.ui.diff.Merge
function M.merge_of(root, v, labels, keys)
  local m = {
    path = root .. "/" .. v.path,
    labels = labels,
    ours = side_of(v.ours, "deleted in " .. labels.ours),
    theirs = side_of(v.theirs, "deleted in " .. labels.theirs),
    base = v.base and side_of(v.base, nil) or nil,
  }
  local function choices(ours_desc, theirs_desc)
    local out = {}
    if keys.ours then
      table.insert(out, { key = keys.ours, desc = ours_desc })
    end
    if keys.theirs then
      table.insert(out, { key = keys.theirs, desc = theirs_desc })
    end
    return out
  end
  if not v.ours then
    m.message = ("%s deleted %s; %s changed it."):format(labels.ours, v.path, labels.theirs)
    m.choices = choices("Delete it", "Keep " .. labels.theirs .. "'s file")
  elseif not v.theirs then
    m.message = ("%s deleted %s; %s changed it."):format(labels.theirs, v.path, labels.ours)
    m.choices = choices("Keep " .. labels.ours .. "'s file", "Delete it")
  elseif not (m.ours.lines and m.theirs.lines) then
    local what = (v.ours.kind ~= "file" and v.ours.kind) or (v.theirs.kind ~= "file" and v.theirs.kind) or "binary file"
    m.message = ("%s: take one side whole."):format(what:gsub("^%l", string.upper))
    m.choices = choices("Take " .. labels.ours .. "'s", "Take " .. labels.theirs .. "'s")
  end
  return m
end

-- the number of conflicts in a file on disk (nil: unreadable)
local function count_on_disk(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return nil
  end
  return #conflict.regions(lines)
end

local function name_of(root)
  return root:match("([^/]+)/*$") or root
end

-- reload a buffer of `path` from the disk (git changed the file)
local function reload_buffer(path)
  local buf = vim.fn.bufnr(path)
  if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then
    pcall(vim.api.nvim_buf_call, buf, function()
      vim.cmd("silent! edit!")
    end)
  end
end

--- The viewer's spec for the conflicts of repository `opts.root`.
---@param ctx gg.ui.DetailCtx
---@param opts gg.ui.git.ResolveOpts
---@return gg.ui.diff.Spec
function M.spec(ctx, opts)
  local root = opts.root
  local k = ctx.cfg.keymaps
  local state = {
    seen = {}, -- paths in conflict at some point of the visit, in order
    known = {}, -- path -> true
    conflicts = {}, -- path -> gg.git.Conflict (now)
    disk = {}, -- path -> conflicts in the file on disk
    op = false,
    labels = M.labels(false),
    advance = false, -- after staging: on to the next file in conflict
    was_open = false, -- some file was in conflict at the last load
  }

  local function reload(dv)
    if not dv.h.closed then
      dv:load()
    end
  end

  local function in_conflict(file)
    return file and state.conflicts[file.path] ~= nil
  end

  local function whole(dv, side)
    local file = dv:file()
    if not in_conflict(file) then
      return act.refuse("This file is not in conflict")
    end
    local name = state.labels[side]
    confirm.ask(("Take %s's version of %s whole (and mark it resolved)?"):format(name, file.path), function()
      act.run({
        what = "Take " .. name .. "'s version",
        task = function()
          return git.conflict.take(root, { file.path }, side)
        end,
        stack = ctx.stack,
        done = function(_, err)
          if not err then
            dv.mg:forget(file.path)
            reload_buffer(root .. "/" .. file.path)
            state.advance = true
            reload(dv)
          end
        end,
      })
    end)
  end

  local function stage(dv)
    local file = dv:file()
    if not in_conflict(file) then
      return act.refuse("This file is already resolved")
    end
    local buf = dv.mg:buffer(file.path)
    if not buf then
      return act.refuse(("Take a side whole first ([%s] / [%s])"):format(keymap.first(k.merge_ours_file) or "cO", keymap.first(k.merge_theirs_file) or "cT"))
    end
    local function run()
      if vim.bo[buf].modified then
        local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
          vim.cmd("silent write")
        end)
        if not ok then
          return act.refuse("Cannot write " .. file.path .. ": " .. tostring(err))
        end
      end
      act.run({
        what = "Mark resolved",
        task = function()
          return git.stage.add(root, { file.path })
        end,
        stack = ctx.stack,
        success = "Resolved " .. file.path,
        done = function(_, err)
          if not err then
            state.advance = true
            reload(dv)
          end
        end,
      })
    end
    local left = #conflict.regions(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    if left > 0 then
      return confirm.ask(("%d conflict%s left in %s · mark it resolved anyway?"):format(left, left == 1 and " is" or "s are", file.path), run)
    end
    run()
  end

  local function restore(dv)
    local file = dv:file()
    if not file then
      return
    end
    confirm.ask(("Discard your changes to %s and write its conflicts again?"):format(file.path), function()
      act.run({
        what = "Write the conflicts again",
        task = function()
          return git.conflict.restore(root, { file.path })
        end,
        stack = ctx.stack,
        done = function(_, err)
          if not err then
            dv.mg:forget(file.path)
            reload_buffer(root .. "/" .. file.path)
            reload(dv)
          end
        end,
      })
    end)
  end

  local actions = {
    { key = "merge_stage", desc = "Mark resolved", merge = true, run = stage },
    { key = "merge_ours_file", desc = "Whole file: ours", merge = true, run = function(dv)
      whole(dv, "ours")
    end },
    { key = "merge_theirs_file", desc = "Whole file: theirs", merge = true, run = function(dv)
      whole(dv, "theirs")
    end },
    { key = "merge_restore", desc = "Write the conflicts again", merge = true, run = restore },
    { key = "open_file", desc = "Edit the file", run = function(dv)
      local file = dv:file()
      if file then
        act.edit_file(ctx.stack, root, file.path)
      end
    end },
  }

  local function draw_header(dv)
    local h = dv.h
    local width = h:header_width()
    local d = doc.new()
    local title = state.op and progress.title(state.op) or "Resolving conflicts"
    d:line(line.new():add(" "):add(title, "GitlabGitSection"))
    local file = dv:file()
    local l = line.new():add(" ")
    if file then
      l:add(file.path, "GitlabDetailValue")
      local n = in_conflict(file) and (dv.mg:count(file.path) or state.disk[file.path]) or nil
      if n then
        l:add(" · ", "GitlabDetailMuted"):add(n == 0 and "no conflicts left" or ("%d conflict%s left"):format(n, n == 1 and "" or "s"), n == 0 and "GitlabMergeResolved" or "GitlabMergeConflict")
      elseif not in_conflict(file) then
        l:add(" · ", "GitlabDetailMuted"):add("resolved", "GitlabMergeResolved")
      end
    end
    local done = 0
    for _, p in ipairs(state.seen) do
      if not state.conflicts[p] then
        done = done + 1
      end
    end
    if #state.seen > 0 then
      l:add(" · ", "GitlabDetailMuted"):add(("%d of %d files resolved"):format(done, #state.seen), "GitlabDetailMuted")
    end
    d:line(l)
    h:set_header(d, header.border_title(width, "git › " .. name_of(root) .. " › ", "resolve", {}))
  end

  return {
    name = "git_resolve",
    path = opts.path,
    viewed = false,
    empty = "No conflicts to resolve",
    files_title = "Conflicts",
    load = function(dv)
      dv:run(
        "conflicts",
        task.run(function()
          local list, err = git.conflict.list(root):await()
          if not list then
            return nil, err
          end
          local op = git.operation.state(root):await()
          local resolved = {}
          local now = {}
          for _, c in ipairs(list) do
            now[c.path] = true
          end
          for _, p in ipairs(state.seen) do
            if not now[p] then
              resolved[p] = true
            end
          end
          local sections = {}
          if next(resolved) then
            sections = git.diff.index(root):await() or {}
          end
          return { list = list, op = op or false, sections = sections, resolved = resolved }
        end),
        function(res, err)
          if err then
            return dv:fail(err.message or tostring(err))
          end
          state.op = res.op
          state.labels = M.labels(res.op)
          state.conflicts, state.disk = {}, {}
          for _, c in ipairs(res.list) do
            state.conflicts[c.path] = c
            if not state.known[c.path] then
              state.known[c.path] = true
              table.insert(state.seen, c.path)
            end
            if c.kind == "both_modified" or c.kind == "both_added" then
              state.disk[c.path] = count_on_disk(root .. "/" .. c.path)
            end
          end
          local specs = {}
          for _, c in ipairs(res.list) do
            table.insert(specs, { new_path = c.path, status = "U", hunks = {}, unavailable = "in conflict", raw = { conflict = c } })
          end
          local by_path = {}
          for _, s in ipairs(res.sections) do
            by_path[s.new_path] = s
            by_path[s.old_path] = s
          end
          for _, p in ipairs(state.seen) do
            if res.resolved[p] then
              local s = by_path[p]
              if s then
                table.insert(specs, { old_path = s.old_path, new_path = s.new_path, status = s.status, diff = s.diff, unavailable = s.binary and "binary" or nil, raw = s })
              else
                table.insert(specs, { new_path = p, status = "M", hunks = {}, unavailable = "resolved, the same as HEAD", raw = {} })
              end
            end
          end
          local advance = state.advance
          state.advance = false
          dv:set_files(specs)
          local open = #res.list > 0
          if advance and open then
            -- on to the next file in conflict
            local n = #dv.list
            for step = 1, n do
              local f = dv.list[(dv.idx - 1 + step) % n + 1]
              if f.status == "U" then
                dv:show(f.index)
                break
              end
            end
          end
          if state.was_open and not open and opts.on_resolved then
            opts.on_resolved()
          elseif state.was_open and not open then
            act.notice(state.op and "All conflicts resolved · continue in the status" or "All conflicts resolved")
          end
          state.was_open = open
        end
      )
    end,
    header = draw_header,
    merge = function(dv, file, done)
      dv:run("versions:" .. file.path, git.conflict.versions(root, file.path), function(v, err)
        if err then
          return done(nil, err)
        end
        done(M.merge_of(root, v, state.labels, { ours = keymap.first(k.merge_ours_file), theirs = keymap.first(k.merge_theirs_file) }))
      end)
    end,
    badges = function(dv)
      local out = {}
      for _, p in ipairs(state.seen) do
        local c = state.conflicts[p]
        if not c then
          out[p] = { { "✓", "GitlabMergeResolved" } }
        elseif c.kind ~= "both_modified" and c.kind ~= "both_added" then
          out[p] = { { "⊘", "GitlabDetailMuted" } }
        else
          local n = dv.mg:count(p) or state.disk[p]
          if n == nil or n > 0 then
            out[p] = { { "✗" .. (n and (" " .. n) or ""), "GitlabMergeConflict" } }
          else
            out[p] = { { "●", "GitlabDetailValue" } }
          end
        end
      end
      return out
    end,
    hints = function(dv, file, own)
      local stage_hint = dv:hint("merge_stage", "Mark resolved")
      if file.status == "U" then
        if dv.mg:buffer(file.path) then
          return { own.ours, own.theirs, own.both, own.next, stage_hint }
        end
        return { dv:hint("merge_ours_file", "Ours"), dv:hint("merge_theirs_file", "Theirs") }
      end
      return { own.next_file, own.split, dv:hint("merge_restore", "Conflicts again") }
    end,
    actions = actions,
  }
end

--- Open the conflicts of `opts.root` in the diff viewer (pushed on
--- `ctx.stack`).
---@param ctx gg.ui.DetailCtx
---@param opts gg.ui.git.ResolveOpts
---@return gg.ui.Screen|nil
function M.open(ctx, opts)
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return require("gg.ui.diff").open(c, M.spec(c, opts)).screen
  end)
end

return M
