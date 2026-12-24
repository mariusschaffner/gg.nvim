-- Resolving conflicts in the diff viewer's merge layout, against real
-- temporary repositories: the boxes, taking a side, marking a file
-- resolved, the whole-file choices, the keys put back on the user's buffer,
-- and the ways in (the status, :GG resolve).
local H = require("tests.helpers")
local config = require("gg.ui.config")
local diff = require("gg.ui.diff")
local render = require("gg.ui.diff.render")
local resolve = require("gg.ui.git.resolve")
local stack = require("gg.ui.runtime.stack")
local align = require("gg.ui.diff.align")
local conflict = require("gg.ui.diff.conflict")
local eq = MiniTest.expect.equality

local root, s
local saved = {}
local notices

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      H.reset()
      saved = { columns = vim.o.columns, lines = vim.o.lines, notify = vim.notify, input = vim.ui.input }
      vim.o.columns, vim.o.lines = 160, 45
      notices = {}
      vim.notify = function(msg, level)
        table.insert(notices, { msg = msg, level = level })
      end
      root = H.git_repo()
      -- a.txt: main and topic change line 2 (a conflict); topic also
      -- changes line 5 (merged without one). b.txt: both change it. d.txt:
      -- topic deletes it, main changes it.
      H.write(root, "a.txt", { "one", "two", "three", "four", "five" })
      H.write(root, "b.txt", { "b" })
      H.write(root, "d.txt", { "d" })
      H.commit_all(root, "first")
      H.git(root, { "switch", "-q", "-c", "topic" })
      H.write(root, "a.txt", { "one", "TWO topic", "three", "four", "FIVE" })
      H.write(root, "b.txt", { "b topic" })
      H.git(root, { "rm", "-q", "d.txt" })
      H.commit_all(root, "topic")
      H.git(root, { "switch", "-q", "main" })
      H.write(root, "a.txt", { "one", "two main", "three", "four", "five" })
      H.write(root, "b.txt", { "b main" })
      H.write(root, "d.txt", { "d main" })
      H.commit_all(root, "main")
      H.git(root, { "-c", "merge.conflictStyle=diff3", "merge", "topic" }, { ok = true })
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      vim.notify, vim.ui.input = saved.notify, saved.input
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_name(b):find(root, 1, true) then
          pcall(vim.api.nvim_buf_delete, b, { force = true })
        end
      end
      H.rmrf(root)
      config.setup()
    end,
  },
})

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function answer(text)
  vim.ui.input = function(_, cb)
    cb(text)
  end
end

local function notice_with(pat)
  for i = #notices, 1, -1 do
    if notices[i].msg:find(pat, 1, true) then
      return notices[i].msg
    end
  end
  return nil
end

local function chunks_text(c)
  if type(c) ~= "table" then
    return c or ""
  end
  return table.concat(vim.tbl_map(function(x)
    return x[1]
  end, c))
end

local function unmerged()
  return vim.trim((H.git(root, { "ls-files", "-u" })))
end

-- open the viewer on the repository's conflicts; wait for the file shown
-- to be in the merge layout with its versions
local function open(path)
  s = stack.new()
  local dv
  s:push(function(st)
    local ctx = { stack = st, cfg = config.get(), root = root }
    dv = diff.open(ctx, resolve.spec(ctx, { root = root, path = path }))
    return dv.screen
  end)
  H.wait_for(function()
    local e = dv.mg:entry()
    return dv.mode == "merge" and e and e.status == "ready"
  end, 5000)
  return dv
end

local function result_win(dv)
  return dv.mg:result_win()
end

local function result_buf(dv)
  return vim.api.nvim_win_get_buf(result_win(dv))
end

local function focus_result(dv, lnum)
  vim.api.nvim_set_current_win(result_win(dv))
  if lnum then
    vim.api.nvim_win_set_cursor(result_win(dv), { lnum, 0 })
  end
end

local function title_of(dv, name)
  local f = dv.h.group.members[name]
  return chunks_text(vim.api.nvim_win_get_config(f.win).title)
end

-- ---------------------------------------------------------------- pure

