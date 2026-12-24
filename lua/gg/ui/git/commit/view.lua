--- The commit popup (`cc` / `ca` in the status view, `:GG commit`), in the
--- design of the creation popups: the commit message's subject in the
--- title float (its length on the right) and below it what the commit
--- takes: the staged changes, for an amend also what the amended commit
--- already has. `<Tab>` goes between them, `<C-s>` commits, `<Esc><Esc>`
--- cancels (asks when something was written). The message's body has a box
--- only with the option `git.commit_body`; without it a body that is there
--- (an amend, a reword, a squash) is kept as it is. See
--- `docs/git_commit_design_spec.md`.
local act = require("gg.ui.git.act")
local gdiff = require("gg.diff")
local git = require("gg.git")
local popup = require("gg.ui.create.popup")
local render = require("gg.ui.git.commit.render")

local M = {}

---@class gg.ui.git.CommitOpts
---@field amend? boolean replace HEAD (its message to start from)
---@field head? gg.git.Commit HEAD (required for an amend)
---@field branch? string the current branch, for the title
---@field on_commit? fun(commit: gg.git.Commit) after the commit was made (the review pushes it)

-- the definition's `body`: a box with the option `git.commit_body`, else none
---@param ctx gg.ui.git.Ctx
---@return { filetype: string, placeholder: string }|false
local function body_box(ctx)
  if not (ctx.cfg.git or {}).commit_body then
    return false
  end
  return { filetype = "markdown", placeholder = "body · why, and anything worth knowing (optional)" }
end

-- fill the popup with `message`; without a box its body is kept for `message_of`
local function set_message(p, message)
  local subject, body = render.split(message or "")
  p:set_title(subject)
  if p.def.body then
    p:set_body(body)
  else
    p.data.kept_body = table.concat(body, "\n")
  end
end

-- the message the popup holds: the subject with the body written or kept
local function message_of(p, v)
  return render.message(v.title, p.def.body and v.description or p.data.kept_body)
end

-- the changes pane's first line while a body is kept out of sight
local function kept_note(p)
  local body = p.data.kept_body
  if not body or body == "" then
    return nil
  end
  local n = #vim.split(body, "\n", { plain = true })
  return ("The message's body (%d line%s) stays as it is"):format(n, n == 1 and "" or "s")
end

local function files_of(sections)
  local out = {}
  for _, s in ipairs(sections or {}) do
    table.insert(out, { section = s, hunks = s.binary and {} or gdiff.parse(s.diff) })
  end
  return out
end

-- the groups of the side pane: staged, and for an amend the commit's own
local function load_groups(p, root, opts, redraw)
  local groups = {
    { title = "Staged", status = "loading", files = {}, empty = opts.amend and "Nothing staged · the files stay as they are" or "Nothing staged" },
  }
  if opts.amend then
    table.insert(groups, { title = "Already in " .. opts.head.short_sha, status = "loading", files = {}, empty = "No changes" })
  end
  local function fill(g, t, name)
    p.data[name] = t
    t:on_done(function(sections, err)
      p.data[name] = nil
      if p.closed then
        return
      end
      if err then
        g.status, g.err = "error", err.message or tostring(err)
      else
        g.status, g.files = "ready", files_of(sections)
      end
      redraw()
    end)
  end
  fill(groups[1], git.diff.index(root), "staged")
  if opts.amend then
    fill(groups[2], git.diff.commit(root, "HEAD"), "head")
  end
  return groups
end

---@param ctx gg.ui.git.Ctx
---@param opts gg.ui.git.CommitOpts
---@return gg.ui.CreateDef
local function definition(ctx, opts)
  local amend = opts.amend
  local root = ctx.root
  local verb = amend and "Amend" or "Commit"
  local body = body_box(ctx)
  ---@type gg.ui.CreateDef
  return {
    kind = "commit",
    accent = "GitlabCreateCommit",
    icon = "●",
    label = amend and ("Amend " .. opts.head.short_sha) or "Commit",
    entity = "Body",
    title = { placeholder = "commit message · what the commit does, in one line" },
    fields = {},
    body = body,
    side = { title = amend and "What the commit holds" or "Staged changes" },
    submit_label = verb,
    busy_label = amend and "amending…" or "committing…",
    api_fields = {},
    changed = { act.CHANGED },
    title_label = function(p)
      local out = { { (" %s %s "):format(p.def.icon, p.def.label), p.def.accent } }
      if opts.branch then
        table.insert(out, { "⎇ " .. opts.branch .. " ", "GitlabCreateHint" })
      end
      return out
    end,
    hints = function(p)
      return {
        { key = p:key("create_next_field"), desc = body and "Next box" or "Message ⇄ changes" },
        { key = p:key("create_cancel"), desc = "Cancel" },
      }
    end,
    setup = function(p)
      local function counter()
        p:set_title_right(render.counter(p:title()))
      end
      p:on_change(function(member)
        if member == "title" then
          counter()
        end
      end)
      counter()
      local groups
      local function redraw()
        local width = p:side_width()
        if groups and width then
          p:set_side(render.side(groups, width, kept_note(p)), { title_right = render.side_label(groups) })
        end
      end
      groups = load_groups(p, root, opts, redraw)
      redraw()
      p:on_resize(redraw)
      if not amend then
        return p:start()
      end
      -- an amend starts from the commit's message, at the end of its subject
      local t = git.commit.message(root, "HEAD")
      p.data.message = t
      t:on_done(function(msg, err)
        p.data.message = nil
        if p.closed then
          return
        end
        if err then
          return p:fail(act.failure("Reading the message", err))
        end
        set_message(p, msg)
        counter()
        redraw()
        p:focus("title")
        vim.cmd("startinsert!")
      end)
    end,
    validate = function(_, v)
      if v.title == "" then
        return "Write the commit message", "title"
      end
      return nil
    end,
    submit = function(p, v)
      return git.commit.create(root, message_of(p, v), { amend = amend })
    end,
    show = function(_, commit)
      act.notice(("%s %s %s"):format(amend and "Amended" or "Committed", commit.short_sha, commit.subject))
      if opts.on_commit then
        opts.on_commit(commit)
      end
    end,
  }
