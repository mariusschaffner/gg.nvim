-- The diff viewer (gg.ui.diff) driven by a source that is neither GitLab nor
-- git: a static list of files, with content for the unchanged lines and an
-- action of its own.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local diff = require("gg.ui.diff")
local stack = require("gg.ui.runtime.stack")
local task = require("gg.core.task")
local viewed = require("gg.ui.diff.viewed")
local eq = MiniTest.expect.equality

local s
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      saved = { columns = vim.o.columns, lines = vim.o.lines }
      vim.o.columns, vim.o.lines = 160, 45
      viewed.path = vim.fn.tempname()
    end,
    post_case = function()
      if s and not s:is_closed() then
        s:close()
      end
      s = nil
      vim.o.columns, vim.o.lines = saved.columns, saved.lines
      os.remove(viewed.path)
      viewed.path = nil
      config.setup()
    end,
  },
})

local DIFF = "@@ -3,2 +3,2 @@\n c\n-d\n+D\n"
local CONTENT = { "a", "b", "c", "D", "e" }

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "x", false)
end

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function chunks_text(c)
  if type(c) ~= "table" then
    return c
  end
  return table.concat(vim.tbl_map(function(x)
    return x[1]
  end, c))
end

local function open(extra)
  local calls = { load = 0, content = 0, action = 0 }
  s = stack.new()
  local dv
  s:push(function(st)
    dv = diff.open({ stack = st, cfg = config.get() }, vim.tbl_extend("force", {
      name = "static",
      load = function(v)
        calls.load = calls.load + 1
        -- answered later, like a real source
        v:run("files", task.resolved({
          { new_path = "x/one.txt", status = "M", diff = DIFF },
          { new_path = "two.bin", status = "A", unavailable = "binary" },
        }), function(specs)
          v:set_files(specs)
          v:set_viewed_key("static:1")
        end)
      end,
      content = function(_, _, done)
        calls.content = calls.content + 1
        done(CONTENT)
      end,
      actions = {
        { lhs = "gz", desc = "Mine", run = function()
          calls.action = calls.action + 1
        end },
      },
    }, extra or {}))
    return dv.screen
  end)
  local g = s:top().group
  H.wait_for(function()
    return lines(g.members.content.buf)[4] == "   4     - d"
  end)
  return dv, g, calls
end