T["labels: the sides named after the operation"] = function()
  eq(resolve.labels(false), { ours = "HEAD", theirs = "incoming", base = "base" })
  eq(resolve.labels({ kind = "merge", branch = "main", name = "topic", heads = {} }).theirs, "topic")
  eq(resolve.labels({ kind = "merge", branch = "main", heads = { ("a"):rep(40) } }).theirs, "aaaaaaa")
  local r = resolve.labels({ kind = "rebase", rebase = { onto = ("b"):rep(40), done = { { action = "pick", sha = "1a2b3c4", subject = "Fix it" } } } })
  eq(r, { ours = "onto bbbbbbb", theirs = "1a2b3c4 Fix it", base = "base" })
  eq(resolve.labels({ kind = "cherry_pick", branch = "main", current = { sha = "1234567890", subject = "Pick" } }).theirs, "1234567 Pick")
  eq(resolve.labels({ kind = "revert", branch = "main", current = { sha = "1234567890" } }).theirs, "revert of 1234567")
end

T["merge_of: text sides, a deleted side, a binary file"] = function()
  local labels = { ours = "main", theirs = "topic", base = "base" }
  local keys_ = { ours = "cO", theirs = "cT" }
  local v = { path = "a.txt", kind = "both_modified", base = { kind = "file", text = "a\r\nb\n", binary = false }, ours = { kind = "file", text = "a\n", binary = false }, theirs = { kind = "file", text = "", binary = false } }
  local m = resolve.merge_of("/r", v, labels, keys_)
  eq(m.path, "/r/a.txt")
  eq(m.base.lines, { "a", "b" })
  eq(m.ours.lines, { "a" })
  eq(m.theirs.lines, {})
  eq(m.message, nil)
  m = resolve.merge_of("/r", { path = "d.txt", kind = "deleted_by_them", ours = v.ours, base = v.base }, labels, keys_)
  eq(m.message, "topic deleted d.txt; main changed it.")
  eq(m.theirs.note, "deleted in topic")
  eq(m.choices, { { key = "cO", desc = "Keep main's file" }, { key = "cT", desc = "Delete it" } })
  m = resolve.merge_of("/r", { path = "b.bin", kind = "both_modified", ours = { kind = "file", binary = true, text = "\0" }, theirs = v.ours }, labels, keys_)
  eq(m.message, "Binary file: take one side whole.")
  eq(m.ours.note, "binary file")
end

