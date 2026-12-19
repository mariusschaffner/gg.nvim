--- The rebase editor's header, rows and footer label. Pure.
---
---   pick    ● 9f1e2d3  Add the parser                         2h
---   fixup   ┃ 7a6b5c4  wip                                    3h
---   pick    ● 3c4d5e6  Tests for the parser                   4h
---   drop    ╳ 1a2b3c4  debug logging                          5h
---   reword  ● 0f9e8d7  Fix a typo in the README           ⇡   6h
---           ○ a1b2c3d  main  The base
local border_label = require("gg.ui.lib.border_label")
local doc = require("gg.ui.lib.doc")
local effect = require("gg.ui.git.rebase.effect")
local format = require("gg.ui.git.format")
local header = require("gg.ui.detail.header")
local hint = require("gg.ui.lib.hint")
local hunks = require("gg.ui.git.hunks")
local line = require("gg.ui.lib.line")
local model = require("gg.ui.git.rebase.model")
local text = require("gg.ui.lib.text")

local M = {}

M.ACTION_WIDTH = 7
M.AGE_WIDTH = 4
--- From this width on a row with a new message shows the old one below it.
M.WAS_WIDTH = 100
--- At most this many left-out commits are named in the header.
M.LEFT_OUT_NAMED = 3
--- At most this many files of the resulting commit are listed in the pane.
M.PANE_FILES = 12
--- At most this many files where git may stop are listed in the pane.
M.PANE_RISKS = 8

M.ACTION_HL = {
  pick = "GitlabGitRebasePick",
  reword = "GitlabGitRebaseReword",
  squash = "GitlabGitRebaseSquash",
  fixup = "GitlabGitRebaseSquash",
  drop = "GitlabGitRebaseDrop",
}

---@class gg.ui.git.RebaseData
---@field root string
---@field mode "onto"|"above"|"root" onto another commit, history above a commit, every commit
---@field onto_name string|nil the ref the commits go onto ("main")
---@field range gg.git.RebaseRange
---@field plan gg.ui.git.RebasePlan
---@field dirty boolean local changes (stashed for the rebase)
---@field now integer
---@field busy boolean|nil the rebase runs
---@field err string|nil the last failure
---@field stats gg.ui.git.RebaseStats|nil the files each commit changes (nil while read)
---@field stats_err string|nil they could not be read
---@field upstream gg.git.FileStat[]|nil the files onto changed since the merge base
---@field net gg.ui.git.RebaseNet|nil the plan's effect (`effect.net`), set on each change

local function plural(n, one, many)
  return ("%d %s"):format(n, n == 1 and one or (many or (one .. "s")))
end

local function pushed_count(data)
  local n = 0
  for _, r in ipairs(data.plan.rows) do
    if data.range.pushed[r.commit.sha] then
      n = n + 1
    end
  end
  return n
end

--- What the border's right label says: "topic onto main", "topic · history
--- above 1a2b3c4", "topic · every commit".
---@param data gg.ui.git.RebaseData
---@return string
function M.target_label(data)
  local branch = data.range.branch or "HEAD"
  if data.mode == "root" then
    return branch .. " · every commit"
  end
  local onto = data.range.onto
  if data.mode == "above" then
    return branch .. " · history above " .. (onto and onto.short_sha or "?")
  end
  return branch .. " onto " .. (data.onto_name or (onto and onto.short_sha) or "?")
end