T["code is coloured as the whole file, on both sides"] = function()
  -- the hunk is inside a block comment the diff does not show the start of
  local content = { "--[[", "a", "b", "c", "return new", "]]", "local x = 1" }
  local later, fail
  local extra = {
    load = function(v)
      v:run("files", task.resolved({ { new_path = "one.lua", status = "M", diff = "@@ -4,2 +4,2 @@\n c\n-return old\n+return new\n" } }), function(specs)
        v:set_files(specs)
      end)
    end,
    content = function(_, _, done)
      later = function()
        done(not fail and content or nil, fail and { message = "boom" } or nil)
      end
    end,
  }
  local ns = vim.api.nvim_create_namespace("gg.ui.diff.syntax")
  local function groups(buf, text)
    local out = {}
    for i, l in ipairs(lines(buf)) do
      if l:find(text, 1, true) then
        for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, { i - 1, 0 }, { i - 1, -1 }, { details = true })) do
          out[m[4].hl_group] = true
        end
      end
    end
    out = vim.tbl_keys(out)
    table.sort(out)
    return out
  end
  local function start()
    s = stack.new()
    local dv
    s:push(function(st)
      dv = diff.open({ stack = st, cfg = config.get() }, vim.tbl_extend("force", { name = "static" }, extra))
      return dv.screen
    end)
    local g = s:top().group
    H.wait_for(function()
      return later ~= nil and #lines(g.members.content.buf) > 4
    end)
    return dv, g
  end
  local dv, g = start()
  local buf = g.members.content.buf
  -- until the file is there: the lines of the diff alone
  eq({ groups(buf, "- return old"), groups(buf, "+ return new") }, { { "@keyword.return.lua", "@variable.lua" }, { "@keyword.return.lua", "@variable.lua" } })
  local before = lines(buf)
  later()
  eq({ groups(buf, "- return old"), groups(buf, "+ return new") }, { { "@comment.lua" }, { "@comment.lua" } })
  -- nothing else is redrawn, and the unchanged lines need no second read
  eq(lines(buf), before)
  later = nil
  keys("zA")
  eq({ later, lines(buf)[#lines(buf)] }, { nil, "   7   7   local x = 1" })
  eq(vim.tbl_contains(groups(buf, "local x = 1"), "@keyword.lua"), true)
  -- side by side
  keys("gV")
  eq(groups(g.members.content.buf, "- return old"), { "@comment.lua" })
  eq(groups(g.members.right.buf, "+ return new"), { "@comment.lua" })
  eq(dv.status, "ready")
  s:close()
  -- without the file: no message, the colours stay as they are
  local notify, said = vim.notify, 0
  vim.notify = function()
    said = said + 1
  end
  fail, later = true, nil
  dv, g = start()
  later()
  vim.notify = notify
  eq({ said, #groups(g.members.content.buf, "+ return new") }, { 0, 2 })
end

T["a static source: files, rows, chrome"] = function()
  local dv, g, calls = open()
  eq(calls.load, 1)
  eq(lines(g.members.content.buf), {
    "         ⋯ 2 unchanged lines · [za] expand",
    "         @@ -3,2 +3,2 @@",
    "   3   3   c",
    "   4     - d",
    "       4 + D",
    "         ⋯ unchanged lines below · [za] expand",
  })
  eq(#dv.list, 2)
  eq(chunks_text(vim.api.nvim_win_get_config(g.members.sidebar.win).title), " Files 2 ")
  local footer = chunks_text(vim.api.nvim_win_get_config(g.members.content.win).footer)
  eq(vim.startswith(footer, " [gx] Viewed • [gf] Next file • [gV] Side by side "), true)
  -- no threads pane without a source pane
  eq(g.members.threads, nil)
  -- the cursor on the first change
  eq(vim.api.nvim_win_get_cursor(g.members.content.win)[1], 4)
  -- the source's own key
  keys("gz")
  eq(calls.action, 1)
end

T["gaps expand from the source's content; a file without a diff says why"] = function()
  local _, g, calls = open()
  vim.api.nvim_win_set_cursor(g.members.content.win, { 1, 0 })
  keys("za")
  eq(calls.content, 1)
  eq(vim.list_slice(lines(g.members.content.buf), 1, 3), { "   1   1   a", "   2   2   b", "   3   3   c" })
  keys("gf")
  eq(lines(g.members.content.buf), { " The diff is not shown: binary." })
end

T["no files pane for a diff of one file; <Tab> opens it"] = function()
  local two = { { new_path = "x/one.txt", status = "M", diff = DIFF }, { new_path = "two.bin", status = "A", unavailable = "binary" } }
  local files = { two[1] }
  local dv, g, calls = open({
    load = function(v)
      v:run("files", task.resolved(files), function(specs)
        v:set_files(specs)
      end)
    end,
  })
  local win = g.members.content.win
  eq(g.members.sidebar, nil)
  local wide = vim.api.nvim_win_get_width(win)
  eq(vim.api.nvim_get_current_win(), win)
  -- a reload that finds a second file shows the pane, and one that loses it
  -- hides it again: the focus goes to the diff
  local function reload(list)
    files = list
    dv:load()
    H.wait_for(function()
      return dv.status == "ready"
    end)
  end
  reload(two)
  eq(g.members.sidebar ~= nil, true)
  eq(vim.api.nvim_win_get_width(win) < wide, true)
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), g.members.sidebar.win)
  reload({ two[1] })
  eq({ g.members.sidebar, vim.api.nvim_get_current_win(), vim.api.nvim_win_get_width(win) }, { nil, win, wide })
  -- nothing left
  reload({})
  eq(g.members.sidebar, nil)
  reload({ two[1] })
  -- side by side and back: still without
  keys("gV")
  eq(g.members.right ~= nil, true)
  keys("gV")
  eq({ g.members.sidebar, g.members.right }, { nil, nil })
  -- asked for, it stays
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), g.members.sidebar.win)
  eq(lines(g.members.sidebar.buf)[2]:find("x/", 1, true) ~= nil, true)
  keys("<Tab>")
  eq(vim.api.nvim_get_current_win(), win)
  reload({ two[1] })
  eq(g.members.sidebar ~= nil, true)
  eq(calls.action, 0)
end

T["viewed marks are kept under the source's key"] = function()
  local _, g = open()
  keys("gx")
  eq(viewed.load("static:1"), { ["x/one.txt"] = true })
  eq(lines(g.members.content.buf), { " The diff is not shown: binary." })
end

T["viewed = false: no marks, no key"] = function()
  local _, g = open({ viewed = false })
  local footer = chunks_text(vim.api.nvim_win_get_config(g.members.content.win).footer)
  eq(footer:find("Viewed", 1, true), nil)
end

T["a failing source shows its error"] = function()
  s = stack.new()
  s:push(function(st)
    return diff.open({ stack = st, cfg = config.get() }, {
      name = "static",
      load = function(v)
        v:fail("nothing here")
      end,
    }).screen
  end)
  local g = s:top().group
  eq(lines(g.members.content.buf), { "", " nothing here" })
end

return T