T["render_merge: one doc per side, row for row, with fillers and signs"] = function()
  local result = { "one", "<<<<<<< ours", "o", "=======", "t", ">>>>>>> theirs" }
  local sides = { ours = { "one", "o" }, theirs = { "one", "t" } }
  local layout = align.layout(result, conflict.regions(result), sides)
  local docs = render.render_merge({ layout = layout, sides = sides, changed = { ours = { [2] = true }, theirs = {} } })
  eq(#docs.ours.lines, 6)
  eq(#docs.theirs.lines, 6)
  eq(docs.ours.lines[1], "   1   one")
  eq(docs.ours.lines[3], "   2 ▌ o")
  eq(docs.ours.lines[2]:find(render.MERGE_FILLER, 1, true) ~= nil, true)
  eq(docs.ours.rows[3].region, 1)
  eq(docs.ours.rows[3].result, 3)
  eq(docs.theirs.lines[5], "   2   t")
  eq(docs.ours.rows[2].kind, "filler")
end

-- ---------------------------------------------------------------- the layout

T["the merge layout: ours and theirs on top, the file's buffer below"] = function()
  local dv = open("a.txt")
  eq(dv:file().path, "a.txt")
  local buf = result_buf(dv)
  eq(vim.api.nvim_buf_get_name(buf), root .. "/a.txt")
  eq(vim.bo[buf].buftype, "")
  -- the sides, level with the result
  local ours, theirs = lines(dv.h:buf("main")), lines(dv.h:buf("right"))
  eq(#ours, #theirs)
  eq(ours[1]:find("one", 1, true) ~= nil, true)
  local function row_with(list, pat)
    for i, l in ipairs(list) do
      if l:find(pat, 1, true) then
        return i
      end
    end
  end
  local e = dv.mg:entry()
  eq(#e.regions, 1)
  local r = e.regions[1]
  -- each side's line faces its part between the markers
  eq(row_with(ours, "two main"), e.layout.row_of[r.first + 1])
  eq(row_with(theirs, "TWO topic"), e.layout.row_of[r.split + 1])
  -- the change merged in from topic is beside the result's line
  eq(row_with(theirs, "FIVE"), e.layout.row_of[#lines(buf)])
  -- titles name the sides
  eq(chunks_text(vim.api.nvim_win_get_config(dv.h.content_float.win).title):find("main · ours", 1, true) ~= nil, true)
  eq(title_of(dv, "right"):find("topic · theirs", 1, true) ~= nil, true)
  eq(title_of(dv, "result"):find("Result · a.txt", 1, true) ~= nil, true)
  eq(title_of(dv, "result"):find("conflict 1/1", 1, true) ~= nil, true)
  -- stacked: the result below the two sides
  local top = vim.api.nvim_win_get_position(dv.h.content_float.win)
  local right = vim.api.nvim_win_get_position(dv.h.group.members.right.win)
  local bottom = vim.api.nvim_win_get_position(result_win(dv))
  eq(top[1], right[1])
  eq(bottom[1] > top[1], true)
  eq(right[2] > top[2], true)
  -- the header and the files pane
  eq(lines(dv.h.header_float.buf)[1]:find("Merging topic into main", 1, true) ~= nil, true)
  local side = table.concat(lines(dv.h.sidebar_float.buf), "\n")
  eq(side:find("a%.txt%s+✗ 1") ~= nil, true)
  eq(side:find("d%.txt%s+⊘") ~= nil, true)
end

T["taking a side; another side for a conflict already taken; undo"] = function()
  local dv = open("a.txt")
  local buf = result_buf(dv)
  local r = dv.mg:entry().regions[1]
  focus_result(dv, r.first)
  keys("co")
  eq(lines(buf), { "one", "two main", "three", "four", "FIVE" })
  eq(#dv.mg:entry().regions, 0)
  eq(title_of(dv, "result"):find("resolved", 1, true) ~= nil, true)
  eq(title_of(dv, "result"):find("[+]", 1, true) ~= nil, true)
  -- the conflict remembers its parts
  vim.api.nvim_win_set_cursor(result_win(dv), { 2, 0 })
  keys("cb")
  eq(lines(buf), { "one", "two main", "TWO topic", "three", "four", "FIVE" })
  keys("ct")
  eq(lines(buf), { "one", "TWO topic", "three", "four", "FIVE" })
  keys("cm")
  eq(lines(buf), { "one", "two", "three", "four", "FIVE" })
  keys("c0")
  eq(lines(buf), { "one", "three", "four", "FIVE" })
  -- undo brings the conflict back
  vim.cmd("silent undo")
  vim.cmd("silent undo")
  vim.cmd("silent undo")
  vim.cmd("silent undo")
  vim.cmd("silent undo")
  eq(lines(buf)[2], "<<<<<<< HEAD")
  dv.mg:refresh()
  eq(#dv.mg:entry().regions, 1)
end

T["<CR> in a side box takes that side; ]h moves between conflicts"] = function()
  local dv = open("a.txt")
  local e = dv.mg:entry()
  local r = e.regions[1]
  vim.api.nvim_set_current_win(dv.h.group.members.right.win)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  keys("]h")
  eq(vim.api.nvim_win_get_cursor(0)[1], e.layout.row_of[r.first])
  -- the result follows
  eq(vim.api.nvim_win_get_cursor(result_win(dv))[1], r.first)
  vim.api.nvim_win_set_cursor(0, { e.layout.row_of[r.split + 1], 0 })
  keys("<CR>")
  eq(lines(result_buf(dv))[2], "TWO topic")
end

T["gs writes the file and marks it resolved, then the next file"] = function()
  local dv = open("a.txt")
  focus_result(dv, dv.mg:entry().regions[1].first)
  keys("ct")
  keys("gs")
  H.wait_for(function()
    return not unmerged():find("a.txt", 1, true)
  end, 5000)
  eq(H.read(root .. "/a.txt"), "one\nTWO topic\nthree\nfour\nFIVE\n")
  H.wait_for(function()
    return dv:file() and dv:file().path ~= "a.txt" and dv:file().status == "U" and not dv.h.scope:busy("conflicts")
  end, 5000)
  eq(notice_with("Resolved a.txt") ~= nil, true)
  local side = table.concat(lines(dv.h.sidebar_float.buf), "\n")
  eq(side:find("a%.txt%s+✓") ~= nil, true)
  -- the resolved file shows what it stages
  dv:show_path("a.txt")
  eq(dv.mode, nil)
  eq(table.concat(lines(dv.h:buf("main")), "\n"):find("TWO topic", 1, true) ~= nil, true)
end

T["gs asks first while conflicts are left"] = function()
  local dv = open("b.txt")
  focus_result(dv, 1)
  answer("n")
  keys("gs")
  eq(unmerged():find("b.txt", 1, true) ~= nil, true)
  answer("y")
  keys("gs")
  H.wait_for(function()
    return not unmerged():find("b.txt", 1, true)
  end, 5000)
end

T["a file one side deleted: the message, cO keeps ours"] = function()
  local dv = open("d.txt")
  local text = table.concat(lines(result_buf(dv)), "\n")
  eq(text:find("topic deleted d.txt; main changed it.", 1, true) ~= nil, true)
  eq(text:find("[cO] Keep main's file", 1, true) ~= nil, true)
  eq(table.concat(lines(dv.h:buf("right")), "\n"):find("deleted in topic", 1, true) ~= nil, true)
  answer("y")
  vim.api.nvim_set_current_win(result_win(dv))
  keys("cO")
  H.wait_for(function()
    return not unmerged():find("d.txt", 1, true)
  end, 5000)
  eq(H.read(root .. "/d.txt"), "d main\n")
end

T["gR writes the conflicts again; gb shows the base; gV puts the boxes in columns"] = function()
  local dv = open("a.txt")
  local buf = result_buf(dv)
  focus_result(dv, dv.mg:entry().regions[1].first)
  keys("co")
  vim.cmd("silent write")
  answer("y")
  keys("gR")
  H.wait_for(function()
    local e = dv.mg:entry()
    return e and e.status == "ready" and #e.regions == 1 and not dv.h.scope:busy("conflicts")
  end, 5000)
  eq(lines(buf)[2]:sub(1, 7), "<<<<<<<")
  -- the base
  keys("gb")
  eq(dv.h.group.members.base ~= nil, true)
  eq(table.concat(lines(dv.h:buf("base")), "\n"):find("two", 1, true) ~= nil, true)
  eq(#lines(dv.h:buf("base")), #lines(dv.h:buf("main")))
  keys("gb")
  eq(dv.h.group.members.base, nil)
  -- columns: ours | result | theirs, the files hidden
  keys("gV")
  local a = vim.api.nvim_win_get_position(dv.h.content_float.win)
  local b = vim.api.nvim_win_get_position(result_win(dv))
  local c = vim.api.nvim_win_get_position(dv.h.group.members.right.win)
  eq(a[1] == b[1] and b[1] == c[1], true)
  eq(a[2] < b[2] and b[2] < c[2], true)
  eq(dv.h:has_sidebar(), false)
  keys("gV")
  eq(dv.h:has_sidebar(), true)
end

T["one file in conflict: no files pane, in either layout"] = function()
  H.git(root, { "checkout", "--ours", "b.txt" })
  H.git(root, { "add", "b.txt", "d.txt" })
  local dv = open()
  local g = dv.h.group
  eq({ #dv.list, g.members.sidebar }, { 1, nil })
  eq(g.members.right ~= nil and result_win(dv) ~= nil, true)
  keys("gV")
  keys("gV")
  eq({ g.members.sidebar, dv.mode }, { nil, "merge" })
end

T["the user's buffer gets its own mappings back when the viewer closes"] = function()
  local path = root .. "/a.txt"
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  vim.keymap.set("n", "co", "<Nop>", { buffer = buf, desc = "mine" })
  local dv = open("a.txt")
  eq(result_buf(dv), buf)
  vim.api.nvim_buf_call(buf, function()
    eq(vim.fn.maparg("co", "n", false, true).desc, "Ours")
  end)
  s:close()
  eq(vim.api.nvim_buf_is_valid(buf), true)
  local m
  vim.api.nvim_buf_call(buf, function()
    m = vim.fn.maparg("co", "n", false, true)
  end)
  eq(m.desc, "mine")
  local still = false
  vim.api.nvim_buf_call(buf, function()
    still = vim.fn.maparg("ct", "n") ~= ""
  end)
  eq(still, false)
  eq(#vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, {}), 0)
end

T["the status: <CR> on a conflict opens it in the merge layout"] = function()
  s = stack.new()
  local view
  s:push(function(st)
    view = require("gg.ui.git.status.view").open({ stack = st, cfg = config.get(), root = root })
    return view.screen
  end)
  H.wait_for(function()
    return view.data.status ~= nil
  end)
  local at
  for i, l in ipairs(lines(view.h:buf("main"))) do
    if l:find("b.txt", 1, true) then
      at = i
    end
  end
  view.h:set_cursor(at)
  keys("<CR>")
  H.wait_for(function()
    local top = s.screens[#s.screens]
    return #s.screens == 2 and top ~= nil
  end, 5000)
  H.wait_for(function()
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)) == root .. "/b.txt" then
        return true
      end
    end
    return false
  end, 5000)
end

T[":GG resolve with nothing in conflict"] = function()
  H.git(root, { "merge", "--abort" })
  vim.cmd("cd " .. vim.fn.fnameescape(root))
  require("gg.ui.git").command({ "resolve" })
  H.wait_for(function()
    return notice_with("No conflicts to resolve") ~= nil
  end, 5000)
  vim.cmd("cd -")
end

return T