--- The header: what is replayed where, what git leaves out, local changes.
---@param data gg.ui.git.RebaseData
---@param width integer
---@return gg.ui.Doc
---@return gg.ui.Chunk[] title
function M.header(data, width)
  local d = doc.new()
  local r = data.range
  local l = line.new():add(" "):add("⎇ ", "GitlabDetailMuted"):add(r.branch or "detached", "GitlabGitHead"):add("  ")
  l:add(plural(#data.plan.rows, "commit"))
  if data.mode == "root" then
    l:add(", every commit of the branch", "GitlabDetailMuted")
  elseif r.onto then
    l:add(data.mode == "above" and " above " or " onto ", "GitlabDetailMuted")
    l:add(r.onto.short_sha, "GitlabSha")
    if data.mode == "onto" and data.onto_name then
      l:add(" "):add(data.onto_name, "GitlabBranchSource")
    else
      l:add(" "):add(text.truncate(r.onto.subject, 40), "GitlabDetailMuted")
    end
  end
  local pushed = pushed_count(data)
  if pushed > 0 then
    l:add(" · ", "GitlabDetailMuted")
    l:add(("%d pushed to %s ⚠"):format(pushed, r.upstream_branch or "the upstream"), "GitlabGitRebaseWarn")
  end
  d:line(l)
  if #r.left_out > 0 then
    local names = {}
    for i = 1, math.min(#r.left_out, M.LEFT_OUT_NAMED) do
      local c = r.left_out[i]
      table.insert(names, c.short_sha .. " " .. c.subject)
    end
    if #r.left_out > M.LEFT_OUT_NAMED then
      table.insert(names, ("and %d more"):format(#r.left_out - M.LEFT_OUT_NAMED))
    end
    local lead = ("%s already in %s %s left out: "):format(
      plural(#r.left_out, "commit"),
      data.onto_name or (r.onto and r.onto.short_sha) or "the target",
      #r.left_out == 1 and "is" or "are"
    )
    d:text(" " .. text.truncate(lead .. table.concat(names, ", "), math.max(1, width - 2)), "GitlabDetailMuted")
  end
  local effect_line = M.effect_line(data)
  if effect_line then
    d:line(effect_line)
  end
  if data.dirty then
    d:text(" Local changes are stashed during the rebase and restored after (autostash)", "GitlabDetailMuted")
  end
  local name = data.root:match("([^/]+)/*$") or data.root
  local title = header.border_title(width, "git › " .. name .. " › ", "rebase", { { M.target_label(data) } })
  return d, title
end

-- the graph cell of row `j`: ● kept, ┃ folds into a commit below, ╳ dropped
local function glyph(plan, j)
  local a = plan.rows[j].action
  if a == "drop" then
    return "╳", "GitlabGitRebaseDrop"
  elseif a == "squash" or a == "fixup" then
    return "┃", "GitlabGitRebaseSquash"
  end
  return "●", "GitlabGitGraph1"
end

--- One row of the plan, exactly `width` cells.
---@param data gg.ui.git.RebaseData
---@param j integer
---@param width integer
---@param moved boolean
---@return gg.ui.Line
function M.row(data, j, width, moved)
  local plan = data.plan
  local r = plan.rows[j]
  local c = r.commit
  local l = line.new():add(" ")
  l:cell(r.action, M.ACTION_WIDTH, M.ACTION_HL[r.action] ~= "GitlabGitRebasePick" and M.ACTION_HL[r.action] or nil)
  l:add(" ")
  local g, ghl = glyph(plan, j)
  l:add(g, ghl):add(" ")
  l:add(moved and "↕" or " ", "GitlabGitRebaseMoved")
  l:add(c.short_sha, "GitlabSha"):add("  ")
  local msg = model.new_message(plan, j)
  local subject, shl = c.subject, nil
  if r.action == "drop" then
    shl = "GitlabGitRebaseDrop"
  elseif msg then
    subject, shl = vim.trim(msg:match("^[^\n]*") or ""), "GitlabGitRebaseReword"
  elseif model.needs_message(plan, j) then
    subject, shl = c.subject .. " (no message yet)", "GitlabGitRebaseWarn"
  end
  local age = format.age(c.committed_at, data.now)
  local tail = 2 + 1 + 1 + M.AGE_WIDTH
  l:cell(subject, math.max(1, width - l.cells - tail), shl)
  l:add("  ")
  l:add(data.range.pushed[c.sha] and "⇡" or " ", "GitlabGitRebaseWarn")
  l:add(" ")
  l:add(string.rep(" ", math.max(0, M.AGE_WIDTH - text.width(age))))
  l:add(age, "GitlabDetailMuted")
  return l
end

--- The rows: `{ kind = "row", index }` per commit (a `{ kind = "was",
--- index }` line under a row with a new message on a wide window), then
--- `{ kind = "base" }` for the commit they go onto.
---@param data gg.ui.git.RebaseData
---@param width integer
---@return gg.ui.Doc
function M.content(data, width)
  local d = doc.new()
  local plan = data.plan
  local moved = model.moved(plan)
  local lead = string.rep(" ", 1 + M.ACTION_WIDTH + 1 + 2 + 1)
  for j, r in ipairs(plan.rows) do
    d:line(M.row(data, j, width, moved[j] == true), { kind = "row", index = j })
    if width >= M.WAS_WIDTH and model.new_message(plan, j) then
      d:text(lead .. string.rep(" ", #r.commit.short_sha + 2) .. "was: " .. text.truncate(r.commit.subject, math.max(1, width - #lead - 20)), "GitlabDetailMuted", { kind = "was", index = j })
    end
  end
  local onto = data.range.onto
  if onto and data.mode ~= "root" then
    local l = line.new():add(lead:sub(1, #lead - 3)):add("○", "GitlabDetailMuted"):add("  ")
    l:add(onto.short_sha, "GitlabSha"):add("  ")
    if data.mode == "onto" and data.onto_name then
      l:add(data.onto_name, "GitlabBranchSource"):add("  ")
    end
    l:add(text.truncate(onto.subject, math.max(1, width - l.cells - 1)), "GitlabDetailMuted")
    d:line(l, { kind = "base" })
  elseif data.mode == "root" then
    d:line(line.new():add(lead:sub(1, #lead - 3)):add("○", "GitlabDetailMuted"):add("  "):add("the start of the history", "GitlabDetailMuted"), { kind = "base" })
  end
  return d
end

local function where(data)
  if data.mode == "onto" then
    return data.onto_name or (data.range.onto and data.range.onto.short_sha) or "the target"
  end
  return nil
end

local function files_n(n)
  return plural(n, "file")
end

--- The header's line about the code, only when the plan drops changes or
--- git may stop: ` ⚠ 2 files may conflict · drops change 3 files`.
---@param data gg.ui.git.RebaseData
---@return gg.ui.Line|nil
function M.effect_line(data)
  local net = data.net
  if not net then
    return nil
  end
  local risky = effect.risky_files(net)
  if risky == 0 and net.lost == 0 then
    return nil
  end
  local l = line.new():add(" ")
  if risky > 0 then
    l:add(("⚠ %s may conflict"):format(files_n(risky)), "GitlabGitRebaseWarn")
  end
  if net.lost > 0 then
    if risky > 0 then
      l:add(" · ", "GitlabDetailMuted")
    end
    l:add(("drops the changes to %s"):format(files_n(net.lost)), "GitlabDetailMuted")
  end
  return l
end

-- `path`, its first directories left out until it fits `max` cells
local function fit_path(path, max)
  if text.width(path) <= max then
    return path
  end
  local parts = vim.split(path, "/", { plain = true })
  for i = 2, #parts do
    local p = "…/" .. table.concat(parts, "/", i)
    if text.width(p) <= max then
      return p
    end
  end
  return text.truncate(parts[#parts], math.max(1, max))
end

-- a file row: `  M  path            +3 −1`
local function file_line(f, width)
  local stats = f.binary and { { "binary", "GitlabDetailMuted" } } or hunks.stat_segments(f.added, f.removed)
  local right = format.width(stats)
  local l = line.new():add("  "):add(f.status, format.letter_hl(f.status)):add("  ")
  local room = math.max(1, width - l.cells - right - 1)
  l:cell(fit_path(f.path, room), room)
  l:add(" ")
  for _, sg in ipairs(stats) do
    l:add(sg[1], sg[2])
  end
  return l
end

-- a commit of the pane: `● 3c4d5e6  subject        fixup`
local function commit_line(data, j, glyph_text, glyph_hl, width, note)
  local plan = data.plan
  local c = plan.rows[j].commit
  local l = line.new():add(" "):add(glyph_text, glyph_hl):add(" "):add(c.short_sha, "GitlabSha"):add("  ")
  local msg = model.new_message(plan, j)
  local subject = msg and vim.trim(msg:match("^[^\n]*") or "") or c.subject
  local nw = note and text.width(note) + 1 or 0
  l:cell(subject, math.max(1, width - l.cells - nw), msg and "GitlabGitRebaseReword" or nil)
  if note then
    l:add(" "):add(note, M.ACTION_HL[note] or "GitlabDetailMuted")
  end
  return l
end

local function files_block(d, files, width, limit)
  for i, f in ipairs(files) do
    if i > limit then
      d:text(("   and %s more"):format(files_n(#files - limit)), "GitlabDetailMuted")
      break
    end
    d:line(file_line(f, width))
  end
end

local function title_line(title, files, width)
  local left = { { " " .. title, "GitlabGitSection" } }
  if files and #files > 0 then
    table.insert(left, { " · " .. files_n(#files), "GitlabDetailMuted" })
  end
  local add, del = 0, 0
  for _, f in ipairs(files or {}) do
    add, del = add + f.added, del + f.removed
  end
  local right = hunks.stat_segments(add, del)
  local l = line.new()
  local rw = format.width(right)
  l:segments(left, math.max(1, width - rw - (rw > 0 and 1 or 0)))
  if rw > 0 then
    l:add(" ")
    for _, sg in ipairs(right) do
      l:add(sg[1], sg[2])
    end
  end
  return l
end

-- why git may stop on a file, in a few words
local function risk_text(data, r)
  local rows = data.plan.rows
  local sha = function(j)
    return j and rows[j] and rows[j].commit.short_sha or "?"
  end
  if r.kind == "moved" then
    return ("%s now after %s"):format(sha(r.row), sha(r.other))
  elseif r.kind == "dropped" then
    return ("%s builds on dropped %s"):format(sha(r.other), sha(r.row))
  end
  return ("changed in %s too"):format(where(data) or "the target")
end

local function code_section(data, d, width)
  d:text(" The code", "GitlabGitSection")
  if data.stats_err then
    d:text("   " .. data.stats_err, "GitlabDetailError")
    return
  end
  local net = data.net
  if not data.stats or not net then
    d:text("   Reading the changes…", "GitlabDetailMuted")
    return
  end
  if net.lost > 0 then
    d:text(" " .. text.truncate(("Drops the changes to %s"):format(files_n(net.lost)), math.max(1, width - 1)), "GitlabGitRebaseWarn")
    for _, dr in ipairs(net.dropped) do
      if #dr.files > 0 then
        d:line(commit_line(data, dr.row, "╳", "GitlabGitRebaseDrop", width, files_n(#dr.files)))
      end
    end
  else
    local on = where(data)
    d:text(" " .. text.truncate(on and ("The same changes, on top of " .. on) or "Ends the same as now", math.max(1, width - 1)), "GitlabDetailValue")
  end
  d:blank()
  local risky = effect.risky_files(net)
  if risky == 0 then
    d:text(" ✓ Swapped commits share no file", "GitlabGitAdded")
    if data.mode == "onto" then
      d:text(" ✓ " .. text.truncate("No file changed in " .. (where(data) or "the target") .. " too", math.max(1, width - 3)), "GitlabGitAdded")
    end
    return
  end
  d:text((" ⚠ %s may conflict"):format(files_n(risky)), "GitlabGitRebaseWarn")
  local shown, last = 0, nil
  for _, r in ipairs(net.risks) do
    if r.path ~= last then
      shown = shown + 1
      if shown > M.PANE_RISKS then
        d:text(("   and %s more"):format(files_n(risky - M.PANE_RISKS)), "GitlabDetailMuted")
        break
      end
      d:text("   " .. fit_path(r.path, math.max(1, width - 3)), "GitlabDetailValue")
      last = r.path
    end
    d:text("     " .. text.truncate(risk_text(data, r), math.max(1, width - 5)), "GitlabDetailMuted")
  end
end

--- The pane beside the plan: the commit row `j` ends up in after the
--- rebase (its own changes and those folded into it; a dropped row's
--- changes that leave the branch), then what the plan does to the code.
---@param data gg.ui.git.RebaseData
---@param j integer|nil the row under the cursor
---@param width integer
---@return gg.ui.Doc
function M.pane(data, j, width)
  local d = doc.new()
  local plan = data.plan
  if j and plan.rows[j] then
    local res = effect.result(plan, j, data.stats)
    if res.dropped then
      d:line(title_line("Dropped", res.files, width))
      d:line(commit_line(data, j, "╳", "GitlabGitRebaseDrop", width))
      if res.files then
        d:text(" Its changes leave the branch:", "GitlabDetailMuted")
      end
    elseif res.target then
      d:line(title_line("After the rebase", res.files, width))
      d:line(commit_line(data, res.target, "●", "GitlabGitGraph1", width))
      for k = 2, #res.rows do
        local i = res.rows[k]
        d:line(commit_line(data, i, "┃", "GitlabGitRebaseSquash", width, plan.rows[i].action))
      end
    end
    if res.files then
      if #res.files == 0 then
        d:text("   no changes", "GitlabDetailMuted")
      end
      files_block(d, res.files, width, M.PANE_FILES)
    elseif not data.stats_err then
      d:text("   Reading the changes…", "GitlabDetailMuted")
    end
    d:blank()
  end
  code_section(data, d, width)
  return d
end

--- The footer's hints without the last ones that leave no room for the
--- right label (the summary and the start key) in `width` cells.
---@param hints gg.ui.Hint[]
---@param right gg.ui.Chunk[]
---@param width integer
---@return gg.ui.Hint[]
function M.fit_hints(hints, right, width)
  local room = width - border_label.width(right) - border_label.TAIL - 1
  local out = vim.list_slice(hints, 1)
  while #out > 1 and border_label.width(hint.chunks(out)) > room do
    out[#out] = nil
  end
  return out
end

--- The footer's right label: the plan's summary and the start key, or
--- what is going on.
---@param data gg.ui.git.RebaseData
---@param start_key string|nil
---@return gg.ui.Chunk[]
function M.footer_right(data, start_key)
  if data.busy then
    return { { " rebasing… ", "GitlabCreateHint" } }
  end
  local out = { { " " .. model.summary_text(model.summary(data.plan)), "GitlabDetailMuted" } }
  if data.err then
    out = { { " " .. data.err, "GitlabCreateError" } }
  end
  if start_key then
    table.insert(out, { " · ", "GitlabDetailMuted" })
    table.insert(out, { "[" .. start_key .. "]", "GitlabHintKey" })
    table.insert(out, { " Start ", "GitlabHintText" })
  else
    table.insert(out, { " ", "GitlabDetailMuted" })
  end
  return out
end

return M