end

---@class gg.ui.git.MessageOpts a message written for later (the rebase editor)
---@field label string the title float's label: "Reword 1a2b3c4"
---@field message string the message to start from
---@field commits { sha: string, short_sha: string, subject: string }[] whose changes the side pane shows
---@field branch? string
---@field on_save fun(message: string) `<C-s>`: the popup closed with this message
---@field on_cancel? fun() the popup closed without a message

-- the side pane of a message popup: one group per commit
local function commit_groups(p, root, commits, redraw)
  local groups = {}
  for i, c in ipairs(commits) do
    local g = { title = c.short_sha .. " " .. c.subject, status = "loading", files = {}, empty = "No changes" }
    groups[i] = g
    local t = git.diff.commit(root, c.sha)
    p.data["commit" .. i] = t
    t:on_done(function(sections, err)
      p.data["commit" .. i] = nil
      if p.closed then
        return
      end
      if err then
        g.status, g.err = "error", err.message or tostring(err)
      else
        g.status, g.files = "ready", files_of(sections)
      end
      redraw()
    end)
  end
  return groups
end

--- Open a popup that writes a commit message without committing (a reword
--- or a squash in the rebase editor): the commits' changes beside it,
--- `<C-s>` hands the message to `opts.on_save`.
---@param ctx gg.ui.git.Ctx
---@param opts gg.ui.git.MessageOpts
---@return gg.ui.Screen|nil
function M.message(ctx, opts)
  local saved = false
  local body = body_box(ctx)
  ---@type gg.ui.CreateDef
  local def = {
    kind = "commit",
    accent = "GitlabCreateCommit",
    icon = "●",
    label = opts.label,
    entity = "Body",
    title = { placeholder = "subject · what the commit does, in one line" },
    fields = {},
    body = body,
    side = { title = #opts.commits == 1 and "What the commit holds" or "What the commits hold" },
    submit_label = "Save",
    busy_label = "saving…",
    api_fields = {},
    changed = {},
    title_label = function(p)
      local out = { { (" %s %s "):format(p.def.icon, p.def.label), p.def.accent } }
      if opts.branch then
        table.insert(out, { "⎇ " .. opts.branch .. " ", "GitlabCreateHint" })
      end
      return out
    end,
    hints = function(p)
      return {
        { key = p:key("create_next_field"), desc = body and "Next box" or "Message ⇄ changes" },
        { key = p:key("create_cancel"), desc = "Cancel" },
      }
    end,
    setup = function(p)
      local function counter()
        p:set_title_right(render.counter(p:title()))
      end
      p:on_change(function(member)
        if member == "title" then
          counter()
        end
      end)
      local groups
      local function redraw()
        local width = p:side_width()
        if groups and width then
          p:set_side(render.side(groups, width, kept_note(p)), { title_right = render.side_label(groups) })
        end
      end
      p.group:on_close(function()
        if not saved and opts.on_cancel then
          vim.schedule(opts.on_cancel)
        end
      end)
      set_message(p, opts.message)
      p:mark_clean()
      groups = commit_groups(p, ctx.root, opts.commits, redraw)
      redraw()
      p:on_resize(redraw)
      counter()
      p:focus("title")
      pcall(vim.api.nvim_win_set_cursor, p.title_float.win, { 1, #p:title() })
    end,
    validate = function(_, v)
      if v.title == "" then
        return "Write a subject: what the commit does", "title"
      end
      return nil
    end,
    submit = function(p, v)
      saved = true
      return git.task.resolved(message_of(p, v))
    end,
    show = function(_, message)
      opts.on_save(message)
    end,
  }
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return popup.open(c, def).screen
  end)
end

--- Open the commit popup on `ctx.stack`.
---@param ctx gg.ui.git.Ctx
---@param opts? gg.ui.git.CommitOpts
---@return gg.ui.Screen|nil
function M.open(ctx, opts)
  opts = opts or {}
  local def = definition(ctx, opts)
  return ctx.stack:push(function(stack)
    local c = vim.tbl_extend("force", {}, ctx, { stack = stack })
    return popup.open(c, def).screen
  end)
end

return M
