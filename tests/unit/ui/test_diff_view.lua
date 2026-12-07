-- The diff viewer (gg.ui.diff) driven by a source that is neither GitLab nor
-- git: a static list of files, with content for the unchanged lines and an
-- action of its own.
local H = require("tests.helpers")
local config = require("gg.ui.config")
local diff = require("gg.ui.diff")
local stack = require("gg.ui.components.stack")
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
        { key = "gz", desc = "Mine", run = function()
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
